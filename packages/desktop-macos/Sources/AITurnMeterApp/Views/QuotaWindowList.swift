import AITurnMeterCore
import SwiftUI

private extension CardQuotaWindow {
  func rowTitle(privacy: Bool, providerTitle: String?) -> String {
    let label = displayTitle(privacy: privacy)
    guard let providerTitle else { return label }
    let prefix = providerTitle + " · "
    return label.hasPrefix(prefix) ? String(label.dropFirst(prefix.count)) : label
  }
}

/// The menu and settings share the same ordering, scale and time labels.
struct QuotaWindowList: View {
  @ObservedObject var vm: MeterViewModel
  let windows: [CardQuotaWindow]
  var settings = false
  var billingCard: CodexBarCardSnapshot? = nil
  var cached = false
  var openProvider: ((String) -> Void)? = nil
  var providerTitle: String? = nil
  @State private var hoveredID: String?

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      VStack(alignment: .leading, spacing: settings ? 14 : 10) {
        if settings {
          ForEach(windows) { window in
            row(window, at: context.date, heading: providerTitle)
          }
        } else {
          ForEach(MenuQuotaLine.rows(for: windows)) { line in
            if let second = line.second {
              let group = line.first.group
              VStack(alignment: .leading, spacing: 5) {
                if let group, group != providerTitle {
                  Text(PrivacyRedactor.quotaTitle(group, id: line.first.id, enabled: vm.privacyMode))
                    .font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
                }
                HStack(alignment: .top, spacing: 18) {
                  row(line.first, at: context.date, heading: group)
                  row(second, at: context.date, heading: group)
                }
              }
            } else {
              row(line.first, at: context.date, heading: providerTitle)
            }
          }
        }
      }
    }
  }

  @ViewBuilder
  private func row(_ window: CardQuotaWindow, at now: Date, heading: String?) -> some View {
    let condition = window.condition(at: now, config: vm.alertConfig,
                                     cached: cached || vm.usageRefreshFailed || !vm.isActiveOverall)
    let provider = openProvider == nil ? nil : window.overviewProvider(in: vm.orderedAllProviderKeys)
    let detail = condition == .cached && window.clientCache != true ? nil : subtitle(for: window, at: now)
    let showDetail = settings || billingCard != nil || window.id.hasPrefix("overview-")
    let explanation = window.clientCache == true ? "来自客户端缓存，打开客户端并登录后可同步最新额度。"
      : (condition == .pending ? "上个周期已结束，尚未获取新额度。请刷新后再查看。" : nil)
    let reset = window.resetLabels(at: now)
    let timing = condition == .pending ? nil : [reset.time, reset.countdown].compactMap { $0 }.joined(separator: " · ")
    let status = condition.needsAttention ? condition.title : nil
    let title = window.displayTitle(privacy: vm.privacyMode)
    let help = [title, status, timing, explanation, detail].compactMap { $0 }.joined(separator: "\n")
    let content = QuotaWindowRow(window: window, mode: vm.quotaDisplayMode, privacy: vm.privacyMode,
                                 now: now, condition: condition, config: vm.alertConfig, settings: settings,
                                 detail: showDetail ? detail : nil, navigates: provider != nil,
                                 refreshing: vm.usageLoading, providerTitle: heading)
      .contentShape(Rectangle())
    if let provider, let openProvider {
      Button { openProvider(provider) } label: {
        content.background(RoundedRectangle(cornerRadius: 6)
          .fill(hoveredID == window.id ? WickPalette.cardHoverFill : .clear)
          .padding(.horizontal, -6).padding(.vertical, -3))
      }
      .buttonStyle(.plain)
      .onHover { inside in
        if inside { hoveredID = window.id }
        else if hoveredID == window.id { hoveredID = nil }
      }
      .help(help + "\n查看" + vm.toolShortTitle(for: provider) + "详情")
    } else {
      content.help(help)
    }
  }

  private func subtitle(for window: CardQuotaWindow, at now: Date) -> String? {
    guard !vm.privacyMode else { return nil }
    if !window.isCurrent(at: now) && window.secondaryQuotas?.isEmpty != false { return nil }
    let billing: CodexBarCardSnapshot?
    if window.id.hasPrefix("overview-ext:") {
      billing = vm.usageData?.cards?[String(window.id.dropFirst("overview-".count))]
    } else {
      billing = window.id == windows.first?.id ? billingCard : nil
    }
    if vm.quotaDisplayMode == .used, let billing, let summary = billing.billingSummary,
       let limit = summary.periodLimit, limit > 0,
       let used = summary.periodCost ?? summary.periodRemaining.map({ max(0, limit - $0) }) {
      let symbol = billing.resolvedCurrencySymbol
      return "已用 \(MeterFormat.money(used, symbol: symbol)) / 限额 \(MeterFormat.money(limit, symbol: symbol))"
    }
    return window.displaySubtitle(mode: vm.quotaDisplayMode, at: now)
  }
}

