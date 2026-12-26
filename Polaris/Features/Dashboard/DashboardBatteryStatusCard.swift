import SwiftUI

/// Actual connected-device readout, independent of the not-yet-integrated native renderer.
struct DashboardBatteryStatusCard: View {
    @State private var sample: DashboardBatterySample?
    @Environment(\.activeMainTab) private var activeTab

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BentoIconBadge(symbol: "battery.75percent", accent: .amber)
                VStack(alignment: .leading, spacing: 3) {
                    Text("电量与电压").font(.headline)
                    Text(sample.map { label($0.source) } ?? "暂无新鲜设备数据")
                        .font(.footnote).foregroundStyle(BentoTokens.secondary)
                }
                Spacer()
            }
            HStack(spacing: 20) {
                metric("电量", sample?.socPercent, unit: "%", digits: 0)
                metric("电压", sample?.voltageV, unit: "V", digits: 1)
            }
            Divider()
            LabeledContent("电池端功率") {
                Text(sample?.normalizedPackPower(at: Date()).map { String(format: "%+.0f W", $0) } ?? "方向待确认 / 无数据")
                    .monospacedDigit()
            }.font(.subheadline)
            Text("放电为正、充电为负；电池端功率不等于电机输出或回收功率。协议口径待真机校验。")
                .font(.caption).foregroundStyle(BentoTokens.secondary)
        }
        .foregroundStyle(BentoTokens.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(BentoTokens.cardInset)
        .background(BentoTokens.surface, in: RoundedRectangle(cornerRadius: BentoTokens.cardRadius))
        .task(id: activeTab) {
            guard activeTab == .mirror else { sample = nil; return }
            while !Task.isCancelled {
                sample = DashboardTelemetryAdapter.battery()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func metric(_ title: String, _ value: Double?, unit: String, digits: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(BentoTokens.secondary)
            Text(value.map { String(format: "%.*f", digits, $0) + " " + unit } ?? "—")
                .font(.title3.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ source: DashboardBatterySample.Source) -> String {
        switch source {
        case .bms: return "蓝牙 BMS"
        case .blueBabe: return "蓝宝计量"
        case .zx: return "ZX 计量"
        case .dl: return "电岭计量"
        case .luXing: return "陆行计量"
        case .suniu: return "速牛计量"
        case .nativeBMS: return "兼容协议电量来源"
        case .xiaoha: return "小哈换电"
        }
    }
}
