import Foundation

extension CardWindowMetrics {
  public var partialCostExplanation: String? {
    guard let count = unpricedTurnCount, count > 0 else { return nil }
    let reason = "本月有 \(count) 轮缺少部分或全部模型单价。"
    return reason + (costUsd == nil ? "暂时无法估算费用。" : "金额仅包含能计价的部分，实际估算可能更高。")
  }

  public func menuCost(symbol: String, privacy: Bool) -> String {
    let amount = MeterFormat.money(costUsd, symbol: symbol)
    if privacy { return PrivacyRedactor.redactCost(amount, enabled: true) }
    return partialCostExplanation != nil && costUsd?.isFinite == true ? "≥" + amount : amount
  }
}

/// Pair adjacent periods for the same model. Overview rows and unrelated limits stay full-width.
public struct MenuQuotaLine: Identifiable {
  public var id: String { first.id }
  public let first: CardQuotaWindow
  public let second: CardQuotaWindow?

  public static func rows(for windows: [CardQuotaWindow]) -> [Self] {
    var remaining = windows[...]
    var rows: [Self] = []
    while let first = remaining.popFirst() {
      let pair: Bool
      if let next = remaining.first, let group = first.group, !group.isEmpty,
         !first.id.hasPrefix("overview-"), !next.id.hasPrefix("overview-"), group == next.group,
         let a = first.windowKind, let b = next.windowKind {
        pair = ["5h", "daily"].contains(a) && ["weekly", "monthly"].contains(b)
      } else {
        pair = false
      }
      rows.append(Self(first: first, second: pair ? remaining.popFirst() : nil))
    }
    return rows
  }
}

extension ProviderAccountSnapshot {
  // The daemon omits an expired session but retains its weekly sibling.
  public var missingSessionGroup: String? {
    guard let week = quotaWindows?.first, week.windowKind == "weekly",
          let group = week.group, !group.isEmpty,
          MeterFormat.pendingQuotaTitle(quotaHint) == group + " · 5 小时" else { return nil }
    return group
  }

  /// A shared heading is safe only when every visible quota has the same model group.
  public static func sharedQuotaGroup(in accounts: [Self]) -> String? {
    guard let group = accounts.first?.quotaWindows?.first?.group, !group.isEmpty,
          !group.contains("@"), accounts.allSatisfy({ account in
            guard let windows = account.quotaWindows, !windows.isEmpty,
                  MeterFormat.pendingQuotaTitle(account.quotaHint) == nil || account.missingSessionGroup == group
            else { return false }
            return windows.allSatisfy { $0.group == group }
          }) else { return nil }
    return group
  }

  public func quotaAccountTitle(index: Int, privacy: Bool) -> String {
    if privacy { return "账号 \(index + 1)" }
    if let label, !label.isEmpty { return label }
    return accountEmail ?? "账号 \(index + 1)"
  }
}

extension CodexBarCardSnapshot {
  /// Translate the daemon's legacy hint at the presentation boundary.
  public var displayQuotaHint: String? {
    guard let title = MeterFormat.pendingQuotaTitle(quotaHint) else { return quotaHint }
    return title + " · 新周期未同步"
  }

  /// Keep the detailed single-account view when a live session is the only account.
  public var antigravityQuotaAccounts: [ProviderAccountSnapshot] {
    let named = (accounts ?? []).filter { $0.accountEmail?.isEmpty == false }
    return named.count > 1 || named.first?.stale == true ? named : []
  }
}

extension CardQuotaWindow {
  /// A provider key can itself contain hyphens. Only strip known account suffixes.
  public func overviewProvider(in providers: [String]) -> String? {
    guard id.hasPrefix("overview-") else { return nil }
    let key = String(id.dropFirst("overview-".count))
    if providers.contains(key) { return key }
    return providers.first { provider in
      let prefix = provider == "antigravity" ? "antigravity-" : "\(provider)-acc-"
      return key.hasPrefix(prefix) && Int(key.dropFirst(prefix.count)) != nil
    }
  }

