import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { TurnStore } from '../packages/daemon/src/store.mjs';
import { syncCursorHistoryEvents } from '../packages/daemon/src/adapters/cursor.mjs';
import { reconcileAndRecordQuotas } from '../packages/daemon/src/server/metrics.mjs';
import { assembleAllQuotas, fetchDevinQuota } from '../packages/daemon/src/quota.mjs';
import { createMeterServer } from '../packages/daemon/src/server.mjs';
import { CdpInlineInjector } from '../packages/daemon/src/cdp-injector.mjs';

const nowMs = new Date(2027, 0, 2, 12).getTime();
const hook = {
  tool:'cursor', host:'cursor-ide', turnUid:'cursor:a:1', sessionId:'a', turnId:'1',
  model:'auto-smart', workspacePath:'/project', totalInputTokens:10000, outputTokens:200,
  startedAtMs:nowMs - 10000, completedAtMs:nowMs, durationMs:10000, tps:20, tpsMethod:'e2e_turn',
};
const bill = (id, cents, input = 10000, session = 'a') => ({
  usageEventId:id, timestamp:nowMs - 9000, conversationId:session, model:'default',
  tokenUsage:{ inputTokens:input, outputTokens:input === 10000 ? 200 : 13, totalCents:cents },
});
function sync(store, ...events) {
  return syncCursorHistoryEvents(store, { nowMs, fetchPageFn: async () => ({usageEventsDisplay:events}) });
}

test('Cursor billing converges in both arrival orders across replays, corrected amounts, zero and missing prices', async () => {
  for (const localFirst of [true, false]) {
    const store = new TurnStore(':memory:');
    try {
      const local = { ...hook, explicitCostUsd:0.23 };
      if (localFirst) store.upsertTurn(local);
      await sync(store, bill('ev', 77));
      if (!localFirst) store.upsertTurn(local);
      const check = expected => {
        const rows = store.getRecentTurns(10,'cursor');
        assert.equal(rows.length, 1);
        assert.equal(rows[0].turnUid,hook.turnUid);
        assert.equal(rows[0].tps,20);
        assert.equal(rows[0].explicitCostUsd,expected);
        const { totals } = store.getUsageSummary({ nowMs });
        assert.equal(totals.totalTokens,10200);
        assert.equal(totals.estimatedCostUsd,expected);
        assert.equal(totals.unpricedTurnCount,0);
        assert.equal(totals.cloudTurnCount,0);
        assert.equal(store.getReceiptData({ nowMs }).totals.estimatedCostUsd,expected);
      };
      check(0.77);
      await sync(store,bill('ev',77),bill('ev',77));
      store.upsertTurn(local);
      check(0.77);
      await sync(store,bill('ev',90));
      check(0.9);
      await sync(store,bill('ev',null));
      check(0.9);
      await sync(store,bill('ev',0));
      check(0);
    } finally { store.close(); }
  }
});

test('Cursor corrects a partial event by ID and keeps independent bills separate', async () => {
  const store = new TurnStore(':memory:');
  try {
    store.upsertTurn(hook);
    await sync(store,bill('p1',14,2000),bill('p2',20,3000),bill('p1',14,2000));
    assert.equal(store.getUsageSummary({nowMs}).totals.estimatedCostUsd,0.34);
    await sync(store,bill('p1',85));
    assert.equal(store.getUsageSummary({nowMs}).totals.estimatedCostUsd,1.05);
    assert.equal(store.getUsageSummary({nowMs}).totals.cloudTurnCount,1);
    await sync(store,bill('p2',20,3000),bill('p1',85));
    assert.equal(store.getUsageSummary({nowMs}).totals.estimatedCostUsd,1.05);
    store.deleteTurnByUid('cursor:api:p2');
    await sync(store,bill('diff',31,10000,'b'));
    const usage = store.getUsageSummary({nowMs});
    for (const stats of [usage.totals,usage.today,usage.daily.at(-1),usage.byTool[0],store.getReceiptData({nowMs}).totals]) {
      assert.equal(stats.conversationTurnCount,1);
      assert.equal(stats.confirmedCallCount,1);
      assert.equal(stats.cloudTurnCount,1);
      assert.equal(stats.totalTokens,20400);
      assert.equal(stats.estimatedCostUsd,1.16);
    }
    assert.equal(usage.cards.cursor.today.cloudTurnCount,1);
    assert.equal(usage.byProject.find(p=>p.name==='未知项目').estimatedCostUsd,0.31);
    assert.equal(store.getAnalytics({nowMs}).hourly.reduce((n,h)=>n+h.turnCount,0),1);
    const row = store.getExportRows({nowMs,granularity:'daily'})[0];
    assert.equal(row.conversationTurnCount,1);
    assert.equal(row.cloudTurnCount,1);
    assert.equal(row.confirmedCallCount,1);
    store.deleteTurnByUid('cursor:api:diff');
    assert.equal(store.getUsageSummary({nowMs}).totals.cloudTurnCount,0);
  } finally { store.close(); }
});

