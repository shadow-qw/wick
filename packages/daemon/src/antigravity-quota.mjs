import { execFile } from 'node:child_process';
import { existsSync } from 'node:fs';
import { promisify } from 'node:util';
import { computeQuotaWindow } from './quota-format.mjs';

const managerCli = '/Applications/Antigravity Manager.app/Contents/MacOS/am';
const run = promisify(execFile);

// Keep menu order stable even when the Manager returns weekly limits first.
const windows = [
  ['gemini-5h', 'ag-gemini-5h', 'Gemini 会话', 'Gemini', '5h'],
  ['gemini-weekly', 'ag-gemini-weekly', 'Gemini 每周', 'Gemini', 'weekly'],
  ['3p-5h', 'ag-claude-gpt-5h', 'Claude / GPT 会话', 'Claude / GPT', '5h'],
  ['3p-weekly', 'ag-claude-gpt-weekly', 'Claude / GPT 每周', 'Claude / GPT', 'weekly'],
  ['gemini-argon-wtu-weekly', 'ag-argon-weekly', 'Gemini 4 Argon', 'Gemini 4 Argon', 'weekly'],
];

export function antigravityQuotaWindows(groups, nowMs) {
  const buckets = new Map();
  for (const group of Array.isArray(groups) ? groups : []) {
    if (!Array.isArray(group?.buckets)) continue;
    for (const b of group.buckets) {
      if (!b || b.disabled) continue;
      const fraction = b.remainingFraction ?? b.remaining_fraction;
      const reset = b.resetTime ?? b.reset_time;
      const resetAtMs = typeof reset === 'string' ? Date.parse(reset) : NaN;
      // Proto3 omits zero remainingFraction on exhausted buckets.
      if (!Number.isFinite(fraction) && !Number.isFinite(resetAtMs)) continue;
      buckets.set(b.bucketId || b.bucket_id || b.id, {
        remainingPct: Number.isFinite(fraction) ? fraction * 100 : 0,
        resetAtMs,
        window: b.window,
      });
    }
  }
  const result = [];
  for (const [key, id, title, group, windowKind] of windows) {
    const bucket = buckets.get(key);
    if (!bucket) continue;
    const kind = ['5h', 'weekly'].includes(bucket.window) ? bucket.window : windowKind;
    result.push(computeQuotaWindow({
      id, title, group, windowKind, nowMs,
      remainingPct: bucket.remainingPct,
      resetAtMs: bucket.resetAtMs,
      windowSeconds: kind === 'weekly' ? 604800 : 18000,
    }));
  }
  return result;
}

// Manager's JSON also contains unrelated account data. Only return quota fields,
// never log command output or pass the original objects to storage or the API.
export function managerQuotaAccounts(rows, nowMs) {
  const byEmail = new Map();
  for (const row of Array.isArray(rows) ? rows : []) {
    const email = typeof row?.email === 'string' ? row.email.trim() : '';
    const quota = row?.quota;
    if (!email || !quota || row.disabled || row.banned || row.validation_blocked || quota.is_forbidden) continue;
    const id = email.toLowerCase();
    const fetchedAtMs = quota.last_updated * 1000;
    if (!Number.isFinite(fetchedAtMs) || fetchedAtMs <= 0 || fetchedAtMs > nowMs + 60_000) continue;
    if (byEmail.get(id)?.fetchedAtMs >= fetchedAtMs) continue;
    const quotaWindows = antigravityQuotaWindows(quota.quota_groups, nowMs);
    if (!quotaWindows.length) continue;
    byEmail.set(id, {
      id, accountEmail: email,
      planTitle: typeof quota.subscription_tier === 'string' ? quota.subscription_tier : null,
      quotaWindows: quotaWindows.map(w => ({ ...w, fetchedAtMs })),
      fetchedAtMs, source: 'manager', isActive: false, stale: true,
    });
  }
  return [...byEmail.values()];
}

// Only keep the normalized fields in memory. Empty lists are authoritative, but
// a transient CLI timeout should not replace the last successful reading.
let lastAccounts = [];
let lastReadAt = 0;
let pendingRead = null;

export async function readManagerQuotaAccounts(nowMs, force = false) {
  if (!existsSync(managerCli)) {
    lastAccounts = [];
    lastReadAt = 0;
    return [];
  }
  if (!force && pendingRead) return pendingRead;
  if (!force && lastReadAt && nowMs - lastReadAt < 10_000) return lastAccounts;
  const request = (async () => {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const { stdout } = await run(managerCli, ['list', '--json'], { timeout: 1800, maxBuffer: 4 * 1024 * 1024 });
        const rows = JSON.parse(stdout);
        if (!Array.isArray(rows)) continue;
        const accounts = managerQuotaAccounts(rows, Date.now());
        if (pendingRead === request) {
          lastAccounts = accounts;
          lastReadAt = Date.now();
        }
        return accounts;
      } catch {
        // Do not log the command's stdout or stderr.
      }
    }
    return lastAccounts;
  })();
  pendingRead = request;
  try {
    return await request;
  } finally {
    if (pendingRead === request) pendingRead = null;
  }
}
