import Foundation
import Testing
@testable import AITurnMeterCore

@Suite("Antigravity account quotas")
struct AntigravityQuotaTests {
  @Test("The menu preference persists and filters only Antigravity, including both cached accounts")
  func menuVisibility() throws {
    let json = #"""
    {
      "quotaWindows":[
        {"id":"ag-gemini-5h","title":"Gemini","remainingPct":95},
        {"id":"ag-claude-gpt-weekly","title":"Claude / GPT 每周","remainingPct":70}
      ],
      "quotaHint":"Claude / GPT 会话待刷新",
      "today":{"totalTokens":0,"totalInputTokens":0,"outputTokens":0,"turnCount":0,"callCount":0},
      "currentWindow":{"totalTokens":0,"turnCount":0},
      "days30":{"totalTokens":0,"turnCount":0},
      "daily30":[],"recentWindows":[],
      "accounts":[
        {"id":"1","accountEmail":"a@example.org","quotaWindows":[
          {"id":"ag-claude-gpt","title":"Claude / GPT","remainingPct":35},
          {"id":"ag-gemini","title":"Gemini","remainingPct":95}
        ]},
        {"id":"2","accountEmail":"b@example.org","stale":true,"quotaHint":"Claude / GPT 每周待刷新","quotaWindows":[
          {"id":"ag-claude-gpt-5h","title":"Claude / GPT","remainingPct":40},
          {"id":"ag-gemini-weekly","title":"Gemini 每周","remainingPct":50,"resetAtMs":50000}
        ]}
      ]
    }
    """#
    let decoder = JSONDecoder()
    let card = try decoder.decode(CodexBarCardSnapshot.self, from: Data(json.utf8))
    var config = try decoder.decode(MenuBarCustomConfig.self, from: Data(#"{"popoverSections":{"showMiniChart":false}}"#.utf8))
    #expect(config.popoverSections.showAntigravityClaudeGPTQuota)
    config.popoverSections.showAntigravityClaudeGPTQuota = false
    let saved = try decoder.decode(MenuBarCustomConfig.self, from: JSONEncoder().encode(config)).popoverSections
    #expect(!saved.showAntigravityClaudeGPTQuota)
    #expect(!saved.showMiniChart)
    let visible = saved.menuBarCard(card, for: "antigravity")
    #expect(visible.quotaWindows?.map(\.id) == ["ag-gemini-5h"])
    #expect(visible.quotaHint == nil)
    let accounts = visible.antigravityQuotaAccounts
    #expect(accounts.map { $0.quotaWindows?.map(\.id) ?? [] } == [["ag-gemini"], ["ag-gemini-weekly"]])
    #expect(accounts.last?.quotaWindows?.first?.resetAtMs == 50000)
    #expect(accounts.last?.quotaHint == nil)
    #expect(saved.menuBarCard(card, for: "claude").quotaWindows == card.quotaWindows)
    #expect(card.accounts?.last?.quotaWindows?.count == 2)
    config.popoverSections.showAntigravityClaudeGPTQuota = true
    #expect(config.popoverSections.menuBarCard(card, for: "antigravity").accounts == card.accounts)
  }

  @Test("Only a single shared model moves to the menu heading")
  func sharedGroup() throws {
    func account(_ groups: [String], hint: String? = nil) throws -> ProviderAccountSnapshot {
      let windows = groups.enumerated().map { index, group in
        ["id": String(index), "title": group, "group": group, "remainingPct": 50, "windowKind": "weekly"] as [String: Any]
      }
      var row: [String: Any] = ["id": "test", "quotaWindows": windows]
      row["quotaHint"] = hint
      return try JSONDecoder().decode(ProviderAccountSnapshot.self, from: JSONSerialization.data(withJSONObject: row))
    }
    let first = try account(["Gemini", "Gemini"])
    let second = try account(["Gemini"])
    let mixed = try account(["Gemini", "Claude / GPT"])
    let pending = try account(["Gemini"], hint: "Claude / GPT 会话待刷新")
    let waiting = try account(["Gemini"], hint: "Gemini 会话待刷新")
    #expect(waiting.missingSessionGroup == "Gemini")
    #expect(pending.missingSessionGroup == nil)
    #expect(ProviderAccountSnapshot.sharedQuotaGroup(in: [first, waiting]) == "Gemini")
    #expect(ProviderAccountSnapshot.sharedQuotaGroup(in: [first, second]) == "Gemini")
    #expect(ProviderAccountSnapshot.sharedQuotaGroup(in: [first, mixed]) == nil)
    #expect(ProviderAccountSnapshot.sharedQuotaGroup(in: [first, pending]) == nil)
  }

  @Test("A refreshed account changes even when its identity and active status stay the same")
  func refreshedAccount() throws {
    func snapshot(_ fetched: Int, _ reset: Int) throws -> ProviderAccountSnapshot {
      let json = #"{"id":"work","fetchedAtMs":\#(fetched),"quotaWindows":[{"id":"ag-gemini-5h","title":"Gemini","remainingPct":75,"resetAtMs":\#(reset)}]}"#
      return try JSONDecoder().decode(ProviderAccountSnapshot.self, from: Data(json.utf8))
    }
    let initial = try snapshot(1000, 8000)
    let newReading = try snapshot(2000, 8000)
    let newReset = try snapshot(1000, 9000)
    #expect(initial != newReading)
    #expect(initial != newReset)
  }

  @Test("Reset times stay with their account, model family and period")
  func accountResets() throws {
    let data = Data(#"""
    [
      {"id":"work","accountEmail":"a@example.org","label":"工作","stale":true,"quotaWindows":[
        {"id":"ag-gemini-weekly","group":"Gemini","windowKind":"weekly","title":"Gemini 每周","remainingPct":70,"resetAtMs":30000},
        {"id":"ag-claude-gpt-5h","group":"Claude / GPT","windowKind":"5h","title":"Claude / GPT 会话","remainingPct":35,"resetAtMs":40000},
        {"id":"ag-gemini-5h","group":"Gemini","windowKind":"5h","title":"Gemini 会话","remainingPct":0,"resetAtMs":10000}
      ]},
      {"id":"personal","accountEmail":"alex@example.org","quotaWindows":[
        {"id":"ag-gemini-5h","group":"Gemini","windowKind":"5h","title":"Gemini 会话","remainingPct":55,"resetAtMs":20000},
        {"id":"ag-gemini-weekly","group":"Gemini","windowKind":"weekly","title":"Gemini 每周","remainingPct":100}
      ]}
    ]
    """#.utf8)
    let accounts = try JSONDecoder().decode([ProviderAccountSnapshot].self, from: data)
    let now = Date(timeIntervalSince1970: 10)
    let work = try #require(accounts[0].quotaWindows)
    let personal = try #require(accounts[1].quotaWindows)
    #expect(work.map { $0.displayTitle(privacy: false) } == ["Gemini · 每周", "Claude / GPT · 5 小时", "Gemini · 5 小时"])
    #expect(work[0].resetAtMs == 30000)
    #expect(work[1].resetAtMs == 40000)
    #expect(!work[2].isCurrent(at: now))
    #expect(work[2].resetLabels(at: now).time == "新周期未同步")
    #expect(personal[0].resetAtMs == 20000)
    #expect(personal[1].remainingPct == 100)
    #expect(personal[1].resetLabels(at: now).time == "未提供重置时间")
    #expect(accounts[0].quotaAccountTitle(index: 0, privacy: false) == "工作")
    #expect(accounts[1].quotaAccountTitle(index: 1, privacy: false) == "alex@example.org")
    #expect(accounts[0].quotaAccountTitle(index: 0, privacy: true) == "账号 1")
    #expect(accounts[1].quotaAccountTitle(index: 1, privacy: true) == "账号 2")
  }
}

@Suite("Quota presentation")
struct QuotaPresentationTests {
  @Test("Menu pairs matching periods without crossing a model or provider boundary")
  func pairedPeriods() {
    func window(_ id: String, _ group: String, _ kind: String) -> CardQuotaWindow {
      CardQuotaWindow(id: id, title: group, remainingPct: 89.8, group: group, windowKind: kind)
    }
    let session = window("session", "Gemini", "5h")
    let week = window("week", "Gemini", "weekly")
    let other = window("other", "Claude / GPT", "weekly")
    let rows = MenuQuotaLine.rows(for: [session, week, other])
    #expect(rows.map(\.id) == ["session", "other"])
    #expect(rows.first?.second == week)
    #expect(rows.last?.second == nil)
    #expect(MenuQuotaLine.rows(for: [session, other]).count == 2)
    #expect(MenuQuotaLine.rows(for: [window("overview-codex", "Gemini", "daily"), week]).count == 2)
    #expect(MenuQuotaLine.rows(for: []).isEmpty)
  }

  @Test("Monthly minimum has a visible qualifier, preserves currency privacy, and never invents a zero")
  func monthlyMinimum() {
    func month(_ cost: Double?, _ missing: Int) -> CardWindowMetrics {
      CardWindowMetrics(costUsd: cost, totalTokens: 50, turnCount: 5, unpricedTurnCount: missing)
    }
    let partial = month(18.25, 3)
    #expect(partial.menuCost(symbol: "$", privacy: false) == "≥$18.25")
    #expect(partial.partialCostExplanation?.contains("3 轮") == true)
    #expect(partial.menuCost(symbol: "¥", privacy: true) == "¥••")
    #expect(month(nil, 5).menuCost(symbol: "$", privacy: false) == "--")
    #expect(month(18.25, 0).menuCost(symbol: "$", privacy: false) == "$18.25")
    #expect(month(18.25, 0).partialCostExplanation == nil)
  }

  @Test("Menu overview navigation resolves exact keys and numbered accounts")
  func overviewTargets() {
    let keys = ["codex", "antigravity", "ext:ai", "ext:ai-team"]
    func target(_ id: String) -> String? {
      CardQuotaWindow(id: id, title: "title", remainingPct: 10).overviewProvider(in: keys)
    }
    #expect(target("overview-ext:ai-team") == "ext:ai-team")
    #expect(target("overview-antigravity-1") == "antigravity")
    #expect(target("overview-codex-acc-2") == "codex")
    #expect(target("overview-ext:ai-other") == nil)
    #expect(target("codex") == nil)
  }

  @Test("Secondary quotas follow the primary display mode and expire independently")
  func overview() throws {
    let data = Data(#"""
      {"id":"overview-codex","title":"Codex 会话","sourceWindowKind":"5h","remainingPct":65,
       "subtitle":"每周 100%","secondaryQuotas":[
         {"title":"每周","remainingPct":99.8,"resetAtMs":5000},
         {"title":"每月","remainingPct":75}
       ]}
      """#.utf8)
    let window = try JSONDecoder().decode(CardQuotaWindow.self, from: data)
    let now = Date(timeIntervalSince1970: 2)
    #expect(window.displayTitle(privacy: false) == "Codex · 5 小时")
    #expect(window.displaySubtitle(mode: .remaining, at: now) == "每周 剩余 99.8% · 每月 剩余 75%")
    #expect(window.displaySubtitle(mode: .used, at: now) == "每周 已用 0.2% · 每月 已用 25%")
    #expect(window.displaySubtitle(mode: .used, at: now.addingTimeInterval(3)) == "每周 未同步 · 每月 已用 25%")
  }

  @Test("All providers use a local deadline and a live countdown with a safe text fallback")
  func quotaLabels() {
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 11))!
    let reset = now.addingTimeInterval(5400)
    let session = CardQuotaWindow(id: "codex-session", title: "会话", remainingPct: 99.5,
                                  resetText: "过期的相对时间", group: "Codex", windowKind: "5h",
                                  resetAtMs: reset.timeIntervalSince1970 * 1000)
    #expect(session.displayTitle(privacy: false) == "Codex · 5 小时")
    #expect(session.resetLabels(at: now).time == "今天 12:30 重置")
    #expect(session.resetLabels(at: now).countdown == "1 小时 30 分钟后")
    #expect(session.resetLabels(at: reset.addingTimeInterval(-30)).countdown == "1 分钟后")
    #expect(session.resetLabels(at: reset).countdown == nil)
    #expect(MeterFormat.pct(session.remainingPct) == "99.5%")
    let daily = CardQuotaWindow(id: "devin-daily", title: "Devin 每日", remainingPct: 100,
                                group: "Devin", windowKind: "daily",
                                resetAtMs: now.addingTimeInterval(86400).timeIntervalSince1970 * 1000)
    #expect(daily.displayTitle(privacy: false) == "Devin · 每日")
    #expect(daily.resetLabels(at: now).time == "12-24 11:00 重置")
    #expect(daily.resetLabels(at: now).countdown == "1 天后")
    let plugin = CardQuotaWindow(id: "ext:test", title: "本月额度", remainingPct: 0, resetText: "月初重置")
    #expect(plugin.displayTitle(privacy: false) == "本月额度")
    #expect(plugin.resetLabels(at: now).time == "月初重置")
    #expect(plugin.resetLabels(at: now).countdown == nil)
    let privateWindow = CardQuotaWindow(id: "overview-antigravity-1", title: "Antigravity (work)", remainingPct: 50)
    #expect(privateWindow.displayTitle(privacy: true) == "Antigravity · 账号 2")
  }
}
