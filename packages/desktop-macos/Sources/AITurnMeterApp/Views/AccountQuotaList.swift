import AITurnMeterCore
import SwiftUI

struct AccountQuotaList: View {
  @ObservedObject var vm: MeterViewModel
  let accounts: [ProviderAccountSnapshot]
  var settings = false
  var isAntigravity = false
  var groupInHeader: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: settings ? 13 : 8) {
      ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
        if index > 0 { Divider() }
        let name = account.quotaAccountTitle(index: index, privacy: vm.privacyMode)
        let date = MeterFormat.timeText(account.fetchedAtMs)
        HStack(spacing: 5) {
          Text(name)
            .font(.system(size: settings ? 13 : 12, weight: .semibold))
            .foregroundColor(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(name)
          Spacer(minLength: 2)
          if !date.isEmpty {
            let stamp = (account.stale == true ? "上次查询 " : "更新于 ") + date
            HStack(spacing: 3) {
              if !settings {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 10))
              }
              Text(settings ? stamp : date)
            }
            .font(.system(size: 10.5)).monospacedDigit()
            .foregroundColor(.secondary).fixedSize()
            .help(stamp).accessibilityLabel(stamp)
          }
        }
        let windows = account.quotaWindows ?? []
        let pending = MeterFormat.pendingQuotaTitle(account.quotaHint)
        let querying = vm.usageLoading || (isAntigravity && vm.antigravityRefreshing)
        let missingGroup = settings ? nil : account.missingSessionGroup
        if let missingGroup, let week = windows.first {
          if groupInHeader != missingGroup {
            Text(PrivacyRedactor.quotaTitle(missingGroup, id: week.id, enabled: vm.privacyMode))
              .font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
          }
          HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text("5 小时").font(.system(size: 12, weight: .medium))
                Spacer(minLength: 0)
                if !querying { refreshLink }
              }
              Text(querying ? "查询中…" : "新周期未同步")
                .font(.caption).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
            .help("上个周期已结束，尚未获取新额度。")
            QuotaWindowList(vm: vm, windows: [week], cached: account.stale == true,
                            providerTitle: missingGroup)
          }
        } else if pending != nil || windows.isEmpty {
          HStack {
            Text(vm.privacyMode ? "账号额度" : pending ?? "账号额度")
              .font(.system(size: settings ? 12.5 : 11.5, weight: .semibold))
              .lineLimit(1)
            Spacer()
            Text(querying ? "查询中…" : (pending == nil ? "暂无记录" : "新周期未同步"))
              .font(.caption).foregroundColor(.secondary)
              .help(pending == nil ? "尚未获取这个账号的额度" : "上个周期已结束，尚未获取新额度。请刷新账号额度。")
            if !querying { refreshLink }
          }
        }
        let rest = missingGroup == nil ? windows : Array(windows.dropFirst())
        if !rest.isEmpty {
          QuotaWindowList(vm: vm, windows: rest, settings: settings, cached: account.stale == true,
                          providerTitle: groupInHeader)
        }
      }
    }
  }

  @ViewBuilder private var refreshLink: some View {
    if isAntigravity && vm.canRefreshAntigravity {
      Button("刷新", action: vm.refreshAntigravityAccounts)
        .buttonStyle(.link).font(.caption)
        .help("刷新 Antigravity 所有账号的额度")
    }
  }
}

struct AntigravityRefreshButton: View {
  @ObservedObject var vm: MeterViewModel

  var body: some View {
    let refreshing = vm.antigravityRefreshing || vm.usageLoading
    Button(action: vm.refreshAntigravityAccounts) {
      HStack(spacing: 4) {
        if refreshing {
          ProgressView().controlSize(.mini)
          Text("正在刷新…")
        } else {
          Label("刷新账号额度", systemImage: "arrow.clockwise")
        }
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .disabled(refreshing)
    .help("通过 Antigravity Manager 刷新各账号的额度，不切换登录账号")
  }
}
