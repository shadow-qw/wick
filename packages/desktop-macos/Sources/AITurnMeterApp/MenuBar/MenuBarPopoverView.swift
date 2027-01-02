import AITurnMeterCore
import AppKit
import SwiftUI

private struct ProviderSwitcherBar: View {
  @ObservedObject var vm: MeterViewModel
  let switcherKeys: [String]
  @Binding var selection: String
  @State private var hoveredKey: String? = nil

  private func tabButton(for key: String, index: Int) -> some View {
    let isSelected = selection == key
    let isHovered = hoveredKey == key
    let name = vm.toolShortTitle(for: key)
    let primary = vm.isActiveOverall ? vm.menuBarCard(for: key)?.livePrimary() : nil
    let condition = primary?.condition(at: Date(), config: vm.alertConfig)
    let title = index < 9 ? "\(name) (⌘\(index + 1))" : name
    let hint = primary.map { vm.quotaDisplayMode.verbLabel + " " + MeterFormat.pct(vm.quotaDisplayMode.displayPct(fromRemaining: $0.remainingPct)) }
    return Button {
      selection = key
    } label: {
      ToolGlyph.iconView(for: key, sfSymbolOverride: vm.toolIconSymbol(for: key), size: 17)
        .frame(width: 19, height: 19)
        .foregroundColor(isSelected ? WickPalette.accent : (isHovered ? .primary : .secondary))
        .overlay(alignment: .topTrailing) {
          if key != "all", let condition, condition.needsAttention {
            Circle().fill(condition.tint).frame(width: 5, height: 5).offset(x: 5, y: -1)
          }
        }
        .frame(maxWidth: .infinity).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(isSelected ? WickPalette.accent.opacity(0.11) : (isHovered ? WickPalette.cardHoverFill : .clear)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(name)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .help([title, hint].compactMap { $0 }.joined(separator: " · "))
    .onHover { inside in
      if inside { hoveredKey = key }
      else if hoveredKey == key { hoveredKey = nil }
    }
  }

  // Keep the current tab visible even when selected by a keyboard shortcut.
  private var visibleKeys: [String] {
    guard switcherKeys.count > 6 else { return switcherKeys }
    var keys = Array(switcherKeys.prefix(5))
    if !keys.contains(selection), switcherKeys.contains(selection) { keys[4] = selection }
    return keys
  }

  var body: some View {
    let keys = visibleKeys
    let overflow = switcherKeys.filter { !keys.contains($0) }
    HStack(spacing: 4) {
      ForEach(keys, id: \.self) { key in
        tabButton(for: key, index: switcherKeys.firstIndex(of: key) ?? 0)
      }
      if !overflow.isEmpty {
        Menu {
          ForEach(overflow, id: \.self) { key in
            Button(vm.toolShortTitle(for: key)) { selection = key }
          }
        } label: {
          Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .medium))
            .foregroundColor(.secondary)
            .frame(width: 36, height: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("选择其他软件")
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .onChange(of: switcherKeys) { keys in
      if !keys.contains(selection) {
        selection = "all"
      }
    }
  }
}

private struct MiniUsageBarsView: View {
  let points: [CardDailyPoint]
  var currencySymbol: String = "$"
  var billingOnly: Bool = false
  var privacyMode: Bool = false
  @State private var hovered: CardDailyPoint? = nil

  private var useCostScale: Bool {
    billingOnly || points.contains { ($0.costUsd ?? 0) > 0 }
  }

  private func metricValue(_ pt: CardDailyPoint) -> Double {
    if useCostScale { return max(0, pt.costUsd ?? 0) }
    return Double(max(0, pt.totalTokens))
  }

  private var peakLabel: String {
    if useCostScale {
      let peak = points.map { max(0, $0.costUsd ?? 0) }.max() ?? 0
      let raw = peak > 0 ? MeterFormat.compactMoney(peak, symbol: currencySymbol) : "\(currencySymbol)0"
      return PrivacyRedactor.redactCost(raw, enabled: privacyMode)
    }
    let peakTok = points.map(\.totalTokens).max() ?? 0
    let raw = peakTok > 0 ? MeterFormat.tokens(peakTok) : "0"
    return PrivacyRedactor.redactTokens(raw, enabled: privacyMode)
  }

  var body: some View {
    let maxVal = max(0.000001, points.map(metricValue).max() ?? 0)

    VStack(spacing: 3) {
      HStack {
        if let pt = hovered {
          let moneyStr = PrivacyRedactor.redactCost(MeterFormat.money(pt.costUsd, symbol: currencySymbol), enabled: privacyMode)
          let tokStr = PrivacyRedactor.redactTokens(MeterFormat.tokens(pt.totalTokens), enabled: privacyMode)
          let hoverText = (billingOnly && pt.totalTokens == 0)
            ? "\(pt.label) · \(moneyStr)"
            : "\(pt.label) · \(moneyStr) · \(tokStr)"
          Text(hoverText)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundColor(.primary)
            .lineLimit(1)
        } else {
          Text(useCostScale ? "近 30 天费用" : "近 30 天用量")
            .font(.system(size: 10.5, weight: .medium)).foregroundColor(.secondary)
        }
        Spacer()
        Text("峰值 " + peakLabel)
          .font(.system(size: 10.5, weight: .medium))
          .monospacedDigit()
          .foregroundColor(.secondary)
      }
      .frame(height: 13)

      VStack(spacing: 0) {
        HStack(alignment: .bottom, spacing: 0) {
          ForEach(points) { pt in
            let val = metricValue(pt)
            let ratio = val > 0 ? CGFloat(val / maxVal) : 0
            let isHovered = hovered?.id == pt.id

            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
              .fill(
                val > 0
                  ? (isHovered ? WickPalette.accentFill : WickPalette.chartBar.opacity(0.90))
                  : Color.primary.opacity(isHovered ? 0.30 : 0.12)
              )
              .frame(maxWidth: .infinity)
              .frame(height: val > 0 ? max(4, ratio * 24) : 2.0)
              .padding(.horizontal, 1.0)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
          }
        }
        .frame(height: 26, alignment: .bottom)
        .overlay {
          GeometryReader { geo in
            Color.clear
              .contentShape(Rectangle())
              .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                  guard !points.isEmpty else { return }
                  let w = max(1, geo.size.width)
                  let idx = min(points.count - 1, max(0, Int((loc.x / w) * CGFloat(points.count))))
                  let target = points[idx]
                  if hovered?.id != target.id { hovered = target }
                case .ended:
                  hovered = nil
                }
              }
          }
        }

        Rectangle()
          .fill(Color.primary.opacity(0.12))
          .frame(height: 1)
      }
    }
  }
}

private struct CodexBarStyleCardView: View {
  @ObservedObject var vm: MeterViewModel
  let selection: String
  let card: CodexBarCardSnapshot
  let openOverview: () -> Void
  let openProvider: (String) -> Void
  var onLoginRequested: (String) -> Void = { _ in }
  var onOpenSession: ((CardSessionSummary) -> Void)? = nil
  @AppStorage("atm.popover.expandUsage") private var expandUsage = true
  @State private var isCardHovered: Bool = false
  @State private var expandedAccountTool: String?

  private var quotaUpdateLabel: String {
    if vm.usageRefreshFailed { return "刷新失败 · 上次数据" }
    if vm.usageLoading { return "刷新中…" }
    if card.quotaWindows?.first?.clientCache == true { return "客户端缓存" }
    if vm.usageData?.quotaPartial == true { return "部分额度未同步" }
    if selection == "antigravity", !card.antigravityQuotaAccounts.isEmpty {
      return "\(card.antigravityQuotaAccounts.count) 个账号"
    }
    if card.stale == true {
      let time = MeterFormat.timeText(card.quotaFetchedAtMs)
      return time.isEmpty ? "上次成功查询" : "上次查询 \(time)"
    }
    if selection == "antigravity" {
      if card.quotaWindows?.isEmpty != false { return "额度未同步" }
      if let time = card.quotaFetchedAtMs { return "额度更新于 \(MeterFormat.timeText(time))" }
    }
    return vm.relativeUpdateLabel()
  }

  @ViewBuilder
  private var otherAccounts: some View {
    let accounts = (card.accounts ?? []).filter { account in
      if selection == "antigravity" && account.accountEmail == nil { return false }
      if let primary = card.accountEmail {
        return account.accountEmail?.lowercased() != primary.lowercased()
      }
      return account.stale == true || account.id != card.accounts?.first?.id
    }
    if !isAll && !accounts.isEmpty {
      let expanded = expandedAccountTool == selection
      VStack(alignment: .leading, spacing: 5) {
        Button {
          expandedAccountTool = expanded ? nil : selection
        } label: {
          HStack(spacing: 4) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
            Text("\(card.accountEmail == nil && accounts.allSatisfy { $0.stale == true } ? "历史账号" : "其他账号")（\(accounts.count)）")
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if expanded {
          AccountQuotaList(vm: vm, accounts: accounts)
        }
      }
      .font(.system(size: 10, weight: .medium))
      .foregroundColor(secondaryText)
    }
  }

  private var isAll: Bool { selection == "all" }

  private var isExternal: Bool {
    (card.isExternal == true) || vm.isExternalProvider(selection)
  }

  private var curSym: String {
    card.resolvedCurrencySymbol
  }

  private var isBillingOnlyExternal: Bool {
    guard isExternal else { return false }
    let b = card.billingSummary
    return b?.todayTokens == nil && b?.periodTokens == nil && card.today.totalTokens == 0 && card.days30.totalTokens == 0
  }

  private var headerTitle: String {
    isAll ? "全部客户端" : vm.toolShortTitle(for: selection)
  }

  private var primaryText: Color {
    .primary
  }

  private var secondaryText: Color {
    .secondary
  }

  private var hasCliActivity: Bool {
    guard !isAll && !isExternal else { return false }
    return !(card.quotaWindows?.isEmpty ?? true)
      || card.accountEmail != nil
      || card.today.turnCount > 0
      || card.days30.turnCount > 0
      || vm.apps[selection]?.latestTurn != nil
  }

  private func isBuiltInAvailable(_ key: String) -> Bool {
    if vm.apps[key]?.installed ?? false { return true }
    if vm.apps[key]?.latestTurn != nil { return true }
    let c = vm.usageData?.cards?[key]
    return !(c?.quotaWindows?.isEmpty ?? true)
      || (key == "antigravity" && c?.antigravityQuotaAccounts.isEmpty == false)
      || c?.accountEmail != nil
      || ((c?.today.turnCount ?? 0) > 0)
      || ((c?.days30.turnCount ?? 0) > 0)
  }

  private var statusLabel: String {
    if isAll {
      let availableKeys = vm.orderedKeys.filter { isBuiltInAvailable($0) }
      let active = availableKeys.filter { vm.isActiveOverall && vm.isToolEnabled($0) }.count
      if !vm.daemonOnline { return "后台未启动" }
      if !vm.masterEnabled { return "已暂停" }
      return "\(active)/\(availableKeys.count) 监控中"
    }
    if isExternal {
      if !vm.daemonOnline { return "后台未启动" }
      if !vm.masterEnabled || !vm.isToolEnabled(selection) { return "已暂停" }
      return card.statusText ?? "外部插件"
    }
    let entry = vm.apps[selection]
    let appInstalled = entry?.installed ?? false
    guard appInstalled || hasCliActivity else { return "未安装" }
    if !vm.daemonOnline { return "后台未启动" }
    if !vm.masterEnabled || !vm.isToolEnabled(selection) { return "已暂停" }
    if vm.shouldLaunchWithInlineTPS(selection), let status = entry?.inlineStatusText { return status }
    if !appInstalled { return "CLI 监控中" }
    return "监控中"
  }

  private var latestTurn: TurnSummary? {
    if !isAll { return vm.apps[selection]?.latestTurn }
    var best: TurnSummary? = nil
    for key in vm.orderedKeys {
      guard vm.isToolEnabled(key),
            let turn = vm.apps[key]?.latestTurn else { continue }
      if best == nil || (turn.completedAtMs ?? 0) > (best?.completedAtMs ?? 0) {
        best = turn
      }
    }
    return best
  }

  private var resolvedTpsBadge: String? {
    if let tps = card.latestTpsText, !tps.isEmpty {
      return tps
    }
    if let raw = latestTurn?.tps, raw > 0 {
      return MeterFormat.tps(raw)
    }
    return nil
  }

  private var visibleWindows: [CardRecentWindow] {
    guard vm.menuBarConfig.popoverSections.showRecentWindows, !isBillingOnlyExternal else { return [] }
    return card.recentWindows.filter { $0.index == 0 || $0.turnCount > 0 }
  }

  private var visibleSessions: [CardSessionSummary] {
    guard vm.menuBarConfig.popoverSections.showRecentSessions,
          !isBillingOnlyExternal,
          let sessions = card.recentSessions,
          !sessions.isEmpty else {
      return []
    }
    return Array(sessions.prefix(3))
  }

  private var activeSessionCount: Int {
    guard !isBillingOnlyExternal, let sessions = card.recentSessions else { return 0 }
    return sessions.filter { $0.isActive == true }.count
  }

  private var dividerLine: some View {
    Rectangle()
      .fill(Color.primary.opacity(0.08))
      .frame(height: 0.5)
  }

  var body: some View {
    let baseRawWindows = card.quotaWindows ?? []
    let rawWindows: [CardQuotaWindow] = {
      if selection == "claude" && !vm.claudeQuotaEnabled { return [] }
      if isAll && !vm.claudeQuotaEnabled { return baseRawWindows.filter { $0.id != "overview-claude" } }
      return baseRawWindows
    }()
    let windows = isAll
      ? ProviderOrder.sortOverviewWindows(rawWindows, by: vm.orderedAllProviderKeys)
      : rawWindows
    let overviewOnlyExternalAlerts: [(key: String, meta: ExternalProviderMeta, card: CodexBarCardSnapshot?)] = {
      guard isAll, vm.isActiveOverall else { return [] }
      let presentIds = Set(windows.map(\.id))
      return vm.orderedAllProviderKeys.compactMap { key in
        guard vm.isExternalProvider(key),
              vm.isToolEnabled(key),
              !vm.showsPopoverTab(for: key),
              !presentIds.contains("overview-\(key)"),
              let meta = vm.externalProviderMeta(for: key) else {
          return nil
        }
        let extCard = vm.usageData?.cards?[key]
        let isResuming = vm.resumingProviders.contains(key)
        let needsAuth = extCard?.needsAuth == true
        let hasError = meta.ok == false || (extCard?.quotaHint?.isEmpty == false)
        guard isResuming || needsAuth || hasError else { return nil }
        return (key: key, meta: meta, card: extCard)
      }
    }()
    let agAccounts = selection == "antigravity" ? card.antigravityQuotaAccounts : []
    let accountGroup = ProviderAccountSnapshot.sharedQuotaGroup(in: agAccounts)
    let agOverview = isAll && vm.isToolEnabled("antigravity") && vm.showsPopoverTab(for: "antigravity")
      ? vm.usageData?.cards?["antigravity"]?.antigravityQuotaAccounts ?? [] : []
    let hasQuota = !agAccounts.isEmpty || !windows.isEmpty
    let displayEmail = (selection == "claude" && !vm.claudeQuotaEnabled) ? nil : card.accountEmail
    let displayPlan = (selection == "claude" && !vm.claudeQuotaEnabled) ? nil : card.planTitle

    VStack(alignment: .leading, spacing: 6) {
      header(email: displayEmail, plan: displayPlan, accountCount: agAccounts.count,
             accountGroup: accountGroup)
      dividerLine

      if refreshAccounts && vm.antigravityRefreshFailed {
        Text("Antigravity 刷新失败，保留上次记录。").font(.caption).foregroundColor(WickPalette.warning)
      } else if vm.usageRefreshFailed {
        Text("刷新失败，保留上次记录。").font(.caption).foregroundColor(WickPalette.warning)
      }

      if !agAccounts.isEmpty && (displayEmail != nil || windows.isEmpty) {
        AccountQuotaList(vm: vm, accounts: agAccounts, isAntigravity: true, groupInHeader: accountGroup)
      } else if !windows.isEmpty || !overviewOnlyExternalAlerts.isEmpty || agOverview.count > 1 {
        VStack(alignment: .leading, spacing: 7.5) {
          if !isAll, let title = MeterFormat.pendingQuotaTitle(card.quotaHint) {
            Text((vm.privacyMode ? "额度" : title) + " · 新周期未同步")
              .font(.system(size: 11)).foregroundColor(.secondary)
              .help("上个周期已结束，尚未获取新额度。点击右上角刷新或按 ⌘R。")
          }
          if !windows.isEmpty {
            QuotaWindowList(vm: vm, windows: windows, billingCard: isExternal ? card : nil, cached: card.stale == true,
                            openProvider: isAll ? openProvider : nil, providerTitle: isAll ? nil : headerTitle)
          }
          if agOverview.count > 1 {
            Button {
              vm.popoverSelection = "antigravity"
            } label: {
              HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                Text("Antigravity · \(agOverview.count) 个账号")
                Spacer()
                Text("查看重置时间")
                Image(systemName: "chevron.right")
              }
              .font(.system(size: 11, weight: .medium))
              .foregroundColor(WickPalette.accent)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
          ForEach(overviewOnlyExternalAlerts, id: \.key) { item in
            overviewExternalStatusRow(key: item.key, meta: item.meta, card: item.card)
          }
        }
      } else {
        HStack(spacing: 6) {
          Text(
            isAll
              ? "正在同步客户端登录与额度信息…"
              : (isExternal
                  ? (vm.resumingProviders.contains(selection) ? "正在恢复登录态…" : (card.displayQuotaHint ?? "等待外部插件返回配额数据"))
                  : (((vm.apps[selection]?.installed ?? false) || hasCliActivity)
                      ? (card.displayQuotaHint ?? (
                          selection == "cursor"
                            ? (vm.hasCursorCookie
                                ? "未读取到套餐限额 · 请重新登录"
                                : "需在「设置 → Cursor」授权读取或网页登录")
                            : (selection == "claude"
                                ? (!vm.claudeQuotaEnabled
                                    ? "纯本地离线模式 · 仅统计本地 Token、费用与轮次"
                                    : (vm.hasClaudeCookie
                                        ? "未读取到套餐限额 · 请刷新或重新登录"
                                        : "需在「设置 → Claude」读取本机登录或网页登录"))
                                : (selection == "codex"
                                    ? (card.accountEmail != nil
                                        ? "正在同步配额 · 请点击刷新或运行 Codex 后自动获取"
                                        : "当前为 API Key / 企业按量模式，或尚未登录 ChatGPT 账号")
                                    : (selection == "antigravity"
                                        ? "暂无法读取本地配额 · 请在 Antigravity 内查看剩余额度"
                                        : "企业/团队按量模式 · 无固定个人会话限额")))))
                      : "未检测到该客户端安装"))
          )
          .font(.system(size: 10.5))
          .foregroundColor(secondaryText)
          .lineLimit(2)
          Spacer(minLength: 4)
          if isExternal, card.needsAuth == true, !vm.resumingProviders.contains(selection),
             let auth = vm.externalProviderMeta(for: selection)?.auth, auth.supportsUiAuth {
            Button(auth.displayLabel) {
              onLoginRequested(selection)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .tint(WickPalette.accentFill)
          } else if selection == "cursor", !vm.hasCursorCookie, windows.isEmpty {
            Button("网页登录…") {
              onLoginRequested("cursor")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .tint(WickPalette.accentFill)
          } else if selection == "claude", vm.claudeQuotaEnabled, !vm.hasClaudeCookie, windows.isEmpty {
            Button("网页登录…") {
              onLoginRequested("claude")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .tint(WickPalette.accentFill)
          } else {
            Text(statusLabel)
              .font(.system(size: 10, weight: .medium))
              .foregroundColor(.secondary)
          }
        }
      }

      if agAccounts.isEmpty {
        otherAccounts
      } else if displayEmail == nil && !windows.isEmpty {
        // Anonymous live data cannot be attributed to a named account.
        dividerLine
        AccountQuotaList(vm: vm, accounts: agAccounts, isAntigravity: true, groupInHeader: accountGroup)
      }

      if !isBillingOnlyExternal, !(selection == "claude" && !vm.claudeQuotaEnabled), let resetCredits = card.resetCreditsText, !resetCredits.isEmpty {
        if selection == "cursor" || selection == "claude" {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(selection == "claude" ? "额外按量用量" : "按需超额用量")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(primaryText)
              Spacer(minLength: 4)
              Text(PrivacyRedactor.redactText(resetCredits, enabled: vm.privacyMode))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundColor(primaryText)
                .lineLimit(1)
            }
          }
        } else {
          VStack(alignment: .leading, spacing: 2) {
            Text("限额重置额度")
              .font(.system(size: 11, weight: .semibold))
              .foregroundColor(primaryText)
            Text(PrivacyRedactor.redactText(resetCredits, enabled: vm.privacyMode))
              .font(.system(size: 10.5))
              .foregroundColor(secondaryText)
              .lineLimit(1)
          }
        }
      }

      if selection == "claude", let magpie = vm.usageData?.costBudgets?.magpie, magpie.trailing7dTurns > 0 {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text("Magpie · 本地用量")
              .font(.system(size: 11.5, weight: .semibold))
              .foregroundColor(primaryText)
            Spacer(minLength: 4)
            if let tps = magpie.trailing7dTps, tps > 0 {
              Text(String(format: "%.1f tok/s", tps))
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundColor(secondaryText)
            }
          }
          HStack(spacing: 12) {
            let todayCostStr = PrivacyRedactor.redactCost(String(format: "$%.2f", magpie.todayCostUsd), enabled: vm.privacyMode)
            let weekCostStr = PrivacyRedactor.redactCost(String(format: "$%.2f", magpie.trailing7dCostUsd), enabled: vm.privacyMode)
            let todayTokStr = PrivacyRedactor.redactTokens(MeterFormat.tokens(Int(magpie.todayTokens)), enabled: vm.privacyMode)
            let weekTokStr = PrivacyRedactor.redactTokens(MeterFormat.tokens(Int(magpie.trailing7dTokens)), enabled: vm.privacyMode)
            Text("今日 \(todayCostStr) · \(todayTokStr)")
              .font(.system(size: 10.5))
              .foregroundColor(secondaryText)
            Text("近 7 日 \(weekCostStr) · \(weekTokStr)")
              .font(.system(size: 10.5))
              .foregroundColor(secondaryText)
            Spacer(minLength: 4)
          }
          HStack(spacing: 12) {
            if let daily = magpie.daily {
              Text(String(format: "日预算 %.0f%%", daily.pct))
                .font(.system(size: 10))
                .foregroundColor(daily.exceeded ? .red : secondaryText)
            }
            if let weekly = magpie.weekly {
              Text(String(format: "近 7 日预算 %.0f%%", weekly.pct))
                .font(.system(size: 10))
                .foregroundColor(weekly.exceeded ? .red : secondaryText)
            }
            Spacer(minLength: 4)
          }
        }
      }

      dividerLine

      let canCollapse = !isBillingOnlyExternal && (hasQuota || agOverview.count > 1)
      if canCollapse && !expandUsage {
        usageDisclosure
      } else {
        usageDetails(canCollapse: canCollapse)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
  }

  private var refreshAccounts: Bool {
    (isAll || selection == "antigravity") && vm.canRefreshAntigravity
  }

  private func header(email: String?, plan: String?, accountCount: Int, accountGroup: String?) -> some View {
    let refreshing = vm.usageLoading || (refreshAccounts && vm.antigravityRefreshing)
    let refreshLabel = isAll ? "刷新全部额度" : (refreshAccounts ? "刷新 Antigravity 所有账号" : "刷新额度")
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Text(isAll ? "额度概览" : headerTitle)
          .font(.system(size: 14, weight: .semibold))
          .lineLimit(1)
        if !isAll, let incident = vm.incidentStatus(for: selection),
           !["none","unknown"].contains(incident.indicator) {
          Circle()
            .fill(["critical","major"].contains(incident.indicator) ? Color.red : Color.orange)
            .frame(width: 6, height: 6).help(incident.description)
        }
        if isAll {
          Text(quotaUpdateLabel).font(.system(size: 10.5)).foregroundColor(.secondary).lineLimit(1)
        } else if accountCount > 0 {
          Text([accountGroup, "\(accountCount) 个账号"].compactMap { $0 }.joined(separator: " · "))
            .font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
        } else if !vm.privacyMode, let plan {
          Text(plan).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
        }
        Spacer(minLength: 2)
        if isAll {
          Button("查看全部", action: openOverview)
            .buttonStyle(.link).font(.system(size: 11))
            .help("打开额度总览，比较各个软件及账号")
        }
        Button {
          vm.refreshDoctorAndBootstrap()
          if refreshAccounts { vm.refreshAntigravityAccounts() }
          else { vm.fetchUsageSummary(forceRefresh: true) }
        } label: {
          Group {
            if refreshing { ProgressView().controlSize(.small) }
            else { Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium)) }
          }
          .frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(refreshing)
        .keyboardShortcut("r", modifiers: .command)
        .accessibilityLabel(refreshLabel)
        .help(refreshLabel + "  ⌘R")
      }
      if !isAll && accountCount == 0 {
        HStack(spacing: 5) {
          Text(email.map { PrivacyRedactor.redactEmail($0, enabled: vm.privacyMode) } ?? statusLabel)
            .truncationMode(.middle)
          Spacer(minLength: 2)
          Text(quotaUpdateLabel).fixedSize()
          if card.quotaWindows?.first?.clientCache == true, vm.apps[selection]?.appPath != nil {
            Button("打开 " + headerTitle) { vm.openClientApp(selection) }
              .buttonStyle(.link).disabled(vm.busy)
              .help("打开客户端并登录后同步最新额度")
          }
        }
        .lineLimit(1).font(.system(size: 11)).foregroundColor(.secondary)
      }
    }
  }

  private var usageDisclosure: some View {
    let today = PrivacyRedactor.redactCost(MeterFormat.money(card.today.costUsd, symbol: curSym), enabled: vm.privacyMode)
    let month = card.monthToDate.menuCost(symbol: curSym, privacy: vm.privacyMode)
    return Button {
      expandUsage = true
    } label: {
      HStack(spacing: 7) {
        Image(systemName: "chart.bar").font(.system(size: 12))
        if card.today.costUsd == nil && card.monthToDate.costUsd == nil {
          Text("用量详情").fontWeight(.medium)
        } else {
          Text(isExternal ? "今日" : "今日估算")
          Text(today).fontWeight(.medium).foregroundColor(.primary)
          Text("·")
          Text("本月")
          Text(month).fontWeight(.medium).foregroundColor(.primary)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.down")
          .font(.system(size: 10, weight: .medium))
      }
      .monospacedDigit().font(.system(size: 11.5))
      .lineLimit(1).minimumScaleFactor(0.83)
      .foregroundColor(.secondary)
      .padding(.vertical, 3)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help([vm.privacyMode ? nil : card.month?.partialCostExplanation, "展开用量详情、趋势与最近会话"].compactMap { $0 }.joined(separator: "\n"))
  }

  private func usageDetails(canCollapse: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      costSummary(canCollapse: canCollapse)

      // Recent Rolling 7-day Windows
      if !visibleWindows.isEmpty {
        VStack(alignment: .leading, spacing: 5) {
          Text("近 7 日与历史对比")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(secondaryText)

          ForEach(visibleWindows) { win in
            VStack(alignment: .leading, spacing: 1) {
              HStack(spacing: 6) {
                Text(win.title)
                  .font(.system(size: 11, weight: .semibold))
                  .foregroundColor(primaryText)
                  .lineLimit(1)
                Spacer()
                let winMoney = PrivacyRedactor.redactCost(MeterFormat.money(win.costUsd, symbol: curSym), enabled: vm.privacyMode)
                let winTok = PrivacyRedactor.redactTokens(MeterFormat.tokens(win.totalTokens), enabled: vm.privacyMode)
                Text("\(winMoney) · \(winTok)")
                  .font(.system(size: 11, weight: .semibold))
                  .monospacedDigit()
                  .foregroundColor(primaryText)
              }
              Text(win.rangeText)
                .font(.system(size: 10))
                .foregroundColor(secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
            }
          }
        }
      }

      // Recent Sessions (compact, up to 3)
      if !visibleSessions.isEmpty {
        dividerLine
        recentSessionsSection(sessions: visibleSessions, activeCount: activeSessionCount)
      }

      if !isBillingOnlyExternal && vm.menuBarConfig.popoverSections.showFooterModelInfo &&
         (card.topModel != nil || resolvedTpsBadge != nil) {
        HStack(spacing: 6) {
          if let topModel = card.topModel {
            Text("常用 \(topModel)").lineLimit(1).truncationMode(.middle)
          }
          Spacer(minLength: 0)
          if let tps = resolvedTpsBadge {
            Text(tps.hasPrefix("均 ") ? tps : "最近 \(tps)").monospacedDigit()
          }
        }
        .font(.system(size: 10.5))
        .foregroundColor(secondaryText)
      }
      if let note = card.footnote, !vm.privacyMode, !note.isEmpty {
        Text(note).font(.system(size: 10)).foregroundColor(secondaryText).lineLimit(2)
      }
    }
  }

  private func costSummary(canCollapse: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      // Cost & Usage Grid
      if isBillingOnlyExternal {
        let b = card.billingSummary
        let periodLabel = b?.periodLabel ?? "本月"
        let periodUsed: Double? = b?.periodCost ?? {
          if let limit = b?.periodLimit, let rem = b?.periodRemaining {
            return max(0, limit - rem)
          }
          return nil
        }()
        if vm.quotaDisplayMode == .used, let used = periodUsed {
          VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
              Text("\(periodLabel)已消耗")
                .font(.system(size: 10.5))
                .foregroundColor(secondaryText)
              Text(PrivacyRedactor.redactCost(MeterFormat.money(used, symbol: curSym), enabled: vm.privacyMode))
                .font(.system(size: 26, weight: .bold))
                .monospacedDigit()
                .foregroundColor(primaryText)
            }
          }
        } else if let rem = b?.periodRemaining {
          VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
              Text("\(periodLabel)剩余余额")
                .font(.system(size: 10.5))
                .foregroundColor(secondaryText)
              Text(PrivacyRedactor.redactCost(MeterFormat.money(rem, symbol: curSym), enabled: vm.privacyMode))
                .font(.system(size: 26, weight: .bold))
                .monospacedDigit()
                .foregroundColor(primaryText)
            }
          }
        }
      } else {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 18) {
            let today = PrivacyRedactor.redactCost(MeterFormat.money(card.today.costUsd, symbol: curSym), enabled: vm.privacyMode)
            let month = card.monthToDate
            usageColumn("今日", amount: today, tokens: card.today.totalTokens)
            usageColumn("本月", amount: month.menuCost(symbol: curSym, privacy: vm.privacyMode), tokens: month.totalTokens,
                        explanation: vm.privacyMode ? nil : month.partialCostExplanation)
          }
          .overlay { Rectangle().fill(WickPalette.surfaceBorder).frame(width: 1, height: 32) }
          .overlay(alignment: .topTrailing) {
            if canCollapse {
              Button {
                CostHistoryFlyoutController.shared.hideImmediately()
                expandUsage = false
              } label: {
                Image(systemName: "chevron.up")
                  .font(.system(size: 11, weight: .medium))
                  .foregroundColor(.secondary)
                  .frame(width: 22, height: 18)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("收起用量详情")
              .help("收起用量详情")
              .offset(y: -2)
            }
          }
          if !isExternal && card.today.turnCount > 0 {
            HStack {
              Text("\(card.today.countLabel) · \(card.today.modelCalls) 次调用").lineLimit(1).minimumScaleFactor(0.85)
              Spacer()
              if let rate = card.today.cacheRatePct {
                Text("今日缓存命中 \(MeterFormat.pct(rate))")
              }
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundColor(secondaryText)
          }
        }
      }

      // 30-day Mini Usage Chart
      if vm.menuBarConfig.popoverSections.showMiniChart && !isBillingOnlyExternal && !card.daily30.isEmpty {
        MiniUsageBarsView(
          points: card.daily30,
          currencySymbol: curSym,
          billingOnly: isBillingOnlyExternal,
          privacyMode: vm.privacyMode
        )
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .fill(isCardHovered ? WickPalette.cardHoverFill : Color.clear)
        .padding(-4)
    )
    .animation(.easeOut(duration: 0.14), value: isCardHovered)
    .contentShape(Rectangle())
    .onHover { inside in
      isCardHovered = inside
      CostHistoryFlyoutController.shared.setCardHovered(inside, vm: vm, card: card, selection: selection)
    }
  }

