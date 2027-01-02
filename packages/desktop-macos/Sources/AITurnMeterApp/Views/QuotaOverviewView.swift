import AITurnMeterCore
import SwiftUI

extension MeterViewModel {
  func quotaOverview(at now: Date) -> QuotaOverview {
    let keys = orderedAllProviderKeys.filter { isToolEnabled($0) && ($0 != "claude" || claudeQuotaEnabled) }
    return QuotaOverview(cards: usageData?.cards ?? [:], providers: keys,
                         sections: menuBarConfig.popoverSections, config: alertConfig, now: now,
                         cached: !isActiveOverall || usageRefreshFailed)
  }
}

extension QuotaCondition {
  var tint: Color {
    switch self {
    case .normal: return WickPalette.quotaNormal
    case .fast, .low, .pending: return WickPalette.warning
    case .critical, .exhausted: return WickPalette.critical
    case .cached: return .secondary
    }
  }

  var trackColor: Color {
    self == .cached ? WickPalette.quotaNormal.opacity(0.68) : tint
  }

  var symbol: String {
    switch self {
    case .normal: return "checkmark.circle"
    case .fast: return "bolt.fill"
    case .low, .critical: return "exclamationmark.triangle.fill"
    case .exhausted: return "minus.circle.fill"
    case .cached: return "clock"
    case .pending: return "arrow.clockwise"
    }
  }
}

struct QuotaOverviewView: View {
  @ObservedObject var vm: MeterViewModel
  @AppStorage("atm.quotaOverview.order") private var order: QuotaOverview.Order = .provider
  private enum Filter { case all, attention, pending }
  @State private var filter: Filter = .all

  private var refreshing: Bool { vm.usageLoading || vm.antigravityRefreshing }
  private var status: String? {
    if !vm.daemonOnline { return "后台未启动，当前显示上次查询结果" }
    if !vm.masterEnabled { return "全局监控已暂停" }
    if vm.usageRefreshFailed { return "刷新失败，当前显示上次查询结果" }
    if vm.antigravityRefreshFailed { return "Antigravity 刷新失败，保留上次查询结果" }
    if vm.usageData?.quotaPartial == true { return "部分额度仍在后台刷新" }
    return nil
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let board = vm.quotaOverview(at: context.date)
      let attention = board.entries.filter { $0.condition.needsAttention }.count
      let pending = board.entries.filter { $0.condition == .pending }.count
      let rows = board.sorted(by: order).filter {
        filter == .all || (filter == .attention ? $0.condition.needsAttention : $0.condition == .pending)
      }
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 10) {
          Text("额度总览").font(.system(size: 18, weight: .semibold))
          Spacer()
          Picker("显示比例", selection: Binding(get: { vm.quotaDisplayMode }, set: vm.setQuotaDisplayMode)) {
            ForEach(QuotaDisplayMode.allCases, id: \.self) { mode in
              Text(mode.verbLabel).tag(mode)
            }
          }
          .pickerStyle(.segmented).labelsHidden().frame(width: 112)
          Button {
            if vm.canRefreshAntigravity { vm.refreshAntigravityAccounts() }
            else { vm.fetchUsageSummary(forceRefresh: true) }
          } label: {
            if refreshing { ProgressView().controlSize(.small).frame(width: 68) }
            else { Label("刷新全部", systemImage: "arrow.clockwise") }
          }
          .keyboardShortcut("r", modifiers: .command)
          .disabled(!vm.isActiveOverall || refreshing)
          .help(vm.canRefreshAntigravity ? "刷新所有额度，包括 Antigravity Manager 中的账号" : "重新查询各软件额度")
        }
        if let status {
          Label(status, systemImage: "info.circle")
            .font(.caption).foregroundColor(.secondary)
        }

        HStack(spacing: 5) {
          filterButton(.all, "全部", board.entries.count, .primary)
          filterButton(.attention, "需关注", attention, WickPalette.warning)
          filterButton(.pending, "未同步", pending, .secondary)
            .help("尚未获取当前周期的额度，刷新后仍无数据时可点开软件检查登录状态")
          Spacer(minLength: 2)
          Picker("排序", selection: $order) {
            ForEach(QuotaOverview.Order.allCases, id: \.self) { choice in
              Text(choice.rawValue).tag(choice)
            }
          }
          .labelsHidden().frame(width: 112)
        }

