import {
  STATS_MODEL_SQL,
  shiftLocalDayStartMs,
  toLocalDateKey,
} from './helpers.mjs';

// Keep endpoints and extrema of each time bucket. Cycles are computed from
// every valid observation before reducing the chart payload.
function sampleHistory(points, budget) {
  if (points.length <= budget) return points;
  const first = points[0], last = points.at(-1);
  const width = Math.max(1, (last.capturedAtMs - first.capturedAtMs) / Math.floor((budget - 2) / 2));
  const keep = new Set([first, last]);
  let bucket = -1, low, high;
  for (const pt of points) {
    const key = Math.floor((pt.capturedAtMs - first.capturedAtMs) / width);
    if (key !== bucket) {
      if (low) { keep.add(low); keep.add(high); }
      bucket = key;
      low = high = pt;
    }
    if (pt.remainingPct < low.remainingPct) low = pt;
    if (pt.remainingPct > high.remainingPct) high = pt;
  }
  keep.add(low);
  keep.add(high);
  return points.filter(p => keep.has(p));
}

export function queryQuotaHistory(
  db,
  { tool, accountKey = null, windowId = null, hours = 168, limit = null, nowMs = Date.now() } = {}
) {
  if (!tool) return { tool: null, accountKey: null, hours, series: [], cycles: [] };
  const safeHours = Math.min(24 * 90, Math.max(1, Number(hours) || 168));
  const safeLimit = Math.min(5000, Math.max(10, Math.trunc(Number(limit) || 1500)));
  const sinceMs = Math.round(nowMs - safeHours * 3600_000);
  const clauses = ['tool = ?', 'captured_at_ms BETWEEN ? AND ?', '(reset_at_ms IS NULL OR reset_at_ms > captured_at_ms)'];
  const params = [String(tool), sinceMs, nowMs];
  // Old process snapshots cannot be assigned to any real account.
  if (tool === 'antigravity') {
    clauses.push("account_key NOT LIKE 'pid:%' AND account_key NOT LIKE 'root:%' AND account_key != 'default'");
  }
  if (accountKey) {
    clauses.push('account_key = ?');
    params.push(String(accountKey));
  }
  if (windowId) {
    clauses.push('window_id = ?');
    params.push(String(windowId));
  }
  const rows = db
    .prepare(
      `SELECT account_key, window_id, window_title, window_kind, remaining_pct, pace_pct,
              window_seconds, reset_at_ms, captured_at_ms
       FROM quota_snapshots
       WHERE ${clauses.join(' AND ')}
       ORDER BY captured_at_ms DESC, id DESC
       LIMIT ?`
    )
    // Explicit limits keep the existing most-recent-N API. Chart queries
    // read the whole requested range instead of truncating it globally.
    .all(...params, limit == null ? -1 : safeLimit).reverse();

  const seriesMap = new Map();
  const cycleMap = new Map();
  for (const r of rows) {
    const sKey = `${r.account_key}\0${r.window_id}`;
    if (!seriesMap.has(sKey)) {
      seriesMap.set(sKey, {
        accountKey: r.account_key,
        windowId: r.window_id,
        windowTitle: r.window_title || r.window_id,
        windowKind: r.window_kind || null,
        windowSeconds: r.window_seconds ?? null,
        points: [],
      });
    }
    seriesMap.get(sKey).points.push({
      capturedAtMs: r.captured_at_ms,
      remainingPct: r.remaining_pct,
      pacePct: r.pace_pct ?? null,
      resetAtMs: r.reset_at_ms ?? null,
    });

    const cKey = `${r.account_key}\0${r.window_id}\0${r.reset_at_ms ?? 'none'}`;
    if (!cycleMap.has(cKey)) {
      cycleMap.set(cKey, {
        accountKey: r.account_key,
        windowId: r.window_id,
        windowTitle: r.window_title || r.window_id,
        windowKind: r.window_kind || null,
        resetAtMs: r.reset_at_ms ?? null,
        minRemainingPct: r.remaining_pct,
        maxRemainingPct: r.remaining_pct,
        firstCapturedAtMs: r.captured_at_ms,
        lastCapturedAtMs: r.captured_at_ms,
        pointCount: 0,
      });
    }
    const c = cycleMap.get(cKey);
    if (r.remaining_pct < c.minRemainingPct) c.minRemainingPct = r.remaining_pct;
    if (r.remaining_pct > c.maxRemainingPct) c.maxRemainingPct = r.remaining_pct;
    c.lastCapturedAtMs = r.captured_at_ms;
    c.pointCount += 1;
  }

  if (limit == null) {
    const budget = Math.max(64, Math.floor(safeLimit / Math.max(1, seriesMap.size)));
    for (const series of seriesMap.values()) series.points = sampleHistory(series.points, budget);
  }
  return {
    tool: String(tool),
    accountKey: accountKey || null,
    hours: safeHours,
    series: Array.from(seriesMap.values()),
    cycles: Array.from(cycleMap.values()).sort((a, b) => b.lastCapturedAtMs - a.lastCapturedAtMs).slice(0, 20),
  };
}