  private func overviewExternalStatusRow(
    key: String,
    meta: ExternalProviderMeta,
    card: CodexBarCardSnapshot?
  ) -> some View {
    let isResuming = vm.resumingProviders.contains(key)
    let hintText: String = isResuming
      ? "正在恢复登录态…"
      : (card?.displayQuotaHint ?? meta.error ?? card?.statusText ?? "等待配额数据")

    return HStack(spacing: 6) {
      VStack(alignment: .leading, spacing: 1.5) {
        Text(meta.shortName)
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(primaryText)
          .lineLimit(1)
        Text(vm.privacyMode ? "额度未同步" : hintText)
          .font(.system(size: 10))
          .foregroundColor(secondaryText)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: 4)
      if card?.needsAuth == true, !isResuming,
         let auth = meta.auth, auth.supportsUiAuth {
        Button(auth.displayLabel) {
          onLoginRequested(key)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.mini)
        .tint(WickPalette.accentFill)
      } else {
        Text(card?.statusText ?? "同步异常")
          .font(.system(size: 10, weight: .medium))
          .foregroundColor(.secondary)
          .lineLimit(1)
      }
    }
  }

  private func recentSessionsSection(sessions: [CardSessionSummary], activeCount: Int) -> some View {
    let activeDotColor = WickPalette.paceGreen

    return VStack(alignment: .leading, spacing: 4.5) {
      HStack(spacing: 6) {
        Text("会话")
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundColor(secondaryText)
        Spacer(minLength: 4)
        if activeCount > 0 {
          HStack(spacing: 4) {
            ZStack {
              Circle()
                .fill(activeDotColor.opacity(0.28))
                .frame(width: 9, height: 9)
              Circle()
                .fill(activeDotColor)
                .frame(width: 5, height: 5)
            }
            Text("\(activeCount) 个运行中")
              .font(.system(size: 9.5, weight: .semibold))
              .monospacedDigit()
              .foregroundColor(WickPalette.paceGreen)
          }
          .padding(.horizontal, 5.5)
          .padding(.vertical, 1.5)
          .background(
            Capsule()
              .fill(WickPalette.paceGreen.opacity(0.13))
          )
        }
      }

      ForEach(sessions) { session in
        let isActive = session.isActive == true
        let metaText = sessionMetaLine(session)

        HStack(alignment: .center, spacing: 6) {
          if isActive {
            ZStack {
              Circle()
                .fill(activeDotColor.opacity(0.28))
                .frame(width: 8, height: 8)
              Circle()
                .fill(activeDotColor)
                .frame(width: 4.5, height: 4.5)
            }
          } else {
            Circle()
              .fill(Color.secondary.opacity(0.32))
              .frame(width: 4.5, height: 4.5)
              .padding(.horizontal, 1.75)
          }

          VStack(alignment: .leading, spacing: 1) {
            Text(PrivacyRedactor.redactText(session.title, enabled: vm.privacyMode))
              .font(.system(size: 11, weight: .medium))
              .foregroundColor(primaryText)
              .lineLimit(1)
              .truncationMode(.tail)
            if !metaText.isEmpty {
              Text(metaText)
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundColor(secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            }
          }

          Spacer(minLength: 4)

          Text(PrivacyRedactor.redactTokens(MeterFormat.tokens(session.totalTokens), enabled: vm.privacyMode))
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(primaryText)
            .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
          onOpenSession?(session)
        }
      }
    }
  }

  private func sessionMetaLine(_ session: CardSessionSummary) -> String {
    var parts: [String] = []
    if let count = session.modelCount, count > 1 {
      parts.append("\(count) 个模型")
    } else if let model = session.model, !model.isEmpty, model.lowercased() != "unknown" {
      parts.append(model)
    }
    if let subCount = session.subagentCount, subCount > 0 {
      parts.append("\(subCount) 个子代理")
    }
    if let avgTps = session.avgTps, avgTps > 0 {
      parts.append(MeterFormat.tps(avgTps))
    }
    if let rel = relativeSessionTime(ms: session.lastActiveAtMs, isActive: session.isActive == true) {
      parts.append(rel)
    }
    return parts.joined(separator: " · ")
  }

  private func relativeSessionTime(ms: Double?, isActive: Bool) -> String? {
    guard let ms = ms, ms > 0 else {
      return isActive ? "刚刚" : nil
    }
    let delta = max(0, Int(Date().timeIntervalSince1970 - (ms / 1000.0)))
    if delta < 60 { return "刚刚" }
    if delta < 3600 { return "\(delta / 60) 分钟前" }
    if delta < 86400 { return "\(delta / 3600) 小时前" }
    return "\(delta / 86400) 天前"
  }

  private func usageColumn(_ period: String, amount: String, tokens: Int, explanation: String? = nil) -> some View {
    let volume = PrivacyRedactor.redactTokens(MeterFormat.tokens(tokens), enabled: vm.privacyMode)
    return VStack(alignment: .leading, spacing: 3) {
      Text(isExternal ? period : "\(period)估算")
        .font(.system(size: 10.5, weight: .medium)).foregroundColor(secondaryText)
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(amount).font(.system(size: 14, weight: .semibold)).foregroundColor(primaryText)
        Text("\(volume) tok").font(.system(size: 10)).foregroundColor(secondaryText)
      }
      .lineLimit(1).minimumScaleFactor(0.78).monospacedDigit()
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .help(explanation ?? (isExternal ? "服务商用量" : "按 API 价格折算，含输入与输出 Token"))
  }
}

private struct ToolbarAction: View {
  let title: String
  let symbol: String
  var showTitle = true
  var action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Image(systemName: symbol).font(.system(size: 12.5))
        if showTitle { Text(title).font(.system(size: 11.5, weight: .medium)) }
      }
      .foregroundColor(hovered ? WickPalette.accent : .primary.opacity(0.82))
      .padding(.horizontal, 7)
      .frame(height: 26)
      .background(RoundedRectangle(cornerRadius: 6).fill(hovered ? WickPalette.cardHoverFill : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .help(title)
    .onHover { hovered = $0 }
  }
}

private struct PopoverSectionHeights: Equatable {
  var header: CGFloat = 0
  var card: CGFloat = 0
  var footer: CGFloat = 0

