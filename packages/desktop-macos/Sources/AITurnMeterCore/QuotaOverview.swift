import Foundation

public enum QuotaCondition: Equatable {
  case normal, fast, low, critical, exhausted, cached, pending

  public var needsAttention: Bool {
    switch self {
    case .fast, .low, .critical, .exhausted: return true
    default: return false
    }
  }

  public var title: String {
    switch self {
    case .normal: return "余量正常"
    case .fast: return "消耗过快"
    case .low: return "余量偏低"
    case .critical: return "即将用尽"
    case .exhausted: return "已用尽"
    case .cached: return "上次查询"
    case .pending: return "未同步"
    }
  }

  public static func level(remaining: Double, config: QuotaAlertConfig) -> Self {
    if remaining <= 0 { return .exhausted }
    switch QuotaHealthLevel.quotaHealth(remainingPct: remaining, warningPct: config.quotaWarningPct,
                                        criticalPct: config.quotaCriticalPct) {
    case .normal: return .normal
    case .warning: return .low
    case .critical: return .critical
    }
  }
}

extension CardQuotaWindow {
  /// The projected duration is relative to the sample, not the time the view is drawn.
  public func projectedRunout(at now: Date) -> Double? {
    guard let fetchedAtMs, let runoutSec, let resetAtMs, runoutSec > 0, remainingPct > 0 else { return nil }
    let estimate = fetchedAtMs + runoutSec * 1000
    guard estimate > now.timeIntervalSince1970 * 1000, estimate < resetAtMs else { return nil }
    return estimate
  }

  public func condition(at now: Date, config: QuotaAlertConfig, cached: Bool = false) -> QuotaCondition {
    guard isCurrent(at: now), remainingPct.isFinite else { return .pending }
    guard !cached, clientCache != true else { return .cached }
    let level = QuotaCondition.level(remaining: remainingPct, config: config)
    guard level == .normal, config.paceAlertEnabled, let pacePct, let runoutSec,
          runoutSec > 0, let resetAtMs, (fetchedAtMs ?? now.timeIntervalSince1970 * 1000) + runoutSec * 1000 < resetAtMs,
          (100 - pacePct) / 100 >= config.paceMinElapsedRatio,
          pacePct - remainingPct >= config.paceMinDeficitPct else { return level }
    return .fast
  }
}

public struct QuotaOverview {
  public enum Order: String, CaseIterable {
    case provider = "按软件"
    case remaining = "余量最少"
    case reset = "最早重置"
  }

  public struct Entry: Identifiable {
    public struct ID: Hashable {
      let provider: String
      let account: String?
      let window: String?
    }
    public var id: ID { ID(provider: provider, account: account?.id, window: window?.id) }
    public let provider: String
    public let account: ProviderAccountSnapshot?
    public let accountIndex: Int
    public let window: CardQuotaWindow?
    public let condition: QuotaCondition
    public let fetchedAtMs: Double?
    public let pendingTitle: String?

    public func title(privacy: Bool) -> String {
      if let window { return window.displayTitle(privacy: privacy) }
      guard !privacy, let pendingTitle, !pendingTitle.isEmpty else { return "账号额度" }
      return pendingTitle
    }
  }

  public let entries: [Entry]

  /// Use individual cards. The combined "all" card has only a summary of each provider.
  public init(cards: [String: CodexBarCardSnapshot], providers: [String],
              sections: PopoverSectionsConfig, config: QuotaAlertConfig, now: Date, cached: Bool = false) {
    var result: [Entry] = []
    for key in providers where key != "all" {
      guard let raw = cards[key] else { continue }
      let card = sections.menuBarCard(raw, for: key)
      let accounts = (card.accounts ?? []).filter { $0.stale != true || $0.source == "manager" }
      let primary = accounts.first { account in
        if let email = card.accountEmail { return account.accountEmail?.lowercased() == email.lowercased() }
        return account.isActive == true && account.accountEmail == nil
      }

      func add(_ windows: [CardQuotaWindow]?, account: ProviderAccountSnapshot?, index: Int,
               stale: Bool, hint: String?, pending: Bool = false) {
        let fetched = account?.fetchedAtMs ?? card.quotaFetchedAtMs
        let title = MeterFormat.pendingQuotaTitle(hint)
        if pending || title != nil || (account != nil && windows?.isEmpty != false) {
          result.append(Entry(provider: key, account: account, accountIndex: index, window: nil,
                              condition: .pending, fetchedAtMs: fetched, pendingTitle: title))
        }
        for window in windows ?? [] {
          result.append(Entry(provider: key, account: account, accountIndex: index, window: window,
                              condition: window.condition(at: now, config: config, cached: stale || cached),
                              fetchedAtMs: fetched, pendingTitle: nil))
        }
      }

      let hasPrimary = card.quotaWindows?.isEmpty == false || card.primaryExpired == true
      if hasPrimary || accounts.isEmpty {
        add(card.quotaWindows, account: accounts.count > 1 ? primary : nil,
            index: accounts.firstIndex(where: { $0.id == primary?.id }) ?? 0,
            stale: card.stale == true, hint: card.quotaHint,
            pending: card.primaryExpired == true || card.needsAuth == true)
      }
      for (index, account) in accounts.enumerated() {
        if hasPrimary && account.id == primary?.id { continue }
        add(account.quotaWindows, account: account, index: index,
            stale: account.stale == true, hint: account.quotaHint)
      }
    }
    entries = result
  }

  public func sorted(by order: Order) -> [Entry] {
    switch order {
    case .provider: return entries
    case .remaining:
      func remaining(_ entry: Entry) -> Double {
        guard entry.condition != .cached, entry.condition != .pending else { return .infinity }
        return entry.window?.remainingPct ?? .infinity
      }
      return entries.sorted { remaining($0) < remaining($1) }
    case .reset:
      func reset(_ entry: Entry) -> Double {
        guard entry.condition != .pending else { return .infinity }
        return entry.window?.resetAtMs ?? .infinity
      }
      return entries.sorted { reset($0) < reset($1) }
    }
  }
}
