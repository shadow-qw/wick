import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { AntigravityAdapter } from '../packages/daemon/src/adapters/antigravity.mjs';
import { TurnStore } from '../packages/daemon/src/store.mjs';
import { computeCostBudgets, computeUsageRoi, computeReceiptRoi, staleQuotaFallback } from '../packages/daemon/src/server/metrics.mjs';
import { renderStatusline } from '../packages/daemon/src/statusline.mjs';

test('Antigravity re-reading a transcript preserves the former account and unattributed history', async () => {
  const geminiRoot = mkdtempSync(join(tmpdir(), 'wick-owners-'));
  const store = new TurnStore(':memory:');
  try {
    const adapter = new AntigravityAdapter({ geminiRoot, store, enableRpc: false });
    const dir = join(geminiRoot, 'antigravity');
    const logs = join(dir, 'brain', 'test', '.system_generated', 'logs');
    mkdirSync(logs, { recursive: true });
    const active = join(dir, 'active_account.json');
    const nowMs = Date.now();
    const steps = [];
    for (let i = 0; i < 3; i++) {
      if (i > 0) {
        writeFileSync(active, JSON.stringify({ email: i === 1 ? 'first@example.org' : 'second@example.org' }));
        const time = new Date(nowMs - (4 - i) * 60000 - 5000);
        utimesSync(active, time, time);
      }
      for (const type of ['USER_INPUT', 'PLANNER_RESPONSE']) {
        steps.push(JSON.stringify({ type, status: 'DONE', step_index: steps.length, input_tokens: 100,
          output_tokens: 10, tool_calls: [], created_at: new Date(nowMs - (4 - i) * 60000 + steps.length * 100).toISOString() }));
      }
      writeFileSync(join(logs, 'transcript.jsonl'), steps.join('\n'));
      await adapter.scan({ nowMs });
    }
    assert.deepEqual(store.db.prepare('SELECT account_id FROM turns ORDER BY turn_id').all().map(r => r.account_id),
      [null, 'first@example.org', 'second@example.org']);
    const first = store.getRecentTurns(3).find(t => t.turnId === 'turn-2');
    store.upsertTurn({ ...first, accountId: 'second@example.org', outputTokens: 30 });
    assert.equal(store.db.prepare("SELECT account_id FROM turns WHERE turn_id = 'turn-2'").get().account_id, 'first@example.org');
  } finally {
    store.close();
    rmSync(geminiRoot, { recursive: true, force: true });
  }
});

const nowMs = new Date(2026, 10, 20, 12).getTime();
function turn(tool, id, cost, extra = {}) {
  return { tool, host: tool, sessionId: id, turnUid: tool + ':' + id, turnId: id, model: 'no-price-xyz',
    completedAtMs: nowMs - 10000, durationMs: 60000, totalInputTokens: 100, uncachedInputTokens: 50,
    cacheReadTokens: 50, outputTokens: 10, callCount: 1, explicitCostUsd: cost, ...extra };
}

test('Cursor cloud contributes to all totals and cache rates but not local activity duration', () => {
  const store = new TurnStore(':memory:');
  try {
    store.upsertTurn(turn('cursor', 'local', 1, { host: 'cursor-ide' }));
    store.upsertTurn(turn('cursor', 'remote', 2, { host: 'cursor-cloud', cacheReadTokens: 100, uncachedInputTokens: 0, durationMs: 300000 }));
    store.upsertTurn(turn('codex', 'disabled', 4));
    const opts = { days: 30, nowMs, enabledTools: { codex: false } };
    const analytics = store.getAnalytics(opts);
    assert.equal(analytics.turnCount, 2);
    assert.equal(analytics.cloudTurnCount, 1);
    assert.equal(analytics.activeMinutes, 1);
    assert.equal(analytics.cacheDiagnostics.avgCacheRatePct, 75);
    assert.equal(store.getUsageSummary(opts).totals.estimatedCostUsd, 3);
    for (const granularity of ['turns', 'daily', 'sessions']) {
      const rows = store.getExportRows({ ...opts, granularity });
      assert.equal(rows.reduce((n, r) => n + (r.turnCount ?? 1), 0), 2);
      assert.equal(rows.reduce((n, r) => n + r.estimatedCostUsd, 0), 3);
    }
  } finally { store.close(); }
});

