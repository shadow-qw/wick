import AITurnMeterCore
import SwiftUI

struct UsageAnalyticsSectionView: View {
  let analytics: UsageAnalyticsResponse?
  let roi: SubscriptionRoiSnapshot?
  let privacyMode: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let roi {
        roiCard(roi)
      }

      if let analytics {
        cacheCard(analytics.cacheDiagnostics)
        codingActivityCard(analytics)
      }
    }
  }

  @ViewBuilder
  private func roiCard(_ roi: SubscriptionRoiSnapshot) -> some View {
    SettingsGroupCard {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label("订阅回本 / ROI 估算（本月）", systemImage: "chart.line.uptrend.xyaxis")
            .font(.subheadline.weight(.semibold))
          Spacer()
          if let mult = roi.total.multiplier {
            Text(privacyMode ? "••x" : (roi.total.incomplete ? "≥ " : "") + String(format: "%.2fx", mult))
              .font(.title3.weight(.bold).monospacedDigit())
              .foregroundColor(mult >= 1.0 ? WickPalette.paceGreen : WickPalette.warning)
          }
        }

        WrapFlowLayout(spacing: 14, lineSpacing: 8) {
          kpi("月费合计", PrivacyRedactor.redactCost(MeterFormat.usd(roi.total.planFeeUsd), enabled: privacyMode))
          if let amount = roi.total.apiCostUsd {
            kpi(roi.total.incomplete ? "已知 API 价值" : "等效 API 价值",
                PrivacyRedactor.redactCost(MeterFormat.usd(amount), enabled: privacyMode))
          }
          if !roi.total.incomplete, let net = roi.total.netSavingsUsd {
            kpi(net >= 0 ? "净省" : "未回本",
                PrivacyRedactor.redactCost(MeterFormat.usd(abs(net)), enabled: privacyMode),
                color: net >= 0 ? WickPalette.paceGreen : WickPalette.warning)
          }
        }
        if roi.total.incomplete {
          Text(roi.total.multiplier == nil ? "缺少价格，暂无法计算回本倍数" : "部分调用缺少价格，回本倍数仅表示下限")
            .font(.caption).foregroundColor(WickPalette.warning)
        }

        if !roi.byTool.isEmpty {
          WrapFlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(roi.byTool.keys.sorted(), id: \.self) { tk in
              if let item = roi.byTool[tk] {
                let multText = privacyMode ? "••x" : (item.multiplier.map { (item.incomplete ? "≥" : "") + String(format: "%.1fx", $0) } ?? "待定价")
                Text("\(tk): \(multText)")
                  .font(.caption2.monospacedDigit())
                  .padding(.horizontal, 7)
                  .padding(.vertical, 3)
                  .background(Capsule().fill(WickPalette.surfaceSubtle))
              }
            }
          }
        }
      }
      .padding(14)
    }
  }

  @ViewBuilder
  private func cacheCard(_ cache: AnalyticsCacheDiagnostics) -> some View {
    if let short = cache.shortGap, let long = cache.longGap, short.turns + long.turns > 0 {
      SettingsGroupCard {
        VStack(alignment: .leading, spacing: 9) {
          HStack {
            Label("对话间隔与缓存命中率", systemImage: "clock.arrow.circlepath")
              .font(.subheadline.weight(.semibold))
            Spacer()
            Text("疑似失效 \(cache.ttlDropCount) 次")
              .font(.caption.monospacedDigit())
              .foregroundColor(cache.ttlDropCount > 0 ? WickPalette.warning : Color.secondary)
          }
          gapRow("5 分钟以内", short)
          gapRow("超过 5 分钟", long)
          Text("只比较同一会话、同一模型的相邻本地轮次，按输入 Token 加权。5 分钟是分析分组，不代表缓存有效期。")
            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
          DisclosureGroup("判断依据与用量") {
            VStack(alignment: .leading, spacing: 8) {
              Text("间隔超过 5 分钟、前一轮命中率至少 40%，且下一轮下降至少 25 个百分点时，记为一次疑似失效。上下文变化也可能导致下降。")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
              WrapFlowLayout(spacing: 14, lineSpacing: 8) {
                kpi("缓存读取", tokenText(cache.totalCacheReadTokens))
                kpi("缓存写入", tokenText(cache.totalCacheWriteTokens))
                if cache.ttlDropCount > 0 {
                  kpi("疑似失效轮次的非缓存输入", tokenText(cache.uncachedAfterDropTokens))
                }
              }
            }
            .padding(.top, 5)
          }
          .font(.caption)
        }
        .padding(14)
      }
    }
  }

  private func tokenText(_ value: Int) -> String {
    PrivacyRedactor.redactTokens(MeterFormat.tokens(value), enabled: privacyMode)
  }

  private func gapRow(_ label: String, _ sample: CacheGapSummary) -> some View {
    HStack(spacing: 10) {
      Text(label).frame(width: 74, alignment: .leading)
      GeometryReader { geo in
        Capsule().fill(WickPalette.trackBackground)
          .overlay(alignment: .leading) {
            Capsule().fill(WickPalette.chartBar)
              .frame(width: geo.size.width * CGFloat(min(100, max(0, sample.ratePct ?? 0)) / 100))
          }
      }
      .frame(height: 6)
      Text(sample.turns == 0 ? "暂无样本" : MeterFormat.pct(sample.ratePct))
        .frame(width: 60, alignment: .trailing)
      Text("\(sample.turns) 轮").foregroundColor(.secondary).frame(width: 64, alignment: .trailing)
    }
    .font(.caption.monospacedDigit())
  }

  @ViewBuilder
  private func codingActivityCard(_ a: UsageAnalyticsResponse) -> some View {
    SettingsGroupCard {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Label("活跃编码时长与 24h 时段分布", systemImage: "clock.badge.checkmark")
            .font(.subheadline.weight(.semibold))
        }

        WrapFlowLayout(spacing: 14, lineSpacing: 8) {
          kpi("累计活跃", String(format: "%.1fh", a.activeHours))
          kpi("活跃天数", "\(a.activeDays) 天")
          kpi("日均活跃", String(format: "%.0fm", a.avgMinutesPerActiveDay))
          kpi("最长连续活跃", String(format: "%.0fm", a.longestSessionMinutes))
        }

        if let cloud = a.cloudTurnCount, cloud > 0 {
          Text("缓存统计包含 \(cloud) 条云端记录。活跃时长和间隔分析仅使用本地记录。")
            .font(.caption).foregroundColor(.secondary)
        }
        let maxMin = max(1.0, a.hourly.map(\.activeMinutes).max() ?? 1.0)
        HStack(alignment: .bottom, spacing: 3) {
          ForEach(a.hourly) { bucket in
            let ratio = min(1.0, max(0.04, bucket.activeMinutes / maxMin))
            VStack(spacing: 2) {
              RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(bucket.activeMinutes > 0 ? WickPalette.chartBar : WickPalette.surfaceSubtle)
                .frame(height: max(3, CGFloat(ratio) * 44))
              Text(bucket.hour % 6 == 0 ? "\(bucket.hour)" : "")
                .font(.system(size: 9).monospacedDigit())
                .foregroundColor(.secondary)
                .frame(height: 11)
            }
            .frame(maxWidth: .infinity)
            .help("\(String(format: "%02d:00", bucket.hour)) · \(bucket.turnCount) 轮 · \(Int(bucket.activeMinutes.rounded())) 分钟")
          }
        }
        .frame(height: 58)
      }
      .padding(14)
    }
  }

  @ViewBuilder
  private func kpi(_ title: String, _ value: String, color: Color = .primary) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption2)
        .foregroundColor(.secondary)
      Text(value)
        .font(.callout.weight(.semibold).monospacedDigit())
        .foregroundColor(color)
    }
  }
}