test('Quota chart preserves full range, extrema, separate series and cycle counts, excluding expired history', () => {
  const store = new TurnStore(':memory:');
  try {
    const stmt = store.db.prepare(`INSERT INTO quota_snapshots
      (tool,account_key,window_id,window_title,remaining_pct,reset_at_ms,captured_at_ms)
      VALUES ('cursor',?,'test','Test',?,?,?)`);
    for (let i=0;i<2000;i++) {
      const t = nowMs - (2000-i)*900000;
      for (const k of ['a','b']) stmt.run(k,i===30?3:80,nowMs+1000,t);
    }
    stmt.run('a',0,nowMs-1000,nowMs);
    const hist = store.getQuotaHistory({tool:'cursor',hours:720,nowMs});
    assert.equal(hist.series.length,2);
    for (const series of hist.series) {
      assert.equal(series.points[0].capturedAtMs, nowMs-2000*900000);
      assert.equal(series.points.at(-1).capturedAtMs, nowMs-900000);
      assert.ok(series.points.length <= 750);
      assert.equal(Math.min(...series.points.map(p=>p.remainingPct)),3);
    }
    assert.deepEqual(hist.cycles.map(c=>c.pointCount),[2000,2000]);
  } finally { store.close(); }
});

test('An expired cached Devin daily window leaves the weekly window visible without refreshing history', async () => {
  const store = new TurnStore(':memory:');
  try {
    const devin = await fetchDevinQuota(nowMs, {inspectServers:async()=>[],readAuthState:()=>({
      cachedPlans:[{quota:{dailyRemainingPercent:100,weeklyRemainingPercent:42,
        dailyResetAtUnix:nowMs/1000-3600,weeklyResetAtUnix:nowMs/1000+36000}}]})});
    const result = reconcileAndRecordQuotas({store,nowMs,config:{tools:{}},quotas:assembleAllQuotas({devin})});
    assert.equal(result.devin.primaryExpired,true);
    assert.deepEqual(result.devin.quotaWindows.map(w=>w.id),['devin-weekly']);
    assert.equal(result.devin.quotaWindows[0].clientCache,true);
    assert.equal(result.all.quotaWindows.length,0);
    assert.equal(store.listAccountQuotas('devin').length,0);
    assert.equal(store.getQuotaHistory({tool:'devin',nowMs}).series.length,0);
    assert.equal(store.recordQuotaSnapshots([{tool:'devin',windowId:'old',remainingPct:80,resetAtMs:nowMs}],nowMs),0);
  } finally { store.close(); }
});

test('Disabled watchers stay stopped and resume once on config changes, with no CDP discovery when disabled', async () => {
  const dir=mkdtempSync(join(tmpdir(),'wick-watcher-'));
  writeFileSync(join(dir,'config.json'), JSON.stringify({enabled:false}));
  const meter=createMeterServer({port:0,stateDir:dir,dbPath:':memory:',enableCdp:false,
    enableExternalProviders:false,enableQuotaProbe:false,enableClaudePluginSync:false,requireAuthToken:false,
    claudeRoot:dir,geminiRoot:dir,opencodeRoot:dir,devinRoot:dir,clineRoots:[]});
  try {
    const {port}=await meter.start();
    const tools=Object.fromEntries(['codex','cursor','claude','devin','gemini-cli','antigravity','codebuddy','cline','opencode'].map(k=>[k,false]));
    const toggle=async enabled=>{
      const res=await fetch('http://127.0.0.1:'+port+'/v1/config',{method:'POST',headers:{'Content-Type':'application/json'},
        body:JSON.stringify({enabled:true,tools:{...tools,opencode:enabled}})});
      assert.equal(res.status,200);
      await res.text();
    };
    assert.equal(meter.opencodeAdapter.timer,null);
    await toggle(true);
    const timer=meter.opencodeAdapter.timer;
    assert.ok(timer);
    assert.equal(meter.codexAdapter.timer,null);
    await toggle(true);
    assert.equal(meter.opencodeAdapter.timer,timer);
    await toggle(false);
    assert.equal(meter.opencodeAdapter.timer,null);
    assert.equal(meter.opencodeAdapter.watchers.length,0);
    await toggle(true);
    assert.ok(meter.opencodeAdapter.timer);
    const cdp=new CdpInlineInjector({specs:[{tool:'codex'}],shouldPushTool:()=>false});
    let attempts=0;
    cdp.findTargetsForSpec=async()=>{ attempts++;return []; };
    await cdp.pushAll({force:true});
    cdp.tick();
    assert.equal(cdp.getStats().codex.enabled,false);
    assert.equal(attempts,0);
  } finally {
    await meter.stop();
    rmSync(dir,{recursive:true,force:true});
  }
});