test('ROI excludes unsubscribed tools, preserves unknown amounts, and budgets use seven local days', () => {
  const store = new TurnStore(':memory:');
  try {
    const config = { tools: { cursor: false }, planFeesUsd: { antigravity: 20 }, costBudgetWeeklyUsd: 100 };
    store.upsertTurn(turn('antigravity', 'unknown', null));
    store.upsertTurn(turn('codex', 'other', 90));
    store.upsertTurn(turn('cursor', 'disabled', 50));
    const usage = () => computeUsageRoi({ config, usageSummary: store.getUsageSummary({ nowMs }) }).total;
    const receipt = () => computeReceiptRoi({ config, receipt: store.getReceiptData({ nowMs, scope: 'month' }) });
    for (const row of [receipt(), usage()]) {
      assert.equal(row.netSavingsUsd, null);
      assert.equal(row.multiplier, null);
    }
    store.upsertTurn(turn('antigravity', 'known', 10, { completedAtMs: nowMs - 7 * 86400000 }));
    for (const row of [receipt(), usage()]) {
      assert.equal(row.multiplier, 0.5);
      assert.equal(row.unpricedTurnCount, 1);
    }
    const { weekly } = computeCostBudgets({ store, config, nowMs });
    assert.equal(weekly.usedUsd, 90);
    assert.equal(weekly.unpricedTurnCount, 1);
    assert.equal(weekly.exceeded, false);
  } finally { store.close(); }
});

test('A slow quota refresh cannot revive expired data or leak another tool into statusline', () => {
  const card = { accountEmail: 'a@example.org', quotaWindows: [
    { id: '5h', resetAtMs: nowMs, remainingPct: 5 }, { id: 'weekly', windowKind: 'weekly', remainingPct: 78 },
  ] };
  const stale = staleQuotaFallback({ antigravity: card }, {}, nowMs);
  assert.equal(stale.antigravity.stale, true);
  assert.equal(stale.antigravity.primaryExpired, true);
  assert.equal(stale.antigravity.quotaWindows.length, 1);
  assert.equal(card.quotaWindows.length, 2);
  assert.equal(stale.all.quotaWindows.length, 0);
  const { vars } = renderStatusline({ tool: 'antigravity', usage: { cards: stale },
    latestTurn: { tool: 'codex', model: 'other', tps: 70 } });
  for (const key of ['model', 'tps', 'quota', 'quota_5h']) assert.equal(vars[key], '');
});

test('Cache interval comparison weights input and excludes model switches and cloud billing', () => {
  const store = new TurnStore(':memory:');
  try {
    function add(id, minute, totalInputTokens, cacheReadTokens, model, host = 'cursor-ide') {
      const startedAtMs = nowMs - minute * 60000;
      store.upsertTurn(turn('cursor', id, 1, { sessionId: 'chat', host, model,
        startedAtMs, completedAtMs: startedAtMs + 60000, totalInputTokens, cacheReadTokens,
        uncachedInputTokens: totalInputTokens - cacheReadTokens }));
    }
    add('a', 40, 100, 90, 'first');
    add('b', 30, 100, 0, 'second');
    add('c', 24, 100, 100, 'second');
    add('d', 22, 300, 0, 'second');
    add('e', 12, 100, 100, 'second', 'cursor-cloud');
    add('f', 2, 100, 0, 'second', 'cursor-cloud');
    const diag = store.getAnalytics({ nowMs }).cacheDiagnostics;
    assert.deepEqual(diag.shortGap, { turns: 2, ratePct: 25 });
    assert.deepEqual(diag.longGap, { turns: 0, ratePct: null });
    assert.equal(diag.ttlDropCount, 0);
    assert.equal(store.getSessionTurns({ tool: 'cursor', sessionId: 'chat' }).summary.ttlDropCount, 0);
  } finally { store.close(); }
});

test('Antigravity quota history hides legacy process rows and limits to the newest points', () => {
  const store = new TurnStore(':memory:');
  try {
    const tool = 'antigravity';
    for (let i = 0; i < 12; i++) {
      const rows = ['pid:123', 'root:abc', 'default', 'real@example.org'].map(accountKey =>
        ({ tool, accountKey, windowId: 'ag-session', windowTitle: '5h', windowKind: '5h',
          remainingPct: 90 - i * 2, windowSeconds: 18000, resetAtMs: nowMs + 60000 }));
      store.recordQuotaSnapshots(rows, nowMs - (12 - i) * 60000);
    }
    const history = store.getQuotaHistory({ tool, limit: 10, nowMs });
    assert.deepEqual(history.series.map(s => s.accountKey), ['real@example.org']);
    assert.equal(history.series[0].points.length, 10);
    assert.equal(history.series[0].points.at(-1).remainingPct, 68);
    assert.equal(history.cycles.length, 1);
    assert.equal(history.cycles[0].maxRemainingPct, 86);
  } finally { store.close(); }
});
