import SwiftUI

struct PolarisVehicleSettingsSectionHeader: View {
    let title: String

    /// 分组标题（带语义图标，比纯文字标题更有辨识度）
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: sectionIcon(title))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(BentoTokens.actionInk)
            Text(title)
                .scaledFont(13, weight: .bold)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private func sectionIcon(_ title: String) -> String {
        switch title {
        case "骑行": return "speedometer"
        case "解锁": return "lock.open.fill"
        case "快捷键": return "hand.tap.fill"
        case "安防": return "shield.lefthalf.filled"
        case "感应": return "dot.radiowaves.left.and.right"
        case "灯光": return "lightbulb.fill"
        case "仪表": return "gauge.high"
        case "音效": return "speaker.wave.2.fill"
        case "电池": return "battery.75percent"
        default: return "gearshape.fill"
        }
    }
}
