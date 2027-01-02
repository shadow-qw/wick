import Foundation
import Testing
@testable import AITurnMeterCore

@Test("Billing events do not inflate the menu bar conversation or model call counts")
func billingCounts() throws {
  func today(_ additions: String) throws -> CardTodayMetrics {
    let raw = """
    {"turnCount":5,"callCount":9,"totalInputTokens":100,"outputTokens":20,"totalTokens":120\(additions)}
    """
    return try JSONDecoder().decode(CardTodayMetrics.self, from: Data(raw.utf8))
  }
  let mixed = try today(#","cloudTurnCount":3,"confirmedCallCount":6"#)
  #expect(mixed.conversationTurnCount == 2)
  #expect(mixed.modelCalls == 6)
  #expect(mixed.countLabel == "2 轮 · 3 条账单")
  #expect(try today(#","cloudTurnCount":5"#).countLabel == "5 条账单")
  let legacy = try today("")
  #expect(legacy.countLabel == "5 轮")
  #expect(legacy.modelCalls == 9)
}
