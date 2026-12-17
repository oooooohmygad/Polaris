import SwiftUI

/// 车辆切换：型号 + 共享标记，不展示车架号/锁态
struct VehiclePickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetShell(
            title: "切换车辆",
            subtitle: "共 \(model.vehicles.count) 台",
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(model.vehicles) { vehicle in
                        row(vehicle)
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
        }
        .sheetChrome(detents: [.medium, .large])
    }

    private func row(_ vehicle: Vehicle) -> some View {
        let selected = model.selectedVehicle?.vinNo == vehicle.vinNo

        return Button {
            withAnimation(Motion.gated(Motion.spring)) {
                model.selectedVin = vehicle.vinNo
            }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                thumb(vehicle)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(vehicle.name)
                            .scaledFont(16, weight: .semibold)
                            .foregroundStyle(Theme.label)
                            .fixedSize(horizontal: false, vertical: true)
                        if vehicle.isShared {
                            Text("共享")
                                .scaledFont(11, weight: .bold)
                                .foregroundStyle(AppleProColors.warning)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(AppleProColors.warning.opacity(0.12)))
                        }
                    }

                    if let modelName = vehicle.modelName, !modelName.isEmpty {
                        Text(modelName)
                            .scaledFont(12, weight: .medium)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(vehicle.isCarMaster ? "我的车辆" : "共享车辆")
                            .scaledFont(12, weight: .medium)
                            .foregroundStyle(Theme.secondary)
                    }

                    if vehicle.isShared, let nick = vehicle.shareNickName, !nick.isEmpty {
                        Text("来自 \(nick)")
                            .scaledFont(11)
                            .foregroundStyle(Theme.tertiary)
                    }
                }

                Spacer(minLength: 0)

                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(selected ? Theme.brand : Theme.tertiary.opacity(0.55))
            }
            .padding(12)
            .appleProCardSurface(tint: selected ? AppleProColors.selectionFill : Theme.surface, radius: 16)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Theme.brand.opacity(0.35) : Theme.separator.opacity(0.4), lineWidth: 0.8)
            )
        }
        .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))
        .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }

    private func thumb(_ vehicle: Vehicle) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.surfaceAlt)
            if let url = vehicle.imageURL {
                CachedRemoteImage(url: url, contentMode: .fit)
                    .padding(4)
            } else {
                placeholder
            }
        }
        .frame(width: 64, height: 52)
    }

    private var placeholder: some View {
        Image(systemName: "bolt.car")
            .font(.system(size: 22, weight: .regular))
            .foregroundStyle(Theme.tertiary)
    }
}
