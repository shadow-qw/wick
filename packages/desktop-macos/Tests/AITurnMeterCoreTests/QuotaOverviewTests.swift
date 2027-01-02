import Foundation
import Testing
@testable import AITurnMeterCore

@Suite("Quota comparison")
struct QuotaOverviewTests {
  private let now = Date(timeIntervalSince1970: 10)

  private func card(_ fields: String) throws -> CodexBarCardSnapshot {
    let json = """
      {
        \(fields),
        "today":{"totalTokens":0,"totalInputTokens":0,"outputTokens":0,"turnCount":0,"callCount":0},
        "currentWindow":{"totalTokens":0,"turnCount":0},
        "days30":{"totalTokens":0,"turnCount":0},
        "daily30":[],"recentWindows":[]
      }
      """
    return try JSONDecoder().decode(CodexBarCardSnapshot.self, from: Data(json.utf8))
  }

  @Test("A stored client plan does not become live when its file is reread")
  func storedClientPlan() throws {
    let plan = try card(#"""
      "quotaWindows":[
        {"id":"devin-daily","title":"每日","remainingPct":98,"resetAtMs":25000,"clientCache":true},
        {"id":"devin-weekly","title":"每周","remainingPct":1,"resetAtMs":30000,"clientCache":true}
      ]
      """#)
    #expect(plan.livePrimary(at: now) == nil)
    let windows = try #require(plan.quotaWindows)
    #expect(windows[0].condition(at: now, config: .defaultConfig) == .cached)
    #expect(windows[0].condition(at: now.addingTimeInterval(15), config: .defaultConfig) == .pending)
    #expect(windows[1].condition(at: now, config: .defaultConfig) == .cached)
  }

  @Test("Comparisons keep each account and respect visibility without duplicating the primary or historic accounts")
  func accounts() throws {
    let ag = try card(#"""
      "accountEmail":"WORK@example.org",
      "quotaWindows":[{"id":"ag-gemini-5h","title":"Gemini","remainingPct":66,"resetAtMs":80000}],
      "accounts":[
        {"id":"work","accountEmail":"work@example.org","quotaWindows":[
          {"id":"ag-gemini-5h","title":"Gemini","remainingPct":66,"resetAtMs":80000}
        ]},
        {"id":"personal","source":"manager","accountEmail":"personal@example.org","stale":true,
         "quotaHint":"Gemini 会话待刷新","fetchedAtMs":5000,"quotaWindows":[
          {"id":"ag-gemini-weekly","title":"Gemini 每周","remainingPct":1,"resetAtMs":20000},
          {"id":"ag-claude-gpt-5h","title":"Claude / GPT","remainingPct":0}
        ]},
        {"id":"old","source":"cache","stale":true,"quotaWindows":[{"id":"old","title":"旧额度","remainingPct":0}]}
      ]
      """#)
    let overview = QuotaOverview(cards: ["antigravity": ag, "all": ag, "disabled": ag],
      providers: ["all", "antigravity"], sections: .init(showAntigravityClaudeGPTQuota: false),
      config: .defaultConfig, now: now)
    let rows = overview.entries
    #expect(rows.map(\.condition) == [.normal, .pending, .cached])
    #expect(rows.map { $0.account?.id } == ["work", "personal", "personal"])
    #expect(rows[1].title(privacy: false) == "Gemini · 5 小时")
    #expect(rows[1].title(privacy: true) == "账号额度")
    #expect(rows[2].fetchedAtMs == 5000)
    #expect(!rows.contains { $0.condition.needsAttention })
    #expect(overview.sorted(by: .remaining).first?.account?.id == "work")
    #expect(overview.sorted(by: .reset).first?.account?.id == "personal")
    #expect(Set(rows.map(\.id)).count == 3)
  }

  @Test("The lowest secondary allowance is visible and expired, missing and equal deadlines sort predictably")
  func ordering() throws {
    let a = try card(#"""
      "quotaWindows":[
        {"id":"main","title":"主额度","remainingPct":99.5,"resetAtMs":30000},
        {"id":"other","title":"其他模型","remainingPct":0,"resetAtMs":30000},
        {"id":"old","title":"过期","remainingPct":0,"resetAtMs":10000}
      ]
      """#)
    let b = try card(#"""
      "quotaWindows":[
        {"id":"custom","title":"插件","remainingPct":8},
        {"id":"month","title":"每月","remainingPct":32,"resetAtMs":20000}
      ]
      """#)
    let overview = QuotaOverview(cards: ["cursor": a, "ext:x": b], providers: ["cursor", "ext:x"],
                                 sections: .init(), config: .defaultConfig, now: now)
    #expect(overview.entries.map(\.condition) == [.normal, .exhausted, .pending, .low, .normal])
    #expect(overview.sorted(by: .remaining).compactMap { $0.window?.id } == ["other", "custom", "month", "main", "old"])
    #expect(overview.sorted(by: .reset).compactMap { $0.window?.id } == ["month", "main", "other", "old", "custom"])
    let cached = QuotaOverview(cards: ["cursor": a], providers: ["cursor"], sections: .init(),
                               config: .defaultConfig, now: now, cached: true)
    #expect(cached.entries.map(\.condition) == [.cached, .cached, .pending])
  }

  @Test("The same alert thresholds, pace requirements and expiry guard apply to every display mode")
  func thresholds() {
    var config = QuotaAlertConfig(quotaWarningPct: 35, quotaCriticalPct: 10, paceAlertEnabled: true)
    #expect(QuotaCondition.level(remaining: 35, config: config) == .low)
    #expect(QuotaCondition.level(remaining: 10, config: config) == .critical)
    #expect(QuotaCondition.level(remaining: 0, config: config) == .exhausted)
    let win = CardQuotaWindow(id: "5h", title: "5 小时", remainingPct: 42, pacePct: 70,
                              resetAtMs: 100000, fetchedAtMs: 5000, runoutSec: 40)
    #expect(win.projectedRunout(at: now) == 45000)
    #expect(win.projectedRunout(at: now.addingTimeInterval(20)) == 45000)
    #expect(win.projectedRunout(at: now.addingTimeInterval(36)) == nil)
    let ample = CardQuotaWindow(id: "weekly", title: "每周", remainingPct: 99,
                                 resetAtMs: 100000, fetchedAtMs: 5000, runoutSec: 120)
    #expect(ample.projectedRunout(at: now) == nil)
    #expect(win.condition(at: now, config: config) == .fast)
    #expect(win.condition(at: now, config: config, cached: true) == .cached)
    #expect(win.condition(at: Date(timeIntervalSince1970: 100), config: config) == .pending)
    config.paceAlertEnabled = false
    #expect(win.condition(at: now, config: config) == .normal)
  }

  @Test("Countdown follows selected providers, skips cached and expired values, and never substitutes a secondary window")
  func countdown() throws {
    #expect(MeterFormat.compactCountdown(until: 10000, now: now) == nil)
    #expect(MeterFormat.compactCountdown(until: 11000, now: now) == "1m")
    #expect(MeterFormat.compactCountdown(until: 5410000, now: now) == "1h30m")
    #expect(MeterFormat.compactCountdown(until: 93610000, now: now) == "1d2h")
    #expect(MeterFormat.compactCountdown(until: 3610000, now: now, chinese: true) == "1小时")
    #expect(MeterFormat.compactCountdown(until: 850000, now: now, chinese: true) == "14分钟")
    func primary(_ minutes: Double, _ flag: String) throws -> CodexBarCardSnapshot {
      let end = Date().addingTimeInterval(minutes * 60 - 20).timeIntervalSince1970 * 1000
      return try card("""
        \(flag)"quotaWindows":[
          {"id":"session","title":"主额度","remainingPct":50,"resetAtMs":\(end)},
          {"id":"weekly","title":"周额度","remainingPct":70,"resetAtMs":\(end + 1000000)}
        ]
        """)
    }
    let snapshot = MenuBarRenderSnapshot(isActiveOverall: true, orderedProviderKeys: ["a","b","c","d"], cards: [
      "a": try primary(5, #""stale":true,"#),
      "b": try primary(6, #""primaryExpired":true,"#),
      "c": try primary(90, ""),
      "d": try primary(30, ""),
    ])
    func title(_ keys: [String]) -> String {
      MenuBarFormatter.format(config: .init(items: [.quotaReset], selectedProviders: keys), usageScope: .all,
                              quotaDisplayMode: .remaining, snapshot: snapshot)
    }
    #expect(title([]) == "d ↻30m")
    #expect(title(["a", "b"]) == "—")
    #expect(title(["c"]) == "c ↻1h30m")
  }
}