  var total: CGFloat { header + card + footer }
}

private struct PopoverContentHeightKey: PreferenceKey {
  static var defaultValue = PopoverSectionHeights()
  static func reduce(value: inout PopoverSectionHeights, nextValue: () -> PopoverSectionHeights) {
    let next = nextValue()
    if next.header > 0 { value.header = next.header }
    if next.card > 0 { value.card = next.card }
    if next.footer > 0 { value.footer = next.footer }
  }
}

struct MenuBarPopoverView: View {
  static let width: CGFloat = 310
  @ObservedObject var vm: MeterViewModel
  let onOpenMainTab: (MainTab?) -> Void
  let onCheckUpdates: () -> Void
  let onClosePopover: () -> Void
  let onContentHeightChanged: (CGFloat) -> Void
  @State private var measuredCardHeight: CGFloat = 0

  private func isSwitcherToolAvailable(_ key: String) -> Bool {
    if vm.isExternalProvider(key) {
      return vm.externalProviderMeta(for: key) != nil || vm.usageData?.cards?[key] != nil
    }
    if vm.apps[key]?.installed ?? false { return true }
    if vm.apps[key]?.latestTurn != nil { return true }
    let card = vm.usageData?.cards?[key]
    return !(card?.quotaWindows?.isEmpty ?? true)
      || (key == "antigravity" && card?.antigravityQuotaAccounts.isEmpty == false)
      || (card?.accountEmail != nil)
      || ((card?.today.turnCount ?? 0) > 0)
      || ((card?.days30.turnCount ?? 0) > 0)
  }

