import { assembleAllQuotas } from '../quota.mjs';
import { formatDurationZh } from '../quota-format.mjs';
import { QUOTA_TOOL_KEYS } from '../tools.mjs';

export function computeCostBudgets({ store, config, nowMs }) {
  try {
    const magpieUsage =
      typeof store.getHostUsageBudget === 'function'
        ? store.getHostUsageBudget({ host: 'claude-magpie', nowMs })
        : null;
    const hasMagpie = config.tools?.claude !== false && Boolean(magpieUsage && magpieUsage.trailing7dTurns > 0);
    const toolBudgetKeys = Object.keys(config.toolBudgets || {});
    const hasGlobalLimits =
      (Number.isFinite(config.costBudgetDailyUsd) && config.costBudgetDailyUsd > 0) ||
      (Number.isFinite(config.costBudgetWeeklyUsd) && config.costBudgetWeeklyUsd > 0) ||
      (Number.isFinite(config.costBudgetMonthlyUsd) && config.costBudgetMonthlyUsd > 0);
    const hasLimits = hasGlobalLimits || toolBudgetKeys.length > 0;
    if (!hasLimits && !hasMagpie) return null;
    const mk = (limit, used, unpricedTurnCount = 0) =>
      Number.isFinite(limit) && limit > 0
        ? {
            limitUsd: limit,
            unpricedTurnCount,
            usedUsd: Number((used || 0).toFixed(4)),
            pct: Number(Math.min(999, ((used || 0) / limit) * 100).toFixed(1)),
            exceeded: (used || 0) >= limit,
          }
        : null;
    const usage = hasLimits ? store.getCostBudgetUsage({ nowMs, enabledTools: config.tools }) : null;
    const byTool = {};
    if (usage?.byTool && toolBudgetKeys.length > 0) {
      for (const tk of toolBudgetKeys) {
        if (config.tools?.[tk] === false) continue;
        const tb = config.toolBudgets[tk];
        const tu = usage.byTool[tk] || { todayCostUsd: 0, trailing7dCostUsd: 0, monthCostUsd: 0 };
        const d = mk(tb?.dailyUsd, tu.todayCostUsd, tu.todayMissing);
        const w = mk(tb?.weeklyUsd, tu.trailing7dCostUsd, tu.trailing7dMissing);
        const m = mk(tb?.monthlyUsd, tu.monthCostUsd, tu.monthMissing);
        if (d || w || m) {
          byTool[tk] = { ...(d ? { daily: d } : {}), ...(w ? { weekly: w } : {}), ...(m ? { monthly: m } : {}) };
        }
      }
    }
    return {
      daily: hasGlobalLimits ? mk(config.costBudgetDailyUsd, usage?.todayCostUsd, usage?.todayMissing) : null,
      weekly: hasGlobalLimits ? mk(config.costBudgetWeeklyUsd, usage?.trailing7dCostUsd, usage?.trailing7dMissing) : null,
      ...(hasGlobalLimits && Number.isFinite(config.costBudgetMonthlyUsd) && config.costBudgetMonthlyUsd > 0
        ? { monthly: mk(config.costBudgetMonthlyUsd, usage?.monthCostUsd, usage?.monthMissing) }
        : {}),
      ...(Object.keys(byTool).length > 0 ? { byTool } : {}),
      ...(hasMagpie
        ? {
            magpie: {
              ...magpieUsage,
              daily: mk(config.costBudgetDailyUsd, magpieUsage.todayCostUsd, magpieUsage.todayMissing),
              weekly: mk(config.costBudgetWeeklyUsd, magpieUsage.trailing7dCostUsd, magpieUsage.trailing7dMissing),
            },
          }
        : {}),
    };
  } catch {
    return null;
  }
}

// Missing rates give a lower bound. With no priced calls at all there is no estimate.
function roiEntry(fee, cost, missing, hasPriced) {
  const known = !missing || hasPriced;
  return {
    planFeeUsd: Number(fee.toFixed(4)),
    apiCostUsd: known ? Number(cost.toFixed(4)) : null,
    multiplier: known ? Number((cost / fee).toFixed(2)) : null,
    netSavingsUsd: known ? Number((cost - fee).toFixed(4)) : null,
    unpricedTurnCount: missing,
  };
}

function subscriptionRoi(config, tool, getStats, fraction = 1) {
  let fees = 0, cost = 0, missing = 0, hasPriced = false;
  const byTool = {};
  for (const [key, monthly] of Object.entries(config.planFeesUsd || {})) {
    if (config.tools?.[key] === false || (tool && tool !== 'all' && tool !== key)) continue;
    if (!Number.isFinite(monthly) || monthly <= 0) continue;
    const fee = monthly * fraction;
    const stats = getStats(key);
    const amount = stats?.estimatedCostUsd ?? stats?.costUsd;
    const incomplete = stats?.unpricedTurnCount || 0;
    const priced = Number.isFinite(amount) && stats?.turnCount > 0;
    fees += fee;
    cost += amount ?? 0;
    missing += incomplete;
    hasPriced ||= priced;
    byTool[key] = roiEntry(fee, amount ?? 0, incomplete, priced);
  }
  return fees > 0 ? { total: roiEntry(fees, cost, missing, hasPriced), byTool } : null;
}

