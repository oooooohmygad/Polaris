import SwiftUI

/// The host owns vehicle commands and busy state. These views own only presentation.
struct PolarisVehicleSideActionCard: View {
    let icon: String
    let title: String
    let tint: Color
    let busy: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                if busy {
                    ProgressView().tint(tint).frame(height: 24)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(tint)
                        .frame(height: 24)
                }
                Text(title).font(.caption.weight(.medium)).foregroundStyle(Theme.label)
                    .lineLimit(1)
            }
            .frame(width: 66, height: 72)
            .appleProCardSurface(radius: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
        .disabled(disabled)
        .accessibilityLabel(title)
    }
}

struct PolarisVehiclePowerButton: View {
    let locked: Bool
    let online: Bool
    let loading: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        let accent = locked ? AppleProColors.action : BentoAccent.amber.fill
        let foreground = locked ? AppleProColors.onAction : BentoTokens.coloredInk
        let actionTitle = loading ? "请求中…" : (locked ? "开机" : "关机")
        let stateText = online ? (locked ? "车辆已关机" : "车辆已开机") : "离线 · 指令将排队"

        return Button {
            action()
        } label: {
            ZStack {
                HStack {
                    ZStack {
                        Circle()
                            .fill(foreground.opacity(0.12))
                            .frame(width: 40, height: 40)
                        if loading {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(foreground)
                                .scaleEffect(0.85)
                        } else {
                            Image(systemName: locked ? "lock.fill" : "lock.open.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(foreground)
                                .contentTransition(Motion.gatedContentTransition(.symbolEffect(.replace)))
                        }
                    }
                    Spacer(minLength: 0)
                }

                VStack(spacing: 2) {
                    Text(actionTitle)
                        .font(.headline)
                        .foregroundStyle(foreground)
                        .lineLimit(1)
                    Text(stateText)
                        .scaledFont(11, weight: .semibold)
                        .foregroundStyle(foreground.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .background {
                RoundedRectangle(cornerRadius: BentoTokens.cardRadius, style: .continuous)
                    .fill(accent)
            }
            .shadow(color: Theme.cardShadow, radius: 12, x: 0, y: 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0.03))
        .disabled(disabled)
        .animation(Motion.gated(Motion.spring), value: locked)
        .animation(Motion.gated(Motion.quick), value: online)
        .accessibilityLabel(actionTitle)
        .accessibilityValue(stateText)
    }
}
