import ActivityKit
import SwiftUI
import WidgetKit

struct ChargeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ChargeActivityAttributes.self) { context in
            lockBanner(context.state, stale: context.isStale)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .activityBackgroundTint(AppleProColors.graphite)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    let isFull = !context.state.charging && context.state.soc >= 100
                    VStack(alignment: .leading, spacing: 3) {
                        Label(
                            isFull ? "已充满" : (context.isStale ? "待刷新" : "充电中"),
                            systemImage: isFull ? "checkmark.circle.fill" : (context.isStale ? "clock" : "bolt.fill")
                        )
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppleProWidgetStyle.chargeTint(stale: context.isStale))
                        Text(context.state.vehicleName)
                            .font(.system(size: 10))
                            .foregroundStyle(AppleProWidgetStyle.islandSecondary)
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    let isFull = !context.state.charging && context.state.soc >= 100
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(context.state.soc)%")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .opacity(context.isStale ? 0.85 : 1)
                        (isFull ? Text("充电完成") : (context.isStale ? Text("上次 ") + Text(context.state.updatedAt, style: .time) : etaText(context.state)))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AppleProWidgetStyle.chargeTint(stale: context.isStale))
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    let isFull = !context.state.charging && context.state.soc >= 100
                    VStack(alignment: .leading, spacing: 8) {
                        chargingBar(progress: Double(context.state.soc) / 100, stale: context.isStale)
                        HStack(spacing: 14) {
                            if isFull {
                                Text("电池已充满")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(AppleProColors.chargeOnDark)
                            } else if context.isStale {
                                (Text("上次更新 ") + Text(context.state.updatedAt, style: .time))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                            } else {
                                if let text = powerText(context.state.powerWatts) {
                                    stat("功率", text)
                                }
                                if let amps = context.state.currentAmps {
                                    stat("电流", String(format: "%.1f A", abs(amps)))
                                }
                            }
                            Spacer(minLength: 8)
                            if context.state.rangeKm > 0 {
                                Text("\(context.state.rangeKm) km")
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(context.isStale ? AppleProWidgetStyle.islandSecondary : AppleProWidgetStyle.islandInk)
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(AppleProWidgetStyle.islandSecondary)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                let isFull = !context.state.charging && context.state.soc >= 100
                Image(systemName: isFull ? "checkmark.circle.fill" : (context.isStale ? "clock" : "bolt.fill"))
                    .foregroundStyle(AppleProWidgetStyle.chargeTint(stale: context.isStale))
            } compactTrailing: {
                Text("\(context.state.soc)%")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(AppleProWidgetStyle.chargeTint(stale: context.isStale))
            } minimal: {
                let isFull = !context.state.charging && context.state.soc >= 100
                Image(systemName: isFull ? "checkmark.circle.fill" : (context.isStale ? "clock" : "bolt.fill"))
                    .foregroundStyle(AppleProWidgetStyle.chargeTint(stale: context.isStale))
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(AppleProWidgetStyle.islandSecondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(AppleProColors.chargeOnDark.opacity(0.92))
        }
    }

    private func powerText(_ watts: Double?) -> String? {
        guard let w = watts, w > 0 else { return nil }
        return w >= 1000 ? String(format: "%.2f kW", w / 1000) : String(format: "%.0f W", w)
    }

    /// 充满剩余时间：有 chargeEndTime 时系统计时器自走（两次同步之间也实时走秒），
    /// 否则回退同步时刻的静态文案
    private func etaText(_ state: ChargeActivityAttributes.ContentState) -> Text {
        let now = Date()
        if let end = state.chargeEndTime, end > now {
            return Text("剩余 ") + Text(timerInterval: now...end, countsDown: true)
        }
        return Text(state.etaText)
    }

    private func lockBanner(_ state: ChargeActivityAttributes.ContentState, stale: Bool) -> some View {
        let isFull = !state.charging && state.soc >= 100
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(
                    isFull ? "已充满 100%" : (stale ? "充电中 · 待刷新" : (state.charging ? "车辆充电中" : "充电结束")),
                    systemImage: isFull ? "checkmark.circle.fill" : (stale ? "clock" : "bolt.car.fill")
                )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppleProWidgetStyle.chargeTint(stale: stale))
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(state.batteryName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                    Text(state.vehicleName)
                        .font(.system(size: 11))
                        .foregroundStyle(AppleProWidgetStyle.islandSecondary)
                        .lineLimit(1)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(state.soc)%")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .opacity(stale ? 0.85 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    (isFull ? Text("充电完成，可拔下充电器") : (stale ? Text("上次更新 ") + Text(state.updatedAt, style: .time) : etaText(state)))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isFull ? AppleProColors.chargeOnDark : AppleProWidgetStyle.islandSecondary)
                        .lineLimit(1)
                        .monospacedDigit()
                    if !isFull {
                        HStack(spacing: 10) {
                            if let text = powerText(state.powerWatts) {
                                Text(text)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle((stale ? AppleProWidgetStyle.islandSecondary : AppleProColors.chargeOnDark.opacity(0.9)))
                                    .monospacedDigit()
                            }
                            if let amps = state.currentAmps {
                                Text(String(format: "电流 %.1f A", abs(amps)))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle((stale ? AppleProWidgetStyle.islandSecondary : AppleProColors.chargeOnDark.opacity(0.9)))
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                Spacer(minLength: 8)
                if state.rangeKm > 0 {
                    Text("\(state.rangeKm) km")
                        .font(.system(size: 16, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(stale ? .white.opacity(0.72) : .white)
                }
            }

            chargingBar(progress: Double(state.soc) / 100, stale: stale)
        }
        .foregroundStyle(.white)
    }

    private func chargingBar(progress: Double, stale: Bool = false) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(AppleProWidgetStyle.islandLine)
                Capsule().fill(stale ? AppleProWidgetStyle.chargeTint(stale: true).opacity(0.75) : AppleProColors.chargeOnDark)
                    .frame(width: geo.size.width * CGFloat(min(max(progress, 0), 1)))
            }
        }
        .frame(height: 7)
        .accessibilityHidden(true)
    }
}
