import SwiftUI

#if POLARIS_FULL_RUNTIME
import PolarisInstrumentRuntime

/// Local controller card. The host owns navigation; the native session owns BLE.
@MainActor
struct PolarisControllerDeviceCard: View {
    @EnvironmentObject private var instrumentRuntime: SharedInstrumentDeviceRuntime
    let onOpenSettings: () -> Void
    let onOpenScan: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
            let session = instrumentRuntime.session
            let connected = session?.controllerConnected == true
            let active = session?.controllerActive == true
            let remembered = session?.controllerName ?? PolarisInstrumentSession.savedControllerName
            AppleCard(padding: 14, onTap: {
                if active {
                    onOpenSettings()
                } else {
                    onOpenScan()
                }
            }) {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        PolarisDeviceBadge(symbol: DeviceKind.controllerIcon, tint: PolarisDeviceStyle.controllerTint)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("控制器").font(Theme.headline).foregroundStyle(Theme.label)
                                if connected { StatusPill(text: "已连接", color: AppleProColors.charge, pulsing: true) }
                                else if active { StatusPill(text: "连接中", color: AppleProColors.warning, pulsing: true) }
                            }
                            Text(connected ? (remembered.isEmpty ? (session?.controllerProtocol ?? "控制器") : remembered) : (remembered.isEmpty ? "远驱 / 凌博 / 速牛 / SPD / AUSI / APT" : "上次连接：\(remembered)"))
                                .font(Theme.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if active {
                            Button { session?.disconnectController() } label: {
                                Image(systemName: "xmark.circle").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                            .accessibilityLabel("断开控制器")
                        }
                        Image(systemName: connected ? "chevron.right" : "magnifyingglass")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.tertiary)
                    }
                    if connected, let session {
                        let readings = session.controllerReadings(now: timeline.date)
                        let temps = session.controllerTemperatures(now: timeline.date)
                        VStack(spacing: 8) {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                                PolarisDeviceSummaryTile(value: format(readings.speed, "%.1f"), unit: "km/h", label: "车速", color: AppleProColors.charge)
                                PolarisDeviceSummaryTile(value: format(readings.voltage, "%.1f"), unit: "V", label: "电压", color: Theme.brand)
                                PolarisDeviceSummaryTile(value: format(readings.current, "%.1f"), unit: "A", label: "电流", color: AppleProColors.action)
                            }
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                                PolarisDeviceSummaryTile(value: format(readings.power, "%.0f"), unit: "W", label: "功率", color: AppleProColors.warning)
                                PolarisDeviceSummaryTile(value: formatTemp(temps.controllerTempC), unit: "℃", label: "控制器温度", color: tempColor(temps.controllerTempC))
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("控制器")
        }
    }

    private func format(_ value: Double?, _ pattern: String) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: pattern, value)
    }

    private func formatTemp(_ value: Int?) -> String {
        guard let value else { return "--" }
        return "\(value)"
    }

    private func tempColor(_ value: Int?) -> Color {
        guard let value else { return Theme.secondary }
        if value >= 95 { return AppleProColors.danger }
        if value >= 75 { return AppleProColors.warning }
        return AppleProColors.action
    }
}

/// Native scanner presentation only. The host sheet owns scan exclusivity and handoff.
@MainActor
struct PolarisControllerDiscoveryPanel<EmptyContent: View>: View {
    @EnvironmentObject private var instrumentRuntime: SharedInstrumentDeviceRuntime
    @Binding var scanning: Bool
    let refreshID: UUID
    let onSelected: () -> Void
    @ViewBuilder let emptyContent: () -> EmptyContent

    @ViewBuilder
    var body: some View {
        if let session = instrumentRuntime.session {
            PolarisControllerScanPanel(session: session, surface: Theme.surface, ink: Theme.label,
                secondary: Theme.secondary, accent: Theme.brand, icon: DeviceKind.controllerIcon,
                scanning: $scanning, refreshID: refreshID, onSelected: onSelected, emptyContent: emptyContent)
        } else {
            ProgressView().task { instrumentRuntime.ensureSession() }
        }
    }
}
#endif

/// Shared host-style entry, without dependencies on native runtime types.
struct PolarisControllerScanEntry: View {
    let visible: Bool
    let disabled: Bool
    let onSelect: () -> Void

    @ViewBuilder
    var body: some View {
        if visible {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    PolarisDeviceBadge(symbol: DeviceKind.controllerIcon, tint: PolarisDeviceStyle.controllerTint, size: 42, iconSize: 19)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("控制器").font(Theme.headline).foregroundStyle(Theme.label)
                        Text("按控制器品牌及原有协议搜索")
                            .font(Theme.caption).foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").foregroundStyle(Theme.tertiary)
                }
                .padding(14)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .disabled(disabled)
        }
    }
}

/// The single protocol/settings entry uses the same card geometry as compatible battery protocols.
struct PolarisControllerProtocolEntry: View {
    let disabled: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                PolarisDeviceBadge(symbol: DeviceKind.controllerIcon, tint: PolarisDeviceStyle.controllerTint, size: 42, iconSize: 19)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("控制器").font(Theme.headline).foregroundStyle(Theme.label)
                        Text("品牌协议").font(.caption2.weight(.medium))
                            .foregroundStyle(AppleProColors.selectionInk)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(AppleProColors.selectionFill, in: Capsule())
                    }
                    Text("品牌选择 · 连接设置 · 实时数据与测速校准")
                        .font(Theme.caption).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").foregroundStyle(Theme.tertiary)
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel("控制器品牌协议与设置")
    }
}
