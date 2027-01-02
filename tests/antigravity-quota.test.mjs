import test from 'node:test';
import assert from 'node:assert/strict';
import { managerQuotaAccounts } from '../packages/daemon/src/antigravity-quota.mjs';
import { assembleAllQuotas, getAllQuotas, resetQuotaCacheForTests } from '../packages/daemon/src/quota.mjs';
import { reconcileAndRecordQuotas } from '../packages/daemon/src/server/metrics.mjs';
import { TurnStore } from '../packages/daemon/src/store.mjs';

const nowMs = Date.parse('2026-12-26T04:00:00Z');
const iso = delta => new Date(nowMs + delta).toISOString();
const tools = { antigravity: true, codex: false, cursor: false, claude: false, devin: false, codebuddy: false };

function account(email, session, weekly, age = 60_000) {
  return {
    email, token: { secret: 'private-field' }, device_profile: { extra: 'private-field' },
    quota: {
      subscription_tier: 'PRO',
      last_updated: (nowMs - age) / 1000,
      quota_groups: [
        { buckets: [
          { bucket_id: 'gemini-weekly', reset_time: iso(weekly), remaining_fraction: 0.7 },
          { bucket_id: 'gemini-5h', reset_time: iso(session), remaining_fraction: 0 },
        ] },
        { buckets: [
          { bucket_id: '3p-weekly', reset_time: '', remaining_fraction: 1 },
          { bucket_id: '3p-5h', reset_time: iso(7200_000), remaining_fraction: 0.4 },
        ] },
      ],
    },
  };
}

test('Manager reads only quota fields, deduplicates email and preserves separate reset times', () => {
  const first = account('Work@example.org', 3600_000, 86400_000);
  const second = account('me@example.org', 1800_000, 172800_000);
  const accounts = managerQuotaAccounts([
    first, second, account('work@example.org', 600_000, 86400_000, 900_000),
    { ...second, email: 'off@example.org', disabled: true },
    { ...first, email: 'blocked@example.org', quota: { ...first.quota, is_forbidden: true } },
    null, {}, { ...first, email: 'bad@example.org', quota: { ...first.quota, quota_groups: [null] } },
  ], nowMs);
  assert.deepEqual(accounts.map(a => a.id), ['work@example.org', 'me@example.org']);
  assert.doesNotMatch(JSON.stringify(accounts), /private-field|token|device_profile/);
  assert.deepEqual(accounts.map(a => a.quotaWindows.map(w => w.resetAtMs)), [
    [nowMs + 3600_000, nowMs + 86400_000, nowMs + 7200_000, undefined],
    [nowMs + 1800_000, nowMs + 172800_000, nowMs + 7200_000, undefined],
  ]);
  assert.equal(accounts[0].quotaWindows[0].remainingPct, 0);
  assert.equal(accounts[0].quotaWindows[0].fetchedAtMs, nowMs - 60_000);
  assert.equal(accounts[0].quotaWindows[3].resetText, null);
});