  public func displayTitle(privacy: Bool) -> String {
    let period: String?
    switch windowKind ?? sourceWindowKind {
    case "5h": period = "5 小时"
    case "daily": period = "每日"
    case "weekly": period = "每周"
    case "monthly": period = "每月"
    default: period = nil
    }
    let name = PrivacyRedactor.quotaTitle(title, id: id, enabled: privacy)
    if let period {
      if let group, !group.isEmpty {
        return PrivacyRedactor.quotaTitle("\(group) · \(period)", id: id, enabled: privacy)
      }
      if sourceWindowKind != nil {
        return "\(id == "overview-codex" ? "Codex" : name) · \(period)"
      }
    }
    return name
  }

  public func displaySubtitle(mode: QuotaDisplayMode, at now: Date) -> String? {
    guard let secondaryQuotas, !secondaryQuotas.isEmpty else { return subtitle }
    return secondaryQuotas.map { $0.label(mode: mode, at: now) }.joined(separator: " · ")
  }

  /// Recompute from the deadline so a cached reading never freezes the countdown.
  public func resetLabels(at now: Date, includeVerb: Bool = true) -> (time: String, countdown: String?) {
    guard let end = resetAtMs, end.isFinite, end > 0 else {
      let fallback = resetText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return (fallback.isEmpty ? "未提供重置时间" : fallback, nil)
    }
    let seconds = end / 1000 - now.timeIntervalSince1970
    guard seconds > 0 else { return ("新周期未同步", nil) }
    let date = MeterFormat.timeText(end, relativeTo: now, includeToday: true) + (includeVerb ? " 重置" : "")
    guard let minutes = Int(exactly: ceil(seconds / 60)) else { return (date, nil) }
    let remaining: String
    if minutes >= 1440 {
      let hours = minutes / 60 % 24
      remaining = "\(minutes / 1440) 天" + (hours > 0 ? " \(hours) 小时" : "")
    } else if minutes >= 60 {
      let rest = minutes % 60
      remaining = "\(minutes / 60) 小时" + (rest > 0 ? " \(rest) 分钟" : "")
    } else {
      remaining = "\(minutes) 分钟"
    }
    return (date, "\(remaining)后")
  }
}

extension CardQuotaWindow.SecondaryQuota {
  public func condition(at now: Date, config: QuotaAlertConfig) -> QuotaCondition {
    if let resetAtMs, resetAtMs <= now.timeIntervalSince1970 * 1000 { return .pending }
    return QuotaCondition.level(remaining: remainingPct, config: config)
  }

  public func label(mode: QuotaDisplayMode, at now: Date) -> String {
    let state = condition(at: now, config: .defaultConfig)
    if state == .pending || state == .exhausted { return "\(title) \(state.title)" }
    return "\(title) \(mode.verbLabel) \(MeterFormat.pct(mode.displayPct(fromRemaining: remainingPct)))"
  }
}

extension MeterFormat {
  public static func pendingQuotaTitle(_ hint: String?) -> String? {
    guard let hint, hint.hasSuffix("待刷新") else { return nil }
    let title = String(hint.dropLast("待刷新".count))
    if title.hasSuffix(" 会话") { return String(title.dropLast(" 会话".count)) + " · 5 小时" }
    return title
  }

  public static func compactCountdown(until endMs: Double, now: Date, chinese: Bool = false) -> String? {
    let seconds = endMs / 1000 - now.timeIntervalSince1970
    guard seconds > 0, let minutes = Int(exactly: ceil(seconds / 60)) else { return nil }
    let day = chinese ? "天" : "d"
    let hour = chinese ? "小时" : "h"
    let minute = chinese ? "分" : "m"
    if minutes >= 1440 {
      let hours = minutes / 60 % 24
      return "\(minutes / 1440)\(day)" + (hours == 0 ? "" : "\(hours)\(hour)")
    }
    if minutes >= 60 {
      let rest = minutes % 60
      return "\(minutes / 60)\(hour)" + (rest == 0 ? "" : "\(rest)\(minute)")
    }
    return "\(minutes)" + (chinese ? "分钟" : "m")
  }
}