export function computeUsageRoi({ config, usageSummary }) {
  return subscriptionRoi(config, usageSummary.tool, (key) => usageSummary.cards?.[key]?.month);
}

export function computeReceiptRoi({ config, receipt }) {
  const spanDays = receipt.scope === 'week' ? 7 : receipt.scope === 'month' ? 30 : 1;
  const roi = subscriptionRoi(config, receipt.toolFilter,
    (key) => receipt.agentBreakdown?.find(row => row.tool === key), spanDays / 30);
  return roi ? { ...roi.total, prorated: spanDays !== 30 } : null;
}

export function refreshCachedWindowsTime(windows, nowMs) {
  if (!Array.isArray(windows)) return [];
  return windows.filter((w) => w && (!Number.isFinite(w.resetAtMs) || w.resetAtMs > nowMs)).map((w) => {
    if (Number.isFinite(w.resetAtMs)) {
      return { ...w, resetText: `${formatDurationZh((w.resetAtMs - nowMs) / 1000)}后重置` };
    }
    return w;
  });
}

// Preserve the distinction between an expired session and a still-valid weekly window.
function currentQuota(snapshot, nowMs) {
  const quotaWindows = refreshCachedWindowsTime(snapshot.quotaWindows, nowMs);
  const first = snapshot.quotaWindows?.[0];
  if (Number.isFinite(first?.resetAtMs) && first.resetAtMs <= nowMs) {
    return { ...snapshot, quotaWindows, primaryExpired: true, quotaHint: `${first.title || '额度'}待刷新` };
  }
  return { ...snapshot, quotaWindows };
}

export function staleQuotaFallback(previous, enabledTools, nowMs) {
  if (!previous) return null;
  const historical = (snap) => ({
    ...currentQuota(snap, nowMs),
    stale: true,
    isActive: false,
    fetchedAtMs: snap.fetchedAtMs ?? snap.quotaWindows?.[0]?.fetchedAtMs,
  });
  const raw = {};
  for (const key of QUOTA_TOOL_KEYS) {
    const snap = previous[key];
    if (!snap || enabledTools?.[key] === false) continue;
    raw[key] = { ...historical(snap), accounts: snap.accounts?.map(historical) };
  }
  return assembleAllQuotas(raw, enabledTools);
}