  private var switcherKeys: [String] {
    let useFallback = vm.apps.isEmpty
    let ordered = vm.orderedAllProviderKeys.filter { key in
      let available = useFallback ? true : isSwitcherToolAvailable(key)
      return available && vm.isToolEnabled(key) && vm.showsPopoverTab(for: key)
    }
    return ["all"] + ordered
  }

  private var effectiveSelection: String {
    let candidate = vm.popoverSelection
    if candidate == "all" { return "all" }
    guard vm.showsPopoverTab(for: candidate) else { return "all" }
    if vm.isExternalProvider(candidate) {
      let exists = vm.externalProviderMeta(for: candidate) != nil || vm.usageData?.cards?[candidate] != nil
      return (exists && vm.isToolEnabled(candidate)) ? candidate : "all"
    }
    let available = vm.apps.isEmpty ? true : isSwitcherToolAvailable(candidate)
    return (available && vm.isToolEnabled(candidate)) ? candidate : "all"
  }

  private var activeCard: CodexBarCardSnapshot {
    if let snapshot = vm.menuBarCard(for: effectiveSelection) {
      return snapshot
    }
    let todayTotals = effectiveSelection == "all" ? vm.todaySummary : nil
    let emptyToday = CardTodayMetrics(
      costUsd: todayTotals?.estimatedCostUsd,
      totalTokens: todayTotals?.totalTokens ?? 0,
      totalInputTokens: todayTotals?.totalInputTokens ?? 0,
      outputTokens: todayTotals?.outputTokens ?? 0,
      turnCount: todayTotals?.conversationTurnCount ?? 0,
      callCount: todayTotals?.modelCalls ?? 0,
      cacheRatePct: todayTotals?.cacheRatePct,
      avgTps: todayTotals?.avgTps,
      cacheSavingsUsd: todayTotals?.cacheSavingsUsd
    )
    let emptyWin = CardWindowMetrics(
      costUsd: todayTotals?.estimatedCostUsd,
      totalTokens: todayTotals?.totalTokens ?? 0,
      turnCount: todayTotals?.conversationTurnCount ?? 0
    )
    return CodexBarCardSnapshot(
      accountEmail: nil,
      planTitle: nil,
      quotaWindows: nil,
      resetCreditsText: nil,
      quotaHint: nil,
      latestTpsText: nil,
      latestCacheText: nil,
      latestTurnSubline: nil,
      today: emptyToday,
      currentWindow: emptyWin,
      days30: emptyWin,
      daily30: [],
      projects: nil,
      recentWindows: [],
      topModel: nil
    )
  }

