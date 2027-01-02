import { normalizeTurn } from '../format.mjs';

// A hook is a completed turn. A billing event can be a final bill, or a snapshot
// from inside that turn. Use the same matcher regardless of arrival order.
function matchHook(bill, hooks) {
  const candidates = [];
  for (const hook of hooks) {
    const ts = bill.completedAtMs;
    const distance = Math.abs(ts - (hook.startedAtMs ?? hook.completedAtMs));
    const sameInput = bill.totalInputTokens > 0 && bill.totalInputTokens === hook.totalInputTokens;
    const sameOutput = bill.outputTokens > 0 && bill.outputTokens === hook.outputTokens;
    const full = sameInput && Math.abs(ts - hook.completedAtMs) <= 6 * 3600_000;
    // Avoid swallowing the previous turn's bill in a busy session.
    const inside = hook.startedAtMs && ts >= hook.startedAtMs - 2000 && ts <= hook.completedAtMs
      && bill.totalInputTokens <= hook.totalInputTokens;
    if (!full && !inside && !(sameOutput && Math.abs(ts - hook.completedAtMs) <= 20000)) continue;
    candidates.push({ hook, full, distance, rank: (full ? 2 : 0) + Number(sameOutput) });
  }
  candidates.sort((a, b) => b.rank - a.rank || a.distance - b.distance);
  const [first, second] = candidates;
  if (second && first.rank === second.rank && (first.distance === second.distance || !first.full)) return null;
  return first ?? null;
}

export function cursorBilling(db) {
  const fields = `turn_uid turnUid, started_at_ms startedAtMs, completed_at_ms completedAtMs,
    total_input_tokens totalInputTokens, output_tokens outputTokens, explicit_cost_usd explicitCostUsd,
    workspace_path workspacePath`;
  const hooks = db.prepare(`SELECT ${fields} FROM turns WHERE tool='cursor' AND session_id=? AND host!='cursor-cloud'`);
  const bills = db.prepare(`SELECT ${fields}, turn_id turnId, session_id sessionId, model,
    cache_read_tokens cacheReadTokens, cache_write_tokens cacheWriteTokens FROM turns WHERE tool='cursor' AND session_id=? AND host='cursor-cloud'
    AND model NOT LIKE 'grok-bot%' ORDER BY completed_at_ms, turn_uid`);
  const link = db.prepare(`INSERT INTO cursor_bill_matches(event_uid, hook_uid, amount, full_bill, pending_json)
    VALUES (?, ?, ?, ?, ?) ON CONFLICT(event_uid) DO UPDATE SET amount=excluded.amount, full_bill=excluded.full_bill, pending_json=excluded.pending_json
    WHERE hook_uid=excluded.hook_uid AND (amount IS NOT excluded.amount OR full_bill IS NOT excluded.full_bill)`);
  const linked = db.prepare('SELECT hook_uid FROM cursor_bill_matches WHERE event_uid=?');
  const hasFull = db.prepare('SELECT 1 FROM cursor_bill_matches WHERE hook_uid=? AND full_bill=1');
  const release = db.prepare(`DELETE FROM cursor_bill_matches WHERE hook_uid=? AND full_bill=0
    RETURNING pending_json`);
  const total = db.prepare(`SELECT SUM(amount) usd
    FROM cursor_bill_matches WHERE hook_uid=?`);
  const setCost = db.prepare(`UPDATE turns SET explicit_cost_usd=$usd, cached_cost_usd=$usd,
    cached_cost_priced=1, cached_cost_partial=0 WHERE turn_uid=$uid AND explicit_cost_usd IS NOT $usd`);
  const remove = db.prepare("DELETE FROM turns WHERE turn_uid=? AND host='cursor-cloud'");
  const amount = uid => {
    const value = total.get(uid).usd;
    return value == null ? null : Number(value.toFixed(6));
  };
  // Until an exact match is known, a bill inside the generation interval
  // may be its partial snapshot. Keep enough usage data to undo this pairing.
  // A final bill with a DIFFERENT event ID must not erase another paid event.
  function bind(bill, hook, full, save) {
    let changed = remove.run(bill.turnUid).changes > 0;
    if (Number.isFinite(bill.explicitCostUsd)) {
      const pending = full ? null : JSON.stringify({
        turnUid: bill.turnUid, turnId: bill.turnId, sessionId: bill.sessionId, model: bill.model,
        workspacePath: bill.workspacePath ?? hook.workspacePath,
        totalInputTokens: bill.totalInputTokens, outputTokens: bill.outputTokens,
        cacheReadTokens: bill.cacheReadTokens, cacheWriteTokens: bill.cacheWriteTokens,
        completedAtMs: bill.completedAtMs, explicitCostUsd: bill.explicitCostUsd,
      });
      link.run(bill.turnUid, hook.turnUid, bill.explicitCostUsd, Number(full), pending);
      if (full) {
        for (const row of release.all(hook.turnUid)) {
          const prior = JSON.parse(row.pending_json);
          save(normalizeTurn({ ...prior, tool: 'cursor', host: 'cursor-cloud', startedAtMs: prior.completedAtMs }));
          changed = true;
        }
      }
    }
    return changed;
  }
  return function reconcile(t, save) {
    if (t.host === 'cursor-cloud') {
      if (/^grok-bot/i.test(t.model)) return save(t);
      const local = hooks.all(t.sessionId);
      const owner = linked.get(t.turnUid)?.hook_uid;
      const hit = owner ? local.find(h => h.turnUid === owner) : null;
      const match = hit ? { hook: hit, full: hit.totalInputTokens === t.totalInputTokens } : matchHook(t, local);
      if (!match || (!match.full && hasFull.get(match.hook.turnUid) && t.explicitCostUsd != null)) {
        const paths = new Set(local.map(h => h.workspacePath).filter(Boolean));
        if (paths.size === 1) t.workspacePath ??= [...paths][0];
        return save(t);
      }
      const uid = match.hook.turnUid;
      const removed = bind(t, match.hook, match.full, save);
      const usd = amount(uid);
      const updated = usd != null && setCost.run({ usd, uid }).changes > 0;
      return { turnUid: uid, changed: removed || updated, reconciled: true };
    }
    const existing = bills.all(t.sessionId);
    let removed = false;
    if (existing.length) {
      const local = [...hooks.all(t.sessionId).filter(h => h.turnUid !== t.turnUid), t];
      for (const bill of existing) {
        const match = matchHook(bill, local);
        if (match?.hook.turnUid !== t.turnUid) continue;
        if (!match.full && hasFull.get(t.turnUid) && bill.explicitCostUsd != null) continue;
        removed = bind(bill, t, match.full, save) || removed;
      }
    }
    t.explicitCostUsd = amount(t.turnUid) ?? t.explicitCostUsd;
    const result = save(t);
    return removed ? { ...result, changed: true, removed: true } : result;
  };
}