export function reconcileAndRecordQuotas({
  quotas,
  nowMs,
  persist = true,
  config,
  store,
  alertDispatcher,
  onQuotasUpdated = null,
}) {
  if (!quotas || typeof quotas !== 'object') return quotas;
  const snapEntries = [];
  const nextRaw = { ...quotas };
  let mutatedAccounts = false;
  const profileLabelByKey = new Map();
  for (const p of config.accountProfiles || []) {
    if (p?.label && p?.email) profileLabelByKey.set(`${p.tool}:${p.email.toLowerCase()}`, p.label);
    if (p?.label && p?.id) profileLabelByKey.set(`${p.tool}:${p.id}`, p.label);
  }

  for (const toolKey of QUOTA_TOOL_KEYS) {
    if (config.tools[toolKey] === false) continue;
    let toolSnap = quotas[toolKey];
    if (!toolSnap) continue;
    const isAg = toolKey === 'antigravity';
    const expired = snap => snap.quotaWindows?.some(w => Number.isFinite(w?.resetAtMs) && w.resetAtMs <= nowMs);
    if (isAg || toolSnap.stale || expired(toolSnap) || toolSnap.accounts?.some(expired)) {
      // A reset can occur during the in-memory cache TTL or the network failure grace period.
      toolSnap = {
        ...currentQuota(toolSnap, nowMs),
        accounts: toolSnap.accounts?.map((acc) => currentQuota(acc, nowMs)),
      };
      nextRaw[toolKey] = toolSnap;
      mutatedAccounts = true;
    }
    const liveAccounts = Array.isArray(toolSnap.accounts) && toolSnap.accounts.length > 0
      ? toolSnap.accounts
      : toolSnap.accountEmail || (toolSnap.quotaWindows && toolSnap.quotaWindows.length > 0)
        ? [
            {
              id: toolSnap.accountEmail ? toolSnap.accountEmail.toLowerCase() : 'default',
              accountEmail: toolSnap.accountEmail || null,
              planTitle: toolSnap.planTitle || null,
              quotaWindows: toolSnap.quotaWindows || [],
              resetCreditsText: toolSnap.resetCreditsText || null,
              quotaHint: toolSnap.quotaHint || null,
              isActive: true,
              stale: Boolean(toolSnap.stale),
              fetchedAtMs: toolSnap.fetchedAtMs ?? nowMs,
              source: toolSnap.source ?? 'live',
            },
          ]
        : [];

    const liveKeys = new Set();
    for (const acc of liveAccounts) {
      const accKey = (acc.accountEmail || acc.id || 'default').toLowerCase();
      liveKeys.add(accKey);
      // A client cache can be displayed but is not a fresh observation.
      if (acc.source === 'client-cache' || acc.quotaWindows?.some(w => w.clientCache)) continue;
      if (acc.stale || (isAg && (!acc.accountEmail || !acc.quotaWindows?.length))) continue;
      const customLabel = acc.label || profileLabelByKey.get(`${toolKey}:${accKey}`) || undefined;
      const payload = { ...acc, ...(customLabel ? { label: customLabel } : {}) };
      if (persist && (acc.accountEmail || (acc.quotaWindows && acc.quotaWindows.length > 0))) {
        try {
          store.upsertAccountQuota(toolKey, accKey, payload, isAg ? acc.fetchedAtMs ?? nowMs : nowMs);
        } catch {}
      }
      if (persist) {
        for (const w of acc.quotaWindows || []) {
          snapEntries.push({
            tool: toolKey,
            accountKey: accKey,
            windowId: w.id,
            windowTitle: w.title,
            windowKind: w.windowKind || null,
            remainingPct: w.remainingPct,
            pacePct: w.pacePct ?? null,
            windowSeconds: w.windowSeconds ?? null,
            resetAtMs: w.resetAtMs ?? null,
          });
        }
      }
    }

    try {
      const cachedRows = store.listAccountQuotas(toolKey).filter((row) => !isAg || row.accountEmail);
      if (cachedRows.length > 0) {
        const cachedAccount = (row) => ({
          ...currentQuota(row.snapshot, nowMs),
          id: row.accountKey,
          label: row.label || row.snapshot.label || profileLabelByKey.get(`${toolKey}:${row.accountKey}`) || null,
          accountEmail: row.accountEmail || row.snapshot.accountEmail || null,
          planTitle: row.planTitle || row.snapshot.planTitle || null,
          isActive: false,
          stale: true,
          fetchedAtMs: row.lastSeenAtMs,
          source: 'cached',
        });
        const merged = liveAccounts.map((acc) => {
          const k = (acc.accountEmail || acc.id || 'default').toLowerCase();
          const row = cachedRows.find((r) => r.accountKey === k);
          if (isAg && acc.source === 'manager' && row?.snapshot && row.lastSeenAtMs > acc.fetchedAtMs) {
            return cachedAccount(row);
          }
          const label = acc.label || row?.label || profileLabelByKey.get(`${toolKey}:${k}`) || null;
          return label ? { ...acc, label } : acc;
        });
        for (const row of cachedRows) {
          if (liveKeys.has(row.accountKey) || !row.snapshot) continue;
          merged.push(cachedAccount(row));
          mutatedAccounts = true;
        }
        if (merged.length > 0 && (isAg || merged.length > 1 || liveAccounts.length === 0)) {
          const primary = merged[0];
          nextRaw[toolKey] = {
            ...toolSnap,
            ...(liveAccounts.length === 0 && !isAg
              ? {
                  accountEmail: primary.accountEmail,
                  planTitle: primary.planTitle,
                  quotaWindows: primary.quotaWindows,
                  primaryExpired: primary.primaryExpired,
                  resetCreditsText: primary.resetCreditsText,
                }
              : {}),
            ...(!liveAccounts.length ? { stale: true, fetchedAtMs: primary.fetchedAtMs } : {}),
            accounts: merged,
          };
          mutatedAccounts = true;
        }
      }
    } catch {}
  }

  if (persist && snapEntries.length > 0) {
    try {
      store.recordQuotaSnapshots(snapEntries, nowMs);
    } catch {}
  }

  const resultQuotas = mutatedAccounts ? assembleAllQuotas(nextRaw, config.tools) : quotas;
  onQuotasUpdated?.(resultQuotas, nowMs);
  if (persist) {
    try {
      const budgets = computeCostBudgets({ store, config, nowMs });
      alertDispatcher.evaluate({
        quotas: resultQuotas,
        costBudgets: budgets,
        alertConfig: config.alerts,
        webhookUrl: config.webhookUrl,
        webhookSecret: config.webhookSecret,
        masterEnabled: config.enabled !== false,
        enabledTools: config.tools,
        nowMs,
      });
    } catch {}
  }
  return resultQuotas;
}