// A sharp change after inactivity is a signal, not evidence of a provider's cache lifetime.
function cacheSample(model, host, start, end, duration, input, read) {
  const validStart = start > 0 && start <= end ? start : duration > 0 ? end - duration : null;
  return { model, host, start: validStart, end, input, read,
    rate: input > 0 ? Math.min(100, Math.max(0, read / input * 100)) : null };
}

function compareCache(prev, curr) {
  if (!prev || !curr.model || curr.model === 'unknown' || curr.model !== prev.model ||
      curr.host !== prev.host || curr.host === 'cursor-cloud' ||
      !curr.start || curr.start < prev.end || curr.rate === null || prev.rate === null) return null;
  const gap = curr.start - prev.end;
  const delta = prev.rate - curr.rate;
  const drop = prev.rate >= 40 && delta >= 25 ? Number(delta.toFixed(1)) : null;
  const longGap = gap > 5 * 60_000;
  return { gap, drop, longGap, suspected: longGap && drop !== null };
}

export function querySessionTurns(
  db,
  batchEnrichRows,
  { tool, sessionId, limit = 200 } = {}
) {
  if (!tool || !sessionId) return { tool: tool || null, sessionId: sessionId || null, turns: [], summary: null };
  const safeLimit = Math.min(500, Math.max(1, Math.trunc(Number(limit) || 200)));
  const rows = db
    .prepare(
      `SELECT * FROM turns
       WHERE tool = ? AND session_id = ?
       ORDER BY completed_at_ms ASC, turn_uid ASC
       LIMIT ?`
    )
    .all(String(tool), String(sessionId), safeLimit);
  const enriched = batchEnrichRows(rows);
  let prevTurn = null;
  let cumulativeCostUsd = 0;
  let ttlDropCount = 0;
  let peakInputTokens = 0;
  const timeline = enriched.map((t, idx) => {
    const sample = cacheSample(t.model, t.host, t.startedAtMs, t.completedAtMs, t.durationMs,
      t.totalInputTokens, t.cacheReadTokens);
    const comparison = compareCache(prevTurn, sample);
    const gapFromPrevMs = prevTurn && sample.start ? Math.max(0, sample.start - prevTurn.end) : null;
    const cacheDropPct = comparison?.drop ?? null;
    const cacheTtlSuspected = comparison?.suspected ?? false;
    if (cacheTtlSuspected) ttlDropCount++;
    const thinkingRatioPct =
      typeof t.thinkingTokens === 'number' && t.outputTokens > 0
        ? Number(Math.min(100, (t.thinkingTokens / Math.max(1, t.outputTokens)) * 100).toFixed(1))
        : null;
    if (typeof t.estimatedCostUsd === 'number' && Number.isFinite(t.estimatedCostUsd)) {
      cumulativeCostUsd += t.estimatedCostUsd;
    }
    if ((t.totalInputTokens || 0) > peakInputTokens) {
      peakInputTokens = t.totalInputTokens || 0;
    }
    prevTurn = sample;
    return {
      index: idx + 1,
      ...t,
      gapFromPrevMs,
      cacheDropPct,
      cacheTtlSuspected,
      thinkingRatioPct,
      cumulativeCostUsd: Number(cumulativeCostUsd.toFixed(6)),
    };
  });
  return {
    tool: String(tool),
    sessionId: String(sessionId),
    turns: timeline,
    summary: {
      turnCount: timeline.length,
      cloudTurnCount: rows.filter(r => r.host === 'cursor-cloud').length,
      ttlDropCount,
      peakInputTokens,
      totalCostUsd: Number(cumulativeCostUsd.toFixed(6)),
      firstTurnAtMs: timeline[0]?.completedAtMs ?? null,
      lastTurnAtMs: timeline[timeline.length - 1]?.completedAtMs ?? null,
    },
  };
}