test('Manager works offline, ignores expired sessions, and respects live and newer cached readings', async () => {
  const store = new TurnStore(':memory:');
  const managed = managerQuotaAccounts([
    account('work@example.org', -1000, 86400_000),
    account('me@example.org', 1800_000, 172800_000),
  ], nowMs);
  const offline = { accounts: [], quotaWindows: [], quotaHint: 'offline' };
  let calls = 0;
  const read = async (snapshot, enabled = true) => {
    const enabledTools = { ...tools, antigravity: enabled };
    const quotas = await getAllQuotas(nowMs, {
      forceRefresh: true, allowNetwork: false, enabledTools,
      _fetchers: {
        antigravity: async () => snapshot,
        antigravityManager: async () => { calls++; return managed; },
      },
    });
    return reconcileAndRecordQuotas({ quotas, store, nowMs, config: { tools: enabledTools } });
  };
  try {
    await read(offline, false);
    assert.equal(calls, 0);
    const cached = await read(offline);
    const card = store.getUsageSummary({ quotasByTool: cached, nowMs }).cards.antigravity;
    assert.equal(card.accounts.length, 2);
    assert.equal(card.stale, true);
    assert.ok(card.accounts.every(a => a.stale && !a.isActive && a.source === 'manager'));
    assert.equal(card.accounts[0].quotaWindows[0].id, 'ag-gemini-weekly');
    assert.equal(card.accounts[0].quotaHint, 'Gemini 会话待刷新');
    assert.equal(card.accounts[1].quotaWindows[0].resetAtMs, nowMs + 1800_000);
    assert.deepEqual(cached.all.quotaWindows, []);
    assert.equal(cached.all.accountEmail, null);
    assert.equal(store.listAccountQuotas('antigravity').length, 0);
    assert.equal(store.db.prepare('SELECT COUNT(*) n FROM quota_snapshots').get().n, 0);

    const active = {
      id: 'work@example.org', accountEmail: 'Work@example.org', isActive: true, source: 'live',
      fetchedAtMs: nowMs - 1000, label: 'Work',
      quotaWindows: [{ id: 'ag-gemini-5h', title: 'Gemini 会话', remainingPct: 82, resetAtMs: nowMs + 600_000 }],
    };
    const mixed = await read({ ...active, accounts: [active] });
    assert.deepEqual(mixed.antigravity.accounts.map(a => a.source), ['live', 'manager']);
    assert.equal(mixed.all.quotaWindows.length, 1);
    const afterSwitch = await read(offline);
    assert.equal(afterSwitch.antigravity.accounts[0].source, 'cached');
    assert.equal(afterSwitch.antigravity.accounts[0].quotaWindows[0].remainingPct, 82);
    assert.equal(afterSwitch.antigravity.accounts[0].label, 'Work');
  } finally {
    store.close();
    resetQuotaCacheForTests();
  }
});

test('Antigravity overview keeps the source window identity when only third-party quota is available', () => {
  const fallback = { id: 'ag-claude-gpt-5h', remainingPct: 10, group: 'Claude / GPT', windowKind: '5h' };
  const single = { quotaWindows: [fallback] };
  assert.equal(assembleAllQuotas({ antigravity: single }).all.quotaWindows[0].sourceWindowId, fallback.id);
  const accounts = [single, { quotaWindows: [{ ...fallback, id: 'ag-gemini-5h', group: 'Gemini' }] }];
  const multi = assembleAllQuotas({ antigravity: { ...single, accounts } });
  assert.deepEqual(multi.all.quotaWindows.map(w => w.sourceWindowId), [fallback.id, 'ag-gemini-5h']);
});

test('newer Manager records replace the startup fallback while network quota remains cached', async () => {
  resetQuotaCacheForTests();
  const store = new TurnStore(':memory:');
  const email = 'local@example.org';
  const old = {
    id: email, accountEmail: email, fetchedAtMs: nowMs - 3600_000,
    quotaWindows: [{ id: 'ag-gemini-5h', title: 'Gemini 会话', remainingPct: 15, resetAtMs: nowMs - 1 }],
  };
  store.upsertAccountQuota('antigravity', email, old, old.fetchedAtMs);
  let polls = 0;
  let rows = [];
  const options = {
    allowNetwork: false, enabledTools: tools, ttlMs: 300_000,
    _fetchers: {
      antigravity: async () => { polls++; return { accounts: [], quotaWindows: [] }; },
      antigravityManager: async (time) => managerQuotaAccounts(rows, time),
    },
  };
  const read = async (time) => reconcileAndRecordQuotas({
    quotas: await getAllQuotas(time, options), store, nowMs: time, config: { tools },
  });
  try {
    const first = await read(nowMs);
    assert.equal(first.antigravity.accounts[0].quotaHint, 'Gemini 会话待刷新');
    rows = [account(email, 3600_000, 86400_000)];
    const newer = await read(nowMs + 15_000);
    assert.equal(newer.antigravity.accounts[0].source, 'manager');
    assert.equal(newer.antigravity.accounts[0].quotaWindows[0].resetAtMs, nowMs + 3600_000);
    assert.equal(newer.antigravity.accounts[0].quotaHint, undefined);
    assert.equal(newer.all.quotaWindows.length, 0);
    assert.equal(polls, 1);
  } finally {
    store.close();
    resetQuotaCacheForTests();
  }
});