        if rows.isEmpty {
          VStack(spacing: 10) {
            Image(systemName: refreshing ? "arrow.clockwise" : filter == .all ? "gauge" : "checkmark.circle")
              .font(.system(size: 26))
            Text(refreshing ? "正在查询额度…" : filter == .all ? "暂无可用额度" :
                  filter == .attention ? "当前没有需要关注的额度" : "没有未同步的额度")
              .font(.headline)
            if filter != .all {
              Button("查看全部") { filter = .all }.buttonStyle(.link)
            }
          }
          .foregroundColor(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          SettingsGroupCard {
            HStack(spacing: 10) {
              Text("软件与额度").frame(maxWidth: .infinity, alignment: .leading)
              Text(vm.quotaDisplayMode.verbLabel).frame(width: 106, alignment: .trailing)
              Text("状态").frame(width: 79)
              Text("重置时间").frame(width: 103, alignment: .trailing)
              Spacer().frame(width: 8)
            }
            .font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color.primary.opacity(0.025))
            Divider()
            ScrollView {
              LazyVStack(spacing: 0) {
                ForEach(rows) { row in
                  if row.id != rows.first?.id { Divider().padding(.leading, 14) }
                  QuotaComparisonRow(vm: vm, row: row, now: context.date)
                }
              }
            }
            .id(filter)
            .id(order)
          }
          HStack(spacing: 5) {
            Image(systemName: "info.circle")
            Text("竖线表示均匀消耗时的参考值。上次查询的额度不参与预警。")
          }
          .font(.system(size: 11)).foregroundColor(.secondary)
        }
      }
      .padding(18)
    }
  }

  private func filterButton(_ target: Filter, _ title: String, _ count: Int, _ tint: Color) -> some View {
    let selected = target == filter
    return Button {
      filter = target
    } label: {
      HStack(spacing: 5) {
        Text(title)
        Text(String(count)).monospacedDigit()
          .foregroundColor(selected ? WickPalette.accent : count == 0 ? .secondary : tint)
      }
      .font(.system(size: 12, weight: selected ? .semibold : .regular))
      .foregroundColor(selected ? WickPalette.accent : .primary)
      .padding(.horizontal, 9).padding(.vertical, 5)
      .background(RoundedRectangle(cornerRadius: 6).fill(selected ? WickPalette.accent.opacity(0.10) : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct QuotaComparisonRow: View {
  @ObservedObject var vm: MeterViewModel
  let row: QuotaOverview.Entry
  let now: Date
  @State private var hovered = false

  var body: some View {
    let provider = vm.toolShortTitle(for: row.provider)
    let title = row.title(privacy: vm.privacyMode)
    let prefix = provider + " · "
    let name = title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
    let account = row.account?.quotaAccountTitle(index: row.accountIndex, privacy: vm.privacyMode)
    let mode = vm.quotaDisplayMode
    let condition = row.condition
    let color = condition.tint
    let estimate = condition == .cached || condition == .pending ? nil : row.window?.projectedRunout(at: now)
    let time = MeterFormat.timeText(row.fetchedAtMs, relativeTo: now)
    return Button {
      vm.openSettingsPane(.provider(row.provider))
    } label: {
      HStack(spacing: 10) {
        HStack(spacing: 9) {
          ToolGlyph.iconView(for: row.provider, sfSymbolOverride: vm.toolIconSymbol(for: row.provider), size: 17)
            .foregroundColor(vm.toolAccentColor(for: row.provider))
            .frame(width: 20)
          VStack(alignment: .leading, spacing: 3) {
            Text(provider).font(.system(size: 12.5, weight: .semibold))
            Text(name).foregroundColor(.secondary)
            if let account { Text(account).foregroundColor(.secondary).truncationMode(.middle) }
          }.lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        VStack(alignment: .trailing, spacing: 6) {
          if let window = row.window, condition != .pending {
            let pct = mode.displayPct(fromRemaining: window.remainingPct)
            Text(MeterFormat.pct(pct)).font(.system(size: 13, weight: .semibold)).foregroundColor(color)
            QuotaTrack(percent: pct, pace: condition == .cached ? nil : mode.displayPacePct(fromRemainingPace: window.pacePct), color: condition.trackColor)
          } else {
            Text("—").foregroundColor(.secondary)
          }
        }.frame(width: 106, alignment: .trailing)

        VStack(spacing: 3) {
          HStack(spacing: 4) {
            if condition == .normal && estimate != nil {
              Text("按当前速度").fontWeight(.medium)
            } else {
              Image(systemName: condition.symbol).font(.system(size: 10)).accessibilityHidden(true)
              Text(row.window?.clientCache == true ? (condition == .pending ? "需打开客户端" : "客户端缓存") : condition.title)
                .fontWeight(.medium)
            }
          }.foregroundColor(estimate != nil && condition == .normal ? .secondary : color)
          if let estimate, let duration = MeterFormat.compactCountdown(until: estimate, now: now, chinese: true) {
            Text("约\(duration)耗尽").font(.system(size: 10)).foregroundColor(.secondary)
              .lineLimit(1).minimumScaleFactor(0.85)
          } else if row.window?.clientCache != true && (condition == .cached || condition == .pending) && !time.isEmpty {
            Text(time).font(.system(size: 10)).foregroundColor(.secondary)
          }
        }.frame(width: 79)

        VStack(alignment: .trailing, spacing: 3) {
          if let window = row.window, condition != .pending {
            let reset = window.resetLabels(at: now, includeVerb: false)
            Text(reset.time)
              .fontWeight(.medium)
            if let countdown = reset.countdown { Text(countdown).foregroundColor(.secondary) }
          } else {
            Text("—").foregroundColor(.secondary)
          }
        }.frame(width: 103, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.85)

        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .medium)).frame(width: 8)
          .foregroundColor(hovered ? WickPalette.accent : .secondary.opacity(0.6))
      }
      .font(.system(size: 11)).monospacedDigit()
      .padding(.horizontal, 14).padding(.vertical, 10)
      .background(hovered ? WickPalette.cardHoverFill : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .help([provider, account, name, condition == .pending ? "暂未获得当前周期的额度，点击查看软件详情" : nil, estimate != nil ? "根据本周期平均消耗估算，实际时间随用量变化" : nil]
      .compactMap { $0 }.joined(separator: " · "))
  }
}