function filterEnabled(clauses, params, tool, enabledTools) {
  if (tool && tool !== 'all') return;
  const disabled = Object.keys(enabledTools || {}).filter(k => enabledTools[k] === false);
  if (!disabled.length) return;
  clauses.push(`tool NOT IN (${disabled.map(() => '?').join(',')})`);
  params.push(...disabled);
}

export function queryAnalytics(
  db,
  { days = 7, tool = null, enabledTools = null, nowMs = Date.now(), idleGapMs = 15 * 60_000 } = {}
) {
  const resolvedDays = days === 0 || days === 'all' ? 0 : Math.min(36500, Math.max(1, Math.round(Number(days) || 7)));
  const sinceMs = resolvedDays === 0 ? 0 : shiftLocalDayStartMs(nowMs, -(resolvedDays - 1));
  const clauses = ['completed_at_ms >= ?', STATS_MODEL_SQL];
  const params = [sinceMs];
  filterEnabled(clauses, params, tool, enabledTools);
  if (tool && tool !== 'all') {
    clauses.push('tool = ?');
    params.push(String(tool));
  }
  const rows = db
    .prepare(
      `SELECT tool, host, model, session_id, started_at_ms, completed_at_ms, duration_ms,
              total_input_tokens, cache_read_tokens, cache_write_tokens, uncached_input_tokens
       FROM turns
       WHERE ${clauses.join(' AND ')}
       ORDER BY completed_at_ms ASC, turn_uid ASC`
    )
    .all(...params);

  const intervals = [];
  const hourly = Array.from({ length: 24 }, (_, hour) => ({ hour, turnCount: 0, activeMinutes: 0 }));
  const activeDaySet = new Set();
  let totalIn = 0;
  let totalCacheRead = 0;
  let totalCacheWrite = 0;
  let ttlDropCount = 0;
  let uncachedAfterDropTokens = 0;
  const prevBySession = new Map();

  const shortGap = { turns: 0, input: 0, read: 0 };
  const longGap = { turns: 0, input: 0, read: 0 };
  const summarize = ({ turns, input, read }) => ({
    turns, ratePct: input > 0 ? Number(Math.min(100, read / input * 100).toFixed(1)) : null,
  });
  let cloudTurnCount = 0;
  for (const r of rows) {
    const tin = Number(r.total_input_tokens) || 0;
    const cr = Number(r.cache_read_tokens) || 0;
    const cw = Number(r.cache_write_tokens) || 0;
    const uin = Number(r.uncached_input_tokens) || 0;
    totalIn += tin;
    totalCacheRead += cr;
    totalCacheWrite += cw;

    const end = Number(r.completed_at_ms) || 0;
    if (end <= 0) continue;
    if (r.host !== 'cursor-cloud') hourly[new Date(end).getHours()].turnCount += 1;
    // Cloud billing rows carry usage but no reliable work intervals.
    if (r.host === 'cursor-cloud') {
      cloudTurnCount++;
      continue;
    }
    const rawStart = Number(r.started_at_ms);
    const rawDur = Number(r.duration_ms);
    const span =
      Number.isFinite(rawStart) && rawStart > 0 && rawStart <= end && end - rawStart <= 6 * 3600_000
        ? end - rawStart
        : Math.min(Math.max(Number.isFinite(rawDur) && rawDur > 0 ? rawDur : 15_000, 5_000), 10 * 60_000);
    const start = end - span;
    intervals.push([start, end]);

    activeDaySet.add(toLocalDateKey(end));

    const sKey = `${r.tool}\0${r.session_id}`;
    const sample = cacheSample(r.model, r.host, rawStart, end, rawDur, tin, cr);
    const comparison = compareCache(prevBySession.get(sKey), sample);
    if (comparison) {
      const group = comparison.longGap ? longGap : shortGap;
      group.turns++;
      group.input += tin;
      group.read += cr;
      if (comparison.suspected) {
        ttlDropCount++;
        uncachedAfterDropTokens += uin;
      }
    }
    prevBySession.set(sKey, sample);
  }

  intervals.sort((a, b) => a[0] - b[0]);
  const merged = [];
  for (const [s, e] of intervals) {
    if (merged.length === 0) {
      merged.push([s, e]);
      continue;
    }
    const last = merged[merged.length - 1];
    if (s - last[1] <= idleGapMs) {
      if (e > last[1]) last[1] = e;
    } else {
      merged.push([s, e]);
    }
  }
  let totalActiveMs = 0;
  let longestSessionMs = 0;
  for (const [s, e] of merged) {
    const dur = Math.max(0, e - s);
    totalActiveMs += dur;
    // Split the same merged intervals used for totals at local hour boundaries.
    for (let cursor = s; cursor < e;) {
      const date = new Date(cursor);
      const hour = date.getHours();
      const next = Math.min(e, date.setHours(hour + 1, 0, 0, 0));
      if (next <= cursor) break;
      hourly[hour].activeMinutes += (next - cursor) / 60_000;
      cursor = next;
    }
    if (dur > longestSessionMs) longestSessionMs = dur;
  }

  const activeMinutes = Number((totalActiveMs / 60_000).toFixed(1));
  const activeHours = Number((activeMinutes / 60).toFixed(2));
  const activeDays = activeDaySet.size;
  return {
    days: resolvedDays,
    tool: tool && tool !== 'all' ? String(tool) : null,
    turnCount: rows.length,
    conversationTurnCount: rows.length - cloudTurnCount,
    cloudTurnCount,
    activeMinutes,
    activeHours,
    activeDays,
    avgMinutesPerActiveDay: activeDays > 0 ? Number((activeMinutes / activeDays).toFixed(1)) : 0,
    longestSessionMinutes: Number((longestSessionMs / 60_000).toFixed(1)),
    hourly: hourly.map((h) => ({
      hour: h.hour,
      turnCount: h.turnCount,
      activeMinutes: Number(h.activeMinutes.toFixed(1)),
    })),
    cacheDiagnostics: {
      avgCacheRatePct: totalIn > 0 ? Number(((totalCacheRead / totalIn) * 100).toFixed(1)) : null,
      ttlDropCount,
      totalCacheReadTokens: totalCacheRead,
      totalCacheWriteTokens: totalCacheWrite,
      uncachedAfterDropTokens,
      shortGap: summarize(shortGap),
      longGap: summarize(longGap),
    },
  };
}

