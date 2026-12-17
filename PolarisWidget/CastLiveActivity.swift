import ActivityKit
import SwiftUI
import WidgetKit

struct CastLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CastActivityAttributes.self) { context in
            lockBanner(context.state, isStale: context.isStale)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .activityBackgroundTint(AppleProColors.graphite)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(
                            context.isStale ? "投屏已断开" : context.state.title,
                            systemImage: context.isStale ? "wifi.slash" : "airplayvideo"
                        )
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(context.isStale ? AppleProWidgetStyle.islandSecondary : AppleProWidgetStyle.islandAccent)
                        Text(context.isStale ? "App 已停止运行" : context.state.detail)
                            .scaledFont(10)
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.state.sizeText)
                            .scaledFont(13, weight: .bold, design: .rounded)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        (context.isStale ? Text("已断开") : Text(timerInterval: context.state.startedAt...Date.distantFuture, countsDown: false))
                            .scaledFont(11, weight: .medium, design: .rounded)
                            .foregroundStyle(.white.opacity(0.7))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.isStale
                             ? "长按或锁屏清除该提醒"
                             : context.state.dashboard ? "画面已送到极核仪表" : "本机预览与触控可用")
                            .scaledFont(12, weight: .medium)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Image(systemName: context.isStale ? "wifi.slash" : "bolt.car.fill")
                            .foregroundStyle(context.isStale ? AppleProWidgetStyle.islandSecondary : AppleProWidgetStyle.islandAccent)
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                Image(systemName: context.isStale ? "wifi.slash" : "airplayvideo")
                    .foregroundStyle(context.isStale ? AppleProWidgetStyle.islandSecondary : AppleProWidgetStyle.islandAccent)
            } compactTrailing: {
                Text(context.isStale ? "断开" : "投屏")
                    .scaledFont(12, weight: .bold, design: .rounded)
                    .foregroundStyle(context.isStale ? AppleProWidgetStyle.islandSecondary : AppleProWidgetStyle.islandAccent)
            } minimal: {
                Image(systemName: context.isStale ? "wifi.slash" : "airplayvideo")
                    .foregroundStyle(context.isStale ? AppleProWidgetStyle.islandSecondary : AppleProWidgetStyle.islandAccent)
            }
        }
    }

    private func lockBanner(_ state: CastActivityAttributes.ContentState, isStale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(
                    isStale ? "投屏已断开" : state.title,
                    systemImage: isStale ? "wifi.slash" : "airplayvideo"
                )
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(isStale ? AppleProWidgetStyle.islandSecondary : AppleProWidgetStyle.islandAccent)
                Spacer(minLength: 8)
                (isStale ? Text("已断开") : Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false))
                    .scaledFont(13, weight: .semibold, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
            }
            HStack {
                Text(isStale ? "App 已停止运行" : state.detail)
                    .scaledFont(15, weight: .semibold)
                Spacer()
                Text(state.sizeText)
                    .scaledFont(13, weight: .medium, design: .rounded)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Text(isStale
                 ? "可长按或到锁屏清除该提醒。"
                 : state.dashboard ? "画面已送到极核仪表，锁屏也可继续。" : "本机预览与触控可用，锁屏也可继续。")
                .scaledFont(12)
                .foregroundStyle(.white.opacity(0.55))
        }
        .foregroundStyle(.white)
    }
}