  private var showsContextStrip: Bool {
    !vm.runtime.runningFromDmg && (!vm.daemonOnline || !vm.masterEnabled)
  }

  private var popoverHeader: some View {
    let tabs = switcherKeys
    return VStack(alignment: .leading, spacing: 0) {
      ProviderSwitcherBar(vm: vm, switcherKeys: tabs, selection: $vm.popoverSelection)

      Divider().padding(.horizontal, 12).padding(.bottom, 2)
    }
    .fixedSize(horizontal: false, vertical: true)
    .background(
      GeometryReader { geo in
        Color.clear.preference(
          key: PopoverContentHeightKey.self,
          value: PopoverSectionHeights(header: geo.size.height)
        )
      }
    )
  }

  private var popoverFooter: some View {
    return VStack(alignment: .leading, spacing: 0) {
      if showsContextStrip {
        HStack {
          Text(vm.daemonOnline ? "全局监控已暂停" : "后台采集服务未运行")
            .font(.system(size: 11))
            .foregroundColor(.secondary)
          Spacer()
          Button(vm.daemonOnline ? "恢复显示" : "开启后台") {
            vm.setMasterEnabled(true)
          }
          .buttonStyle(.borderedProminent)
          .tint(WickPalette.accentFill)
          .controlSize(.mini)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
      }

      Divider().padding(.horizontal, 12)
      HStack(spacing: 2) {
        ToolbarAction(title: "用量", symbol: "chart.bar.xaxis") {
          onClosePopover()
          onOpenMainTab(.usage)
        }
        ToolbarAction(title: "轮次", symbol: "clock.arrow.circlepath") {
          onClosePopover()
          onOpenMainTab(.turns)
        }
        if let rawUrl = activeCard.detailUrl ?? vm.externalProviderMeta(for: effectiveSelection)?.detailUrl,
           let url = URL(string: rawUrl), CookieUtils.isAllowedExternalUrl(url) {
          ToolbarAction(title: "控制台", symbol: "arrow.up.right.square") {
            onClosePopover()
            NSWorkspace.shared.open(url)
          }
        }
        Spacer(minLength: 2)
        ToolbarAction(title: "设置", symbol: "gearshape") {
          let targetPane: SettingsPane = effectiveSelection == "all" ? .general : .provider(effectiveSelection)
          onClosePopover()
          vm.openSettingsPane(targetPane)
          onOpenMainTab(nil)
        }
        .keyboardShortcut(",", modifiers: .command)
        ToolbarAction(title: "退出 Wick", symbol: "power", showTitle: false) {
          NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
    }
    .fixedSize(horizontal: false, vertical: true)
    .background(
      GeometryReader { geo in
        Color.clear.preference(
          key: PopoverContentHeightKey.self,
          value: PopoverSectionHeights(footer: geo.size.height)
        )
      }
    )
  }

  var body: some View {
    let tabs = switcherKeys
    return VStack(alignment: .leading, spacing: 0) {
      popoverHeader
        .layoutPriority(2)

      ScrollView(.vertical, showsIndicators: false) {
        CodexBarStyleCardView(
          vm: vm,
          selection: effectiveSelection,
          card: activeCard,
          openOverview: {
            onClosePopover()
            vm.openSettingsPane(.quotas)
            onOpenMainTab(nil)
          },
          openProvider: { key in
            if tabs.contains(key) {
              vm.popoverSelection = key
            } else {
              onClosePopover()
              vm.openSettingsPane(.provider(key))
              onOpenMainTab(nil)
            }
          },
          onLoginRequested: { key in
            onClosePopover()
            onOpenMainTab(nil)
            DispatchQueue.main.async {
              if key == "cursor" {
                vm.showCursorLoginSheet = true
              } else if key == "claude" {
                vm.showClaudeLoginSheet = true
              } else {
                vm.startPluginLogin(key)
              }
            }
          },
          onOpenSession: { session in
            vm.selectedSessionForTimeline = SessionTimelineSelection(
              tool: session.tool,
              sessionId: session.sessionId,
              title: session.title
            )
            onClosePopover()
            onOpenMainTab(nil)
          }
        )
        .fixedSize(horizontal: false, vertical: true)
        .animation(.easeInOut(duration: 0.14), value: vm.privacyMode)
        .background(
          GeometryReader { geo in
            Color.clear.preference(
              key: PopoverContentHeightKey.self,
              value: PopoverSectionHeights(card: geo.size.height)
            )
          }
        )
      }
      .id(effectiveSelection)
      .frame(maxHeight: measuredCardHeight > 0 ? measuredCardHeight : nil)
      .layoutPriority(1)

      popoverFooter
        .layoutPriority(2)
    }
    .background(
      ZStack {
        ForEach(Array(tabs.prefix(9).enumerated()), id: \.offset) { idx, key in
          Button("") {
            vm.popoverSelection = key
          }
          .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
          .frame(width: 0, height: 0)
          .opacity(0.001)
          .accessibilityHidden(true)
        }
      }
    )
    .frame(minWidth: Self.width, idealWidth: Self.width, maxWidth: Self.width, maxHeight: .infinity, alignment: .top)
    .background(WickPalette.surfaceCanvas.opacity(0.90))
    .onPreferenceChange(PopoverContentHeightKey.self) { heights in
      if heights.card > 0, abs(measuredCardHeight - heights.card) > 0.5 {
        measuredCardHeight = heights.card
      }
      if heights.header > 0 && heights.card > 0 && heights.footer > 0 {
        onContentHeightChanged(heights.total)
      }
    }
    .onChange(of: vm.popoverSelection) { _ in
      CostHistoryFlyoutController.shared.hideImmediately()
    }
  }
}