export function queryExportRows(
  db,
  ensureRollupsReady,
  { granularity = 'daily', days = 30, tool = null, enabledTools = null, limit = 10000, nowMs = Date.now() } = {}
) {
  ensureRollupsReady();
  const resolvedDays = days === 0 || days === 'all' ? 0 : Math.min(36500, Math.max(1, Math.round(Number(days) || 30)));
  const sinceMs = resolvedDays === 0 ? 0 : shiftLocalDayStartMs(nowMs, -(resolvedDays - 1));
  const sinceDay = toLocalDateKey(sinceMs);
  const safeLimit = Math.min(50000, Math.max(1, Math.trunc(Number(limit) || 10000)));
  const toolFilter = tool && tool !== 'all' ? String(tool) : null;

  if (granularity === 'turns') {
    const clauses = ['completed_at_ms >= ?', STATS_MODEL_SQL];
    const params = [sinceMs];
    filterEnabled(clauses, params, toolFilter, enabledTools);
    if (toolFilter) {
      clauses.push('tool = ?');
      params.push(toolFilter);
    }
    return db
      .prepare(
        `SELECT turn_uid AS turnUid, tool, host, account_id AS accountId, session_id AS sessionId,
                turn_id AS turnId, model, workspace_path AS workspacePath,
                completed_at_ms AS completedAtMs, local_day AS localDay,
                CASE WHEN host='cursor-cloud' THEN 'bill' ELSE 'turn' END AS recordType,
                CASE WHEN host='cursor-cloud' THEN 0 ELSE call_count END AS confirmedCallCount,
                call_count AS callCount, total_input_tokens AS totalInputTokens,
                cache_read_tokens AS cacheReadTokens, cache_write_tokens AS cacheWriteTokens,
                output_tokens AS outputTokens, thinking_tokens AS thinkingTokens,
                tps, ttft_ms AS ttftMs, duration_ms AS durationMs,
                CASE WHEN cached_cost_priced = 0 OR cached_cost_partial = 1 THEN 1 ELSE 0 END AS unpricedTurnCount,
                CASE WHEN cached_cost_priced = 1 THEN cached_cost_usd ELSE NULL END AS estimatedCostUsd,
                CASE WHEN cached_cost_priced = 1 THEN cached_savings_usd ELSE NULL END AS cacheSavingsUsd
         FROM turns
         WHERE ${clauses.join(' AND ')}
         ORDER BY completed_at_ms DESC
         LIMIT ?`
      )
      .all(...params, safeLimit);
  }

  if (granularity === 'sessions') {
    const clauses = ['completed_at_ms >= ?', STATS_MODEL_SQL];
    const params = [sinceMs];
    filterEnabled(clauses, params, toolFilter, enabledTools);
    if (toolFilter) {
      clauses.push('tool = ?');
      params.push(toolFilter);
    }
    return db
      .prepare(
        `SELECT tool, session_id AS sessionId,
                MAX(workspace_path) AS workspacePath,
                MAX(model) AS model,
                COUNT(*) AS turnCount,
                SUM(host='cursor-cloud') AS cloudTurnCount,
                SUM(host!='cursor-cloud') AS conversationTurnCount,
                SUM(CASE WHEN host!='cursor-cloud' THEN call_count ELSE 0 END) AS confirmedCallCount,
                SUM(call_count) AS callCount,
                SUM(total_input_tokens) AS totalInputTokens,
                SUM(cache_read_tokens) AS cacheReadTokens,
                SUM(output_tokens) AS outputTokens,
                SUM(COALESCE(thinking_tokens, 0)) AS thinkingTokens,
                SUM(CASE WHEN cached_cost_priced = 0 OR cached_cost_partial = 1 THEN 1 ELSE 0 END) AS unpricedTurnCount,
                SUM(CASE WHEN cached_cost_priced = 1 THEN cached_cost_usd END) AS estimatedCostUsd,
                MIN(completed_at_ms) AS firstTurnAtMs,
                MAX(completed_at_ms) AS lastTurnAtMs
         FROM turns
         WHERE ${clauses.join(' AND ')}
         GROUP BY tool, session_id
         ORDER BY lastTurnAtMs DESC
         LIMIT ?`
      )
      .all(...params, safeLimit);
  }

  // Default: daily
  const clauses = ["model NOT LIKE 'grok-bot%'"];
  const params = [];
  filterEnabled(clauses, params, toolFilter, enabledTools);
  if (resolvedDays > 0) {
    clauses.push('local_day >= ?');
    params.push(sinceDay);
  }
  if (toolFilter) {
    clauses.push('tool = ?');
    params.push(toolFilter);
  }
  return db
    .prepare(
      `SELECT local_day AS date,
              SUM(turn_count) AS turnCount,
              SUM(cloud_count) AS cloudTurnCount,
              SUM(turn_count-cloud_count) AS conversationTurnCount,
              SUM(call_count-cloud_count) AS confirmedCallCount,
              SUM(call_count) AS callCount,
              SUM(total_input_tokens) AS totalInputTokens,
              SUM(cache_read_tokens) AS cacheReadTokens,
              SUM(output_tokens) AS outputTokens,
              SUM(thinking_tokens) AS thinkingTokens,
              SUM(total_input_tokens + output_tokens) AS totalTokens,
              SUM(unpriced_turn_count) AS unpricedTurnCount,
              CASE WHEN SUM(priced_turn_count) > 0 THEN SUM(cost_usd_sum) END AS estimatedCostUsd,
              SUM(savings_usd_sum) AS cacheSavingsUsd
       FROM daily_rollup
       WHERE ${clauses.join(' AND ')}
       GROUP BY local_day
       ORDER BY local_day DESC
       LIMIT ?`
    )
    .all(...params, safeLimit);
}
