import ActivityKit
import SwiftUI
import WidgetKit

struct CastLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CastActivityAttributes.self) { context in
            lockBanner(context.state, isStale: context.isStale)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .activityBackgroundTint(Color.black.opacity(0.88))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(
                            context.isStale ? "投屏已断开" : context.state.title,
                            systemImage: context.isStale ? "wifi.slash" : "airplayvideo"
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(context.isStale ? .gray : Color(red: 0.35, green: 0.72, blue: 1.0))
                        Text(context.isStale ? "等待连接状态更新" : context.state.detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.isStale {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(context.state.sizeText)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(timerInterval: context.state.startedAt...Date.distantFuture, countsDown: false)
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(0.7))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.isStale
                             ? "打开 App 查看连接状态"
                             : context.state.dashboard ? "画面已送到极核仪表" : "本机预览与触控可用")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Image(systemName: context.isStale ? "wifi.slash" : "bolt.car.fill")
                            .foregroundStyle(context.isStale ? .gray : Color(red: 0.35, green: 0.72, blue: 1.0))
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                Image(systemName: context.isStale ? "wifi.slash" : "airplayvideo")
                    .foregroundStyle(context.isStale ? .gray : Color(red: 0.35, green: 0.72, blue: 1.0))
            } compactTrailing: {
                Text(context.isStale ? "断开" : "投屏")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(context.isStale ? .gray : Color(red: 0.35, green: 0.72, blue: 1.0))
            } minimal: {
                Image(systemName: context.isStale ? "wifi.slash" : "airplayvideo")
                    .foregroundStyle(context.isStale ? .gray : Color(red: 0.35, green: 0.72, blue: 1.0))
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isStale ? .gray : Color(red: 0.45, green: 0.78, blue: 1.0))
                Spacer(minLength: 8)
                if !isStale {
                    Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            if !isStale {
                HStack {
                    Text(state.detail)
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(state.sizeText)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            Text(isStale
                 ? "打开 App 查看连接状态。"
                 : state.dashboard ? "画面已送到极核仪表。" : "本机预览与触控可用。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
        }
        .foregroundStyle(.white)
    }
}
