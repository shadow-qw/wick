import AITurnMeterCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension MeterViewModel {
  var currentUsageScope: UsageQueryKey {
    UsageQueryKey(days: usageDays, toolFilter: usageToolFilter)
  }

  var matchedUsageData: UsageSummaryResponse? {
    guard let data = usageData, currentUsageScope.matches(data) else { return nil }
    return data
  }

  var canExportUsageCsv: Bool {
    UsageFetchGate.canExportCsv(data: usageData, activeScope: currentUsageScope)
  }
  // The heatmap always covers 18 weeks regardless of the range picker; fetch its own
  // 130-day slice so a 7-day filter does not blank most cells. Failures retry on the
  // next popover open instead of latching empty forever.
  func fetchHeatmapIfNeeded(force: Bool = false) {
    let tool = usageToolFilter
    if heatmapTool != tool {
      heatmapTool = tool
      heatmapDaily = []
      heatmapFetchedAt = .distantPast
    } else if !force && (heatmapLoading || Date().timeIntervalSince(heatmapFetchedAt) < 600) {
      return
    }
    heatmapSeq &+= 1
    let seq = heatmapSeq
    heatmapLoading = true
    Task {
      defer { if seq == heatmapSeq { heatmapLoading = false } }
      var query: [(String, String?)] = [("days", "130"), ("quotas", "0")]
      if tool != "all" { query.append(("tool", tool)) }
      guard let url = daemonUrl("/v1/usage", query: query) else { return }
      let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 10)
      guard let (data, _) = try? await DaemonAuth.localSession.data(for: req),
            let decoded = try? JSONDecoder().decode(UsageSummaryResponse.self, from: data),
            seq == heatmapSeq, tool == usageToolFilter,
            UsageQueryKey(days: 130, toolFilter: tool).matches(decoded) else { return }
      heatmapDaily = decoded.daily
      heatmapFetchedAt = Date()
    }
  }

  private static let managerCli = "/Applications/Antigravity Manager.app/Contents/MacOS/am"

  var canRefreshAntigravity: Bool {
    isActiveOverall && isToolEnabled("antigravity") &&
      FileManager.default.isExecutableFile(atPath: Self.managerCli)
  }

  // Manager can take longer than the daemon's usage budget. Keep the last
  // values visible until the explicit refresh finishes, then reread the cache.
  func refreshAntigravityAccounts() {
    guard canRefreshAntigravity, !antigravityRefreshing else { return }
    antigravityRefreshing = true
    antigravityRefreshFailed = false
    let cli = Self.managerCli
    Task {
      let result = await Task.detached(priority: .utility) {
        Self.runSync(cli, ["refresh"], timeoutSec: 30)
      }.value
      antigravityRefreshing = false
      antigravityRefreshFailed = result != 0
      fetchUsageSummary(forceRefresh: true)
    }
  }

  func fetchUsageSummary(silent: Bool = false, forceRefresh: Bool = false) {
    let toolFilter = usageToolFilter
    let days = usageDays
    let activeScope = UsageQueryKey(days: days, toolFilter: toolFilter)
    let lastScope = UsageQueryKey(days: usageLastDays, toolFilter: usageLastFilter)
    if UsageFetchGate.shouldSkipFetch(
      silent: silent,
      forceRefresh: forceRefresh,
      inFlightIsForce: usageInFlightIsForce,
      loading: usageTask != nil,
      activeScope: activeScope,
      lastScope: lastScope,
      elapsedSinceLastStart: Date().timeIntervalSince(usageLastStartedAt)
    ) {
      return
    }
    var query: [(String, String?)] = [("days", "\(days)")]
    if toolFilter != "all" { query.append(("tool", toolFilter)) }
    if forceRefresh { query.append(("refresh", "1")) }
    guard let url = daemonUrl("/v1/usage", query: query) else { return }
    usageTask?.cancel()
    if activeScope != lastScope {
      analyticsTask?.cancel()
      analyticsSeq &+= 1
      usageAnalytics = nil
      usageRefreshFailed = false
    }
    usageFetchSeq &+= 1
    let seq = usageFetchSeq
    usageInFlightIsForce = forceRefresh
    usageLastStartedAt = Date()
    usageLastFilter = toolFilter
    usageLastDays = days
    usageLoading = !silent || activeScope != lastScope
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 20)

    usageTask = DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      let http = resp as? HTTPURLResponse
      let parsed: UsageSummaryResponse? = (http?.statusCode == 200 && data != nil)
        ? (try? JSONDecoder().decode(UsageSummaryResponse.self, from: data!))
        : nil
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.usageFetchSeq == seq else { return }
        self.usageTask = nil
        self.usageLoading = false
        self.usageInFlightIsForce = false
        guard let parsed = parsed else {
          self.usageRefreshFailed = true
          return
        }
        guard UsageFetchGate.shouldAcceptResponse(
          requestSeq: seq,
          currentSeq: self.usageFetchSeq,
          response: parsed,
          activeScope: self.currentUsageScope
        ) else {
          if activeScope != self.currentUsageScope { self.fetchUsageSummary() }
          else { self.usageRefreshFailed = true }
          return
        }
        self.usageRefreshFailed = false
        self.resumeExpiredSessions(parsed)
        self.usageData = parsed
        if let dir = parsed.providersDir, !dir.isEmpty {
          self.providersDir = dir
        }
        if let extList = parsed.externalProviders {
          self.applyExternalProviders(extList)
        }
        self.lastSyncedAt = Date()
        self.lastUsageRefreshAt = Date()
        if toolFilter == "all" && self.usageToolFilter == "all" {
          self.todaySummary = parsed.today
        }
        self.evaluateAlerts()
        self.onStateUpdated?()
        if self.settingsPane == .usage && self.hasVisibleAppWindow {
          self.fetchAnalytics(days: days, tool: toolFilter)
        }
      }
    }
    usageTask?.resume()
  }

  func incidentStatus(for toolKey: String) -> ProviderIncidentStatus? {
    if let direct = incidents[toolKey] { return direct }
    if toolKey == "antigravity" || toolKey == "gemini-cli" {
      return incidents["google"]
    }
    return nil
  }

  func fetchAnalytics(days: Int? = nil, tool: String? = nil) {
    let targetDays = days ?? usageDays
    let targetTool = tool ?? usageToolFilter
    var query: [(String, String?)] = [("days", "\(targetDays)")]
    if targetTool != "all" { query.append(("tool", targetTool)) }
    guard let url = daemonUrl("/v1/analytics", query: query) else { return }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 8)
    analyticsTask?.cancel()
    analyticsSeq &+= 1
    let seq = analyticsSeq
    analyticsTask = DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      let result = (resp as? HTTPURLResponse)?.statusCode == 200
        ? data.flatMap { try? JSONDecoder().decode(UsageAnalyticsResponse.self, from: $0) } : nil
      DispatchQueue.main.async { [weak self] in
        guard let self, self.analyticsSeq == seq else { return }
        self.analyticsTask = nil
        guard self.usageDays == targetDays, self.usageToolFilter == targetTool,
              let result, result.days == targetDays, (result.tool ?? "all") == targetTool else { return }
        self.usageAnalytics = result
      }
    }
    analyticsTask?.resume()
  }

  func fetchIncidents(refresh: Bool = false) {
    let query: [(String, String?)] = refresh ? [("refresh", "1")] : []
    guard let url = daemonUrl("/v1/incidents", query: query) else { return }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 10)
    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      guard (resp as? HTTPURLResponse)?.statusCode == 200,
            let data,
            let parsed = try? JSONDecoder().decode(IncidentsResponse.self, from: data) else {
        return
      }
      DispatchQueue.main.async { [weak self] in
        self?.incidents = parsed.incidents
      }
    }.resume()
  }

  func fetchQuotaHistory(tool: String, account: String? = nil, hours: Int = 168) async -> QuotaHistoryResponse? {
    var query: [(String, String?)] = [("tool", tool), ("hours", "\(hours)")]
    if let account, !account.isEmpty { query.append(("account", account)) }
    guard let url = daemonUrl("/v1/quota/history", query: query) else { return nil }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 6)
    guard let (data, resp) = try? await DaemonAuth.localSession.data(for: req),
          (resp as? HTTPURLResponse)?.statusCode == 200 else {
      return nil
    }
    return try? JSONDecoder().decode(QuotaHistoryResponse.self, from: data)
  }

  func fetchSessionTurns(tool: String, sessionId: String) async -> SessionTimelineResponse? {
    guard let url = daemonUrl("/v1/sessions/turns", query: [("tool", tool), ("sessionId", sessionId)]) else {
      return nil
    }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 6)
    guard let (data, resp) = try? await DaemonAuth.localSession.data(for: req),
          (resp as? HTTPURLResponse)?.statusCode == 200 else {
      return nil
    }
    return try? JSONDecoder().decode(SessionTimelineResponse.self, from: data)
  }
  func fetchRecentTurns(silent: Bool = false) {
    var query: [(String, String?)] = [("limit", "80")]
    if recentTurnsFilterTool != "all" { query.append(("tool", recentTurnsFilterTool)) }
    guard let url = daemonUrl("/v1/turns", query: query) else { return }
    turnsFetchSeq &+= 1
    let seq = turnsFetchSeq
    if !silent { recentTurnsLoading = true }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 4)

    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      let http = resp as? HTTPURLResponse
      let parsed: TurnsListResponse? = (http?.statusCode == 200 && data != nil)
        ? (try? JSONDecoder().decode(TurnsListResponse.self, from: data!))
        : nil
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.turnsFetchSeq == seq else { return }
        self.recentTurnsLoading = false
        guard let parsed = parsed else {
          return
        }
        self.recentTurns = parsed.turns
      }
    }.resume()
  }

  func fetchRecentSessions(refresh: Bool = false) {
    var query: [(String, String?)] = [("limit", "50")]
    if recentTurnsFilterTool != "all" { query.append(("tool", recentTurnsFilterTool)) }
    if refresh { query.append(("refresh", "1")) }
    guard let url = daemonUrl("/v1/sessions", query: query) else { return }
    sessionsFetchSeq &+= 1
    let seq = sessionsFetchSeq
    recentSessionsLoading = true
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 6)

    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      let http = resp as? HTTPURLResponse
      let parsed: SessionsListResponse? = (http?.statusCode == 200 && data != nil)
        ? (try? JSONDecoder().decode(SessionsListResponse.self, from: data!))
        : nil
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.sessionsFetchSeq == seq else { return }
        self.recentSessionsLoading = false
        if let parsed {
          self.recentSessionsList = parsed.sessions
        }
      }
    }.resume()
  }

  func openTurnsForDate(_ isoDay: String, tool: String? = nil) {
    recentTurnsDateFilter = isoDay
    recentTurnsSearch = ""
    if let tool {
      recentTurnsFilterTool = tool
    }
    openSettingsPane(.turns)
    performServerSearch(cursor: nil)
  }

  /// Debounced full-history server search backed by /v1/turns/search.
  func scheduleServerSearch() {
    searchDebounceWork?.cancel()
    let q = recentTurnsSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasDate = !(recentTurnsDateFilter?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    if q.isEmpty && !hasDate {
      searchSeq &+= 1
      searchResults = []
      searchNextCursor = nil
      searchLoading = false
      return
    }
    let work = DispatchWorkItem { [weak self] in
      self?.performServerSearch(cursor: nil)
    }
    searchDebounceWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
  }

  func performServerSearch(cursor: String?) {
    let q = recentTurnsSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    let isoDay = recentTurnsDateFilter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !q.isEmpty || !isoDay.isEmpty else { return }
    var query: [(String, String?)] = [("limit", "50")]
    if !q.isEmpty { query.append(("q", q)) }
    if recentTurnsFilterTool != "all" { query.append(("tool", recentTurnsFilterTool)) }
    if !isoDay.isEmpty, let bounds = MeterFormat.localDayBoundsMs(isoDay: isoDay) {
      query.append(("from", "\(Int64(bounds.startMs))"))
      query.append(("to", "\(Int64(bounds.endMs))"))
    }
    if let cursor, !cursor.isEmpty { query.append(("cursor", cursor)) }
    guard let url = daemonUrl("/v1/turns/search", query: query) else { return }
    searchSeq &+= 1
    let seq = searchSeq
    searchLoading = true
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 6)
    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      let http = resp as? HTTPURLResponse
      let parsed: TurnsSearchResponse? = (http?.statusCode == 200 && data != nil)
        ? (try? JSONDecoder().decode(TurnsSearchResponse.self, from: data!))
        : nil
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.searchSeq == seq else { return }
        self.searchLoading = false
        guard let parsed = parsed else { return }
        if cursor != nil {
          self.searchResults.append(contentsOf: parsed.turns)
        } else {
          self.searchResults = parsed.turns
        }
        self.searchNextCursor = parsed.nextCursor
      }
    }.resume()
  }

  func exportUsageCsv() {
    guard let data = matchedUsageData else { return }
    let privateExport = privacyMode
    var lines = [privateExport ? "date,turns,cloud_bills" : "date,turns,cloud_bills,total_input_tokens,output_tokens,total_tokens,estimated_cost_usd,cache_savings_usd"]
    for pt in data.daily where pt.totalTokens > 0 || pt.turnCount > 0 {
      if privateExport {
        lines.append("\(pt.date),\(pt.conversationTurnCount),\(pt.cloudTurnCount ?? 0)")
        continue
      }
      let usdStr = pt.estimatedCostUsd.map { String(format: "%.6f", locale: Self.posixLocale, $0) } ?? ""
      let savStr = pt.cacheSavingsUsd.map { String(format: "%.6f", locale: Self.posixLocale, $0) } ?? ""
      lines.append("\(pt.date),\(pt.conversationTurnCount),\(pt.cloudTurnCount ?? 0),\(pt.totalInputTokens),\(pt.outputTokens),\(pt.totalTokens),\(usdStr),\(savStr)")
    }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.nameFieldStringValue = UsageQueryKey(response: data).csvFilename
    if panel.runModal() == .OK, let url = panel.url, privacyMode == privateExport {
      do {
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        statusBanner = "已导出用量账单：\(url.lastPathComponent)"
        bannerIsError = false
      } catch {
        bannerIsError = true
        statusBanner = "导出 CSV 失败：\(error.localizedDescription)"
      }
    }
  }

  private func exportMatchesPrivacy(_ response: URLResponse?, requested: Bool) -> Bool {
    let masked = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Wick-Redacted") == "1"
    guard requested == privacyMode, !privacyMode || masked else {
      bannerIsError = true
      statusBanner = "隐私设置已变化或后台未完成脱敏，请重新导出"
      return false
    }
    return true
  }

  func exportData(granularity: String, format: String, days: Int? = nil, tool: String? = nil) {
    let targetDays = days ?? usageDays
    let targetTool = tool ?? usageToolFilter
    var query: [(String, String?)] = [
      ("granularity", granularity),
      ("format", format),
      ("days", "\(targetDays)"),
    ]
    if targetTool != "all" { query.append(("tool", targetTool)) }
    let privateExport = privacyMode
    if privateExport { query.append(("privacy", "1")) }
    guard let url = daemonUrl("/v1/export", query: query) else { return }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 15)
    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, err in
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if let err {
          self.bannerIsError = true
          self.statusBanner = "导出失败：\(err.localizedDescription)"
          return
        }
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let data else {
          self.bannerIsError = true
          self.statusBanner = "导出失败：服务未响应"
          return
        }
        guard self.exportMatchesPrivacy(resp, requested: privateExport) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == "json" ? .json : .commaSeparatedText]
        panel.nameFieldStringValue = "ai-turn-meter-\(granularity)-\(targetTool).\(format == "json" ? "json" : "csv")"
        if panel.runModal() == .OK, let dst = panel.url, self.exportMatchesPrivacy(resp, requested: privateExport) {
          do {
            try data.write(to: dst, options: .atomic)
            self.bannerIsError = false
            self.statusBanner = "已导出：\(dst.lastPathComponent)"
          } catch {
            self.bannerIsError = true
            self.statusBanner = "写入文件失败：\(error.localizedDescription)"
          }
        }
      }
    }.resume()
  }

  // MARK: - Daily Thermal Receipt Actions

  func setReceiptCurrencyMode(_ mode: String) {
    receiptCurrencyMode = mode
    UserDefaults.standard.set(mode, forKey: PrefKey.receiptCurrencyMode)
  }

  func setReceiptMetricMode(_ mode: String) {
    let normalized = mode == "tokens" ? "tokens" : "cost"
    receiptMetricMode = normalized
    UserDefaults.standard.set(normalized, forKey: PrefKey.receiptMetricMode)
  }

  func setReceiptUsdToCny(_ rate: Double) {
    let clamped = max(0.01, min(1000.0, rate))
    receiptUsdToCny = clamped
    UserDefaults.standard.set(clamped, forKey: PrefKey.receiptUsdToCny)
  }

  func setReceiptTheme(_ theme: String) {
    receiptTheme = theme
    UserDefaults.standard.set(theme, forKey: PrefKey.receiptTheme)
  }

  func setReceiptHideProjects(_ hide: Bool) {
    receiptHideProjects = hide
    UserDefaults.standard.set(hide, forKey: PrefKey.receiptHideProjects)
  }

  func formatReceiptMoney(_ usd: Double?) -> String {
    guard let usd = usd, usd.isFinite else { return "N/A" }
    let rate = receiptUsdToCny > 0 ? receiptUsdToCny : 7.0
    func fmt(_ n: Double) -> String {
      let a = abs(n)
      if a == 0 { return "0.00" }
      if a < 0.01 { return String(format: "%.4f", a) }
      return String(format: "%.2f", a)
    }
    let sign = usd < 0 ? "-" : ""
    let u = "\(sign)$\(fmt(usd))"
    let c = "\(sign)¥\(fmt(usd * rate))"
    switch receiptCurrencyMode {
    case "usd": return u
    case "cny": return c
    default: return "\(u) (\(c))"
    }
  }

  static func currentIsoDayString(now: Date = Date()) -> String {
    MeterFormat.isoDayString(from: now)
  }

  @discardableResult
  func syncReceiptDateForCurrentDayIfNeeded(now: Date = Date()) -> Bool {
    guard isReceiptDateAutoToday else { return false }
    let todayStr = Self.currentIsoDayString(now: now)
    guard receiptDate != todayStr else { return false }
    isUpdatingReceiptDateAutomatically = true
    receiptDate = todayStr
    isUpdatingReceiptDateAutomatically = false
    receiptPunchlineIndex = 0
    return true
  }

  func shiftReceiptDate(byDays delta: Int) {
    let f = MeterFormat.makeIsoDayFormatter()
    let cal = Calendar(identifier: .gregorian)
    let base = f.date(from: receiptDate) ?? Date()
    if let next = cal.date(byAdding: .day, value: delta, to: base) {
      let today = cal.startOfDay(for: Date())
      let clamped = min(cal.startOfDay(for: next), today)
      receiptDate = f.string(from: clamped)
      receiptPunchlineIndex = 0
      fetchReceipt()
    }
  }

  func selectReceiptToday() {
    let todayStr = Self.currentIsoDayString()
    isReceiptDateAutoToday = true
    isUpdatingReceiptDateAutomatically = true
    receiptDate = todayStr
    isUpdatingReceiptDateAutomatically = false
    receiptPunchlineIndex = 0
    fetchReceipt()
  }

  private func matchesReceipt(_ data: ReceiptDataResponse) -> Bool {
    data.date == receiptDate && data.scope == receiptScope &&
      data.groupBy == receiptGroupBy && data.toolFilter == usageToolFilter
  }

  var matchedReceiptData: ReceiptDataResponse? {
    guard let data = receiptData, matchesReceipt(data) else { return nil }
    return data
  }

  func fetchReceipt(silent: Bool = false) {
    syncReceiptDateForCurrentDayIfNeeded()
    var comps = URLComponents(string: "http://127.0.0.1:\(daemonPort)/v1/receipt")
    var q: [URLQueryItem] = [
      URLQueryItem(name: "date", value: receiptDate),
      URLQueryItem(name: "scope", value: receiptScope),
      URLQueryItem(name: "groupBy", value: receiptGroupBy),
    ]
    if usageToolFilter != "all" {
      q.append(URLQueryItem(name: "tool", value: usageToolFilter))
    }
    comps?.queryItems = q
    guard let url = comps?.url else { return }
    receiptFetchSeq &+= 1
    let seq = receiptFetchSeq
    if !silent || matchedReceiptData == nil {
      receiptLoading = true
      receiptError = nil
    }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 20)

    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, err in
      var decodedReceipt: ReceiptDataResponse? = nil
      var decodeErrDesc: String? = nil
      if err == nil, let http = resp as? HTTPURLResponse, http.statusCode == 200, let data = data {
        do {
          decodedReceipt = try JSONDecoder().decode(ReceiptDataResponse.self, from: data)
        } catch {
          decodeErrDesc = error.localizedDescription
        }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.receiptFetchSeq == seq else { return }
        self.receiptLoading = false
        if let err = err {
          self.receiptError = "无法连接本地统计服务（\(err.localizedDescription)）"
          return
        }
        guard let http = resp as? HTTPURLResponse else {
          self.receiptError = "本地统计服务无响应"
          return
        }
        if http.statusCode == 404 {
          self.receiptError = "后台守护进程版本过旧，不支持每日账单接口，请点击「同步并重启后台」"
          return
        }
        guard http.statusCode == 200, data != nil else {
          self.receiptError = "获取账单失败（HTTP \(http.statusCode)）"
          return
        }
        if let parsed = decodedReceipt {
          guard self.matchesReceipt(parsed) else {
            self.receiptError = "返回的账单与当前筛选条件不符，请刷新重试"
            return
          }
          self.receiptData = parsed
          self.receiptError = nil
        } else {
          self.receiptError = "账单数据解析失败（\(decodeErrDesc ?? "未知错误")）"
        }
      }
    }.resume()
  }

  func buildReceiptExportUrl(format: String) -> URL? {
    var comps = URLComponents(string: "http://127.0.0.1:\(daemonPort)/v1/receipt")
    var q: [URLQueryItem] = [
      URLQueryItem(name: "date", value: receiptDate),
      URLQueryItem(name: "scope", value: receiptScope),
      URLQueryItem(name: "groupBy", value: receiptGroupBy),
      URLQueryItem(name: "format", value: format),
      URLQueryItem(name: "theme", value: receiptTheme),
      URLQueryItem(name: "currency", value: receiptCurrencyMode),
      URLQueryItem(name: "metric", value: receiptMetricMode),
      URLQueryItem(name: "rate", value: String(format: "%.4g", locale: Self.posixLocale, receiptUsdToCny)),
      URLQueryItem(name: "punchline", value: String(receiptPunchlineIndex)),
    ]
    if privacyMode { q.append(URLQueryItem(name: "privacy", value: "1")) }
    if receiptHideProjects {
      q.append(URLQueryItem(name: "hideProjects", value: "1"))
    }
    if usageToolFilter != "all" {
      q.append(URLQueryItem(name: "tool", value: usageToolFilter))
    }
    comps?.queryItems = q
    return comps?.url
  }

  func copyReceiptAsciiToClipboard() {
    let privateExport = privacyMode
    guard let url = buildReceiptExportUrl(format: "ascii") else { return }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 15)
    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      DispatchQueue.main.async { [weak self] in
        guard let self = self,
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let data = data, let text = String(data: data, encoding: .utf8) else {
          self?.bannerIsError = true
          self?.statusBanner = "获取文本小票失败"
          return
        }
        guard self.exportMatchesPrivacy(resp, requested: privateExport) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        self.bannerIsError = false
        self.statusBanner = "已复制文本小票到剪贴板"
      }
    }.resume()
  }

  func exportReceiptSvg() {
    let privateExport = privacyMode
    guard let url = buildReceiptExportUrl(format: "svg") else { return }
    let req = DaemonAuth.authorizedRequest(url: url, method: "GET", timeout: 15)
    DaemonAuth.localSession.dataTask(with: req) { [weak self] data, resp, _ in
      DispatchQueue.main.async { [weak self] in
        guard let self = self,
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let data = data else {
          self?.bannerIsError = true
          self?.statusBanner = "生成 SVG 小票失败"
          return
        }
        guard self.exportMatchesPrivacy(resp, requested: privateExport) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.svg]
        panel.nameFieldStringValue = "ai-turn-meter-receipt-\(self.receiptDate).svg"
        if panel.runModal() == .OK, let outUrl = panel.url, self.exportMatchesPrivacy(resp, requested: privateExport) {
          do {
            try data.write(to: outUrl, options: .atomic)
            self.bannerIsError = false
            self.statusBanner = "已导出小票 SVG：\(outUrl.lastPathComponent)"
          } catch {
            self.bannerIsError = true
            self.statusBanner = "导出 SVG 失败：\(error.localizedDescription)"
          }
        }
      }
    }.resume()
  }
}
