import SwiftUI

#if POLARIS_FULL_RUNTIME
import PolarisInstrumentRuntime

/// Shared native battery presentation. Host routes and original device polling
/// remain outside this layer; the native runtime owns the connection.
@MainActor
enum PolarisBatteryDeviceViews {
    static func session(_ candidate: PolarisInstrumentSession?, forMeter: Bool) -> PolarisInstrumentSession? {
        guard let session = candidate,
              session.nativeBatteryActive || session.nativeBatteryConnected,
              session.nativeBatteryIsMeter == forMeter else { return nil }
        return session
    }

    static func statusPill(_ session: PolarisInstrumentSession) -> some View {
        StatusPill(text: session.nativeBatteryConnected ? "已连接" : "连接中",
                   color: session.nativeBatteryConnected ? AppleProColors.charge : AppleProColors.warning, pulsing: true)
    }

    static func disconnectButton(_ session: PolarisInstrumentSession, title: String) -> some View {
        Button { session.disconnectBattery() } label: {
            Image(systemName: "xmark.circle")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
        .accessibilityLabel("断开\(title)")
    }

    static func summary(_ session: PolarisInstrumentSession, now: Date) -> some View {
        let readings = session.nativeBatteryReadings(now: now)
        func format(_ value: Double?, _ pattern: String) -> String {
            guard let value, value.isFinite else { return "--" }
            return String(format: pattern, value)
        }
        return HStack(spacing: 8) {
            PolarisDeviceSummaryTile(value: readings?.soc.map { String($0) } ?? "--", unit: "%", label: "电量", color: AppleProColors.charge)
            PolarisDeviceSummaryTile(value: format(readings?.voltage, "%.1f"), unit: "V", label: "电压", color: Theme.brand)
            PolarisDeviceSummaryTile(value: format(readings?.current.map { abs($0) }, "%.1f"), unit: "A", label: "电流", color: AppleProColors.action)
            PolarisDeviceSummaryTile(value: format(readings?.power.map { abs($0) }, "%.0f"), unit: "W", label: "功率", color: AppleProColors.warning)
        }
    }
}

/// Compact metric appearance shared by the battery and controller cards.
struct PolarisDeviceSummaryTile: View {
    let value: String
    let unit: String
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .scaledFont(16, weight: .bold, design: .rounded)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !unit.isEmpty {
                    Text(unit)
                        .scaledFont(11, weight: .semibold)
                        .foregroundStyle(Theme.secondary)
                }
            }
            Text(label)
                .scaledFont(10.5)
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// The same battery-source settings entry is used by BMS and meter cards.
@MainActor
struct PolarisBatterySettingsLink: View {
    @EnvironmentObject private var instrumentRuntime: SharedInstrumentDeviceRuntime
    let forMeter: Bool
    let onOpen: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let session = instrumentRuntime.session
            let active = session?.nativeBatteryActive == true && session?.nativeBatteryIsMeter == forMeter
            Button {
                onOpen()
            } label: {
                HStack {
                    Label("电量来源设置", systemImage: "slider.horizontal.3")
                        .font(Theme.caption.weight(.semibold))
                    Spacer()
                    if active, let session {
                        Text(session.nativeBatteryProtocol + " · " + session.nativeBatteryStatus)
                            .font(.caption2).lineLimit(1)
                    } else {
                        Text("兼容协议 · 小哈 · 电压估算").font(.caption2)
                    }
                    Image(systemName: "chevron.right").font(.caption2)
                }
                .foregroundStyle(Theme.secondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, 6)
        }
    }
}
#endif

/// Presentation only; the caller stops the current scan before routing.
struct PolarisCompatibleBatteryScanEntry: View {
    let disabled: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                PolarisDeviceBadge(symbol: PolarisDeviceIconCatalog.battery, tint: PolarisDeviceStyle.bmsTint, size: 42, iconSize: 19)
                VStack(alignment: .leading, spacing: 4) {
                    Text("兼容电池协议").font(Theme.headline).foregroundStyle(Theme.label)
                    Text("BMS / 计量模块 · 原有兼容协议及电量来源")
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