struct QuotaWindowRow: View {
  let window: CardQuotaWindow
  let mode: QuotaDisplayMode
  let privacy: Bool
  let now: Date
  let condition: QuotaCondition
  let config: QuotaAlertConfig
  var settings = false
  var detail: String? = nil
  var navigates = false
  var refreshing = false
  var providerTitle: String? = nil

  private var color: Color { condition.tint }

  // Keep the model name next to its own status, even if the main quota is healthy.
  private func secondaryDetails(_ quotas: [CardQuotaWindow.SecondaryQuota]) -> Text {
    quotas.enumerated().reduce(Text("")) { text, pair in
      let (index, quota) = pair
      let state = quota.condition(at: now, config: config)
      let item = Text(quota.label(mode: mode, at: now))
      return text + Text(index == 0 ? "" : "  ·  ") +
        (state.needsAttention ? item.foregroundColor(state.tint).fontWeight(.medium) : item)
    }
  }

  var body: some View {
    let title = window.rowTitle(privacy: privacy, providerTitle: providerTitle)
    let pct = mode.displayPct(fromRemaining: window.remainingPct)
    let current = condition != .pending
    let reset = window.resetLabels(at: now)
    VStack(alignment: .leading, spacing: settings ? 6 : 4) {
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Text(title)
          .font(.system(size: settings ? 12.5 : 12, weight: .medium))
          .foregroundColor(.primary)
          .lineLimit(1)
          .minimumScaleFactor(0.9)
          .truncationMode(.middle)
        Spacer(minLength: 0)
        if current {
          if window.clientCache == true && (settings || navigates) {
            Text("客户端缓存").font(.system(size: 10))
          }
          if settings && condition.needsAttention {
            Text(condition.title).foregroundColor(color)
          }
          HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(mode.verbLabel).font(.system(size: settings ? 11 : 10.5))
            Text(MeterFormat.pct(pct))
              .font(.system(size: settings ? 13 : 12, weight: .semibold))
              .foregroundColor(condition.needsAttention ? color : .primary)
          }
          .fixedSize()
          .accessibilityHint(condition.needsAttention ? condition.title : "")
        }
        if navigates {
          Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
        }
      }

      if current {
        QuotaTrack(percent: pct, pace: condition == .cached ? nil : mode.displayPacePct(fromRemainingPace: window.pacePct), color: condition.trackColor)
        HStack(spacing: 6) {
          Text(reset.time)
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .accessibilityHint(reset.countdown ?? "")
          if settings, let countdown = reset.countdown {
            Spacer(minLength: 0)
            Text(countdown).fixedSize()
          }
        }
      } else {
        let pending = window.clientCache == true ? "需打开客户端同步" : "新周期未同步"
        Text(refreshing ? "查询中…" : pending).font(.caption)
      }
      if let detail, !detail.isEmpty {
        Group {
          if let quotas = window.secondaryQuotas, !quotas.isEmpty {
            secondaryDetails(quotas)
          } else {
            Text(detail)
          }
        }
        .lineLimit(2)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(.system(size: settings ? 11 : 10.5))
    .monospacedDigit()
    .foregroundColor(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

struct QuotaTrack: View {
  let percent: Double
  let pace: Double?
  let color: Color

  var body: some View {
    GeometryReader { geo in
      let width = max(0, geo.size.width)
      ZStack(alignment: .leading) {
        Capsule().fill(WickPalette.trackBackground)
        if percent > 0 {
          Capsule()
            .fill(color)
            .frame(width: min(width, max(3, width * percent / 100)))
        }
      }
      .frame(height: 5)
      .overlay(alignment: .leading) {
        if let pace {
          RoundedRectangle(cornerRadius: 1)
            .fill(WickPalette.paceGreen)
            .frame(width: 2, height: 7)
            .background(RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: .windowBackgroundColor)).padding(-1))
            .offset(x: max(1, min(width - 3, width * pace / 100 - 1)))
        }
      }
    }
    .frame(height: 5)
    .accessibilityHidden(true)
  }
}
