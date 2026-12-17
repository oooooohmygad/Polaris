import SwiftUI

/// VehicleView 的位置 / 骑行拆分：地图定位卡、骑行统计卡、寻车导航与格式化工具。
/// 仅本文件使用，成员保持 private；跨文件共享状态在主文件声明（internal）。
extension VehicleView {

    // MARK: - 位置 / 骑行

    func duoCards(_ vehicle: Vehicle) -> some View {
        HStack(alignment: .top, spacing: 9) {
            locationCard(vehicle)
            rideCard(vehicle)
        }
        .frame(height: 176)
    }

    private func locationCard(_ vehicle: Vehicle) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard !hideLocation else { return }
                showMap = true
            } label: {
                ZStack(alignment: .topLeading) {
                    mapBody(vehicle)
                    Text("高德地图")
                        .scaledFont(11, weight: .semibold)
                        .foregroundStyle(AppleProColors.action)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.surface.opacity(0.88)))
                        .padding(6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .contentShape(Rectangle())
                .overlay {
                    // 隐私遮挡层：磨砂盖板 + 提示，盖住地图细节
                    if hideLocation {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .overlay(
                                VStack(spacing: 4) {
                                    Image(systemName: "eye.slash")
                                        .font(.system(size: 15, weight: .semibold))
                                    Text("位置已隐藏")
                                        .scaledFont(10, weight: .semibold)
                                }
                                .foregroundStyle(Theme.secondary)
                            )
                            .allowsHitTesting(false)
                    }
                }
            }
            .buttonStyle(PressableStyle(scale: 1, brightness: 0))
            .disabled(hideLocation)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    Text("车辆位置")
                        .scaledFont(13, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 0)
                    Button {
                        navigate(vehicle)
                    } label: {
                        Text("导航")
                            .scaledFont(11, weight: .bold)
                            .foregroundStyle(vehicle.coordinate == nil || hideLocation ? Theme.tertiary : AppleProColors.action)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vehicle.coordinate == nil || hideLocation)
                }
                Text(hideLocation ? "位置已隐藏" : locationLabel(vehicle))
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !hideLocation, !locationTimeLabel(vehicle).isEmpty {
                    Text(locationTimeLabel(vehicle))
                        .scaledFont(9.5, weight: .medium)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.surface)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.separator.opacity(0.45), lineWidth: 0.5)
        }
        // 小眼睛挪到卡片右上角（地图区上方）：隐私遮挡开关
        .overlay(alignment: .topTrailing) {
            Button {
                withAnimation(Motion.gated(Motion.quick)) { hideLocation.toggle() }
            } label: {
                Image(systemName: hideLocation ? "eye.slash" : "eye")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(hideLocation ? AppleProColors.warning : Theme.secondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.72)))
                    .shadow(color: Color.black.opacity(0.10), radius: 5, y: 1)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.88, brightness: 0))
            .accessibilityLabel(hideLocation ? "显示位置" : "隐藏位置")
        }
        .shadow(color: Theme.cardShadow, radius: 12, x: 0, y: 4)
    }

    private func rideCard(_ vehicle: Vehicle) -> some View {
        Button {
            showReplay = true
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text("骑行记录")
                    .scaledFont(13, weight: .heavy)
                    .foregroundStyle(Theme.label)
                    .padding(.bottom, 12)

                if rideLoading && rideExtra == nil {
                    VStack(alignment: .leading, spacing: 10) {
                        SkeletonBar(width: 88, height: 18)
                        SkeletonBar(width: 72, height: 18)
                        Spacer(minLength: 0)
                        SkeletonBar(height: 28, radius: 8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    rideWaveRow(
                        value: formatRideKm(rideExtra?.lastKm),
                        unit: "km",
                        label: "最近骑行",
                        tint: Color(hex: 0xFF3B64),
                        phase: 0.4
                    )
                    .padding(.bottom, 8)

                    rideWaveRow(
                        value: formatRideMinutes(rideExtra?.lastMin),
                        unit: "min",
                        label: "时长",
                        tint: Color(hex: 0x0B84FF),
                        phase: 0.75
                    )

                    Spacer(minLength: 6)

                    HStack(spacing: 0) {
                        rideFoot(
                            value: formatRideKm(rideExtra?.todayKm),
                            unit: "km",
                            label: "今日里程"
                        )
                        rideFoot(
                            value: formatRideMinutes(rideExtra?.todayMin),
                            unit: "min",
                            label: "时长"
                        )
                        rideFoot(
                            value: formatSpeed(rideExtra?.todayMaxSpeed),
                            unit: "km/h",
                            label: "极速"
                        )
                    }
                    .padding(.top, 7)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(Theme.separator.opacity(0.7))
                            .frame(height: 0.6)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Theme.surface)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.45), lineWidth: 0.5)
            }
            .shadow(color: Theme.cardShadow, radius: 12, x: 0, y: 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
    }

    private func rideWaveRow(
        value: String,
        unit: String,
        label: String,
        tint: Color,
        phase: Double
    ) -> some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value)
                        .scaledFont(17, weight: .heavy, design: .rounded)
                        .foregroundStyle(Theme.label)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(unit)
                        .scaledFont(10, weight: .bold)
                        .foregroundStyle(Theme.label)
                }
                Text(label)
                    .scaledFont(9.5)
                    .foregroundStyle(Theme.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)

            RideWaveLine(tint: tint, phase: phase)
                .frame(height: 18)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }

    private func rideFoot(value: String, unit: String, label: String) -> some View {
        VStack(spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value)
                    .scaledFont(12.5, weight: .heavy, design: .rounded)
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(unit)
                    .scaledFont(8.5, weight: .bold)
                    .foregroundStyle(Theme.secondary)
            }
            Text(label)
                .scaledFont(9)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func mapBody(_ vehicle: Vehicle) -> some View {
        if let coordinate = vehicle.coordinate {
            VehicleMapView(
                coordinate: coordinate,
                interactive: false,
                vehicleImage: mapMarkerImage(vehicle),
                vehicleImageURL: vehicle.imageURL
            )
                .id(vehicle.vinNo)
                .allowsHitTesting(false)
        } else if model.detailLoading {
            // 详情接口还没回来：骨架占位，不闪"未上报位置"
            VStack(spacing: 8) {
                SkeletonBar(width: 84, height: 12)
                SkeletonBar(height: 10)
                SkeletonBar(width: 120, height: 10)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .background(
                LinearGradient(
                    colors: [Color(hex: 0xE8EEF5), Color(hex: 0xD5DFEA)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0xE8EEF5), Color(hex: 0xD5DFEA)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                VStack(spacing: 4) {
                    Image(systemName: "location.slash")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.tertiary)
                    Text("未上报位置")
                        .scaledFont(10)
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
    }

    var sharedHint: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(AppleProColors.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("共享车辆")
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Theme.label)
                Text("仪表壁纸与车辆设置仅车主可用")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(AppleProColors.warning.opacity(0.08))
        }
    }

    // MARK: - 我的骑行

    func ridingCard(_ vehicle: Vehicle) -> some View {
        Button {
            showReplay = true
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Image(systemName: "bicycle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                    Text("我的骑行")
                        .scaledFont(15, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 0)
                    Text("全部")
                        .scaledFont(12, weight: .medium)
                        .foregroundStyle(Theme.tertiary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.tertiary)
                }

                HStack(spacing: 0) {
                    if model.detailLoading, vehicle.monthMileage == nil, vehicle.totalMileKm == 0 {
                        // 详情没回来：三个指标先上骨架，不闪"—"
                        ForEach(0..<3, id: \.self) { index in
                            VStack(spacing: 8) {
                                SkeletonBar(width: 58, height: 18, radius: 6)
                                SkeletonBar(width: 44, height: 11, radius: 5)
                            }
                            .frame(maxWidth: .infinity)
                            if index < 2 {
                                Rectangle()
                                    .fill(Theme.separator)
                                    .frame(width: 0.5, height: 36)
                            }
                        }
                    } else {
                        ridingMetric(
                            value: vehicle.monthRideMinutes ?? formatTodayDuration(),
                            label: "本月时长"
                        )
                        Rectangle()
                            .fill(Theme.separator)
                            .frame(width: 0.5, height: 36)
                        ridingMetric(
                            value: vehicle.monthMileage ?? "—",
                            unit: "km",
                            label: "本月里程"
                        )
                        Rectangle()
                            .fill(Theme.separator)
                            .frame(width: 0.5, height: 36)
                        ridingMetric(
                            value: vehicle.totalMileKm > 0 ? String(format: "%.0f", vehicle.totalMileKm) : "—",
                            unit: "km",
                            label: "总里程"
                        )
                    }
                }
            }
            .padding(16)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.surface)
            }
            .shadow(color: Theme.cardShadow, radius: 14, x: 0, y: 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.985, brightness: 0))
    }

    private func ridingMetric(value: String, unit: String? = nil, label: String) -> some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .scaledFont(18, weight: .semibold, design: .rounded)
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let unit {
                    Text(unit)
                        .scaledFont(10, weight: .medium)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            Text(label)
                .scaledFont(11)
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 位置 / 骑行工具

    private func navigate(_ vehicle: Vehicle) {
        guard let coordinate = vehicle.coordinate else { return }
        NavigationLauncher.openBest(
            lat: coordinate.latitude,
            lon: coordinate.longitude,
            name: locationLabel(vehicle)
        )
    }

    func locationLabel(_ vehicle: Vehicle) -> String {
        guard vehicle.coordinate != nil else { return "暂无定位" }
        if let address = AmapGeocode.compact(resolvedAddress, limit: 12)
            ?? AmapGeocode.compact(vehicle.address, limit: 12) {
            return address
        }
        return "定位中…"
    }

    private func locationTimeLabel(_ vehicle: Vehicle) -> String {
        guard vehicle.coordinate != nil else { return "" }
        if let raw = vehicle.locationTime, !raw.isEmpty {
            return raw
        }
        return ""
    }

    func resolveAddressIfNeeded() async {
        guard let vehicle = model.selectedVehicle,
              let coord = vehicle.coordinate else {
            resolvedAddress = nil
            return
        }
        if let existing = AmapGeocode.readableAddress(vehicle.address) {
            resolvedAddress = existing
            return
        }
        if let cached = AmapGeocode.readableAddress(resolvedAddress),
           model.selectedVehicle?.vinNo == vehicle.vinNo {
            return
        }
        resolvedAddress = await AmapGeocode.reverse(
            longitude: coord.longitude,
            latitude: coord.latitude
        )
    }

    private func formatRideKm(_ km: Double?) -> String {
        guard let km, km > 0 else { return "—" }
        return km >= 100 ? String(format: "%.0f", km) : String(format: "%.1f", km)
    }

    private func formatRideMinutes(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "—" }
        return "\(minutes)"
    }

    private func formatSpeed(_ speed: Double?) -> String {
        guard let speed, speed > 0 else { return "—" }
        return String(format: "%.0f", speed)
    }

    private func formatTodayDuration() -> String {
        guard let minutes = rideExtra?.todayMin, minutes > 0 else { return "—" }
        return RideTrackService.durationText(minutes)
    }

}

/// 衰减波浪折线，对齐官方骑行卡红/蓝装饰曲线
private struct RideWaveLine: View {
    var tint: Color
    var phase: Double

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Path { path in
                let steps = 36
                guard size.width > 1, size.height > 1 else { return }
                var points: [CGPoint] = []
                points.reserveCapacity(steps + 1)
                for i in 0...steps {
                    let t = Double(i) / Double(steps)
                    let decay = exp(-t * 2.6)
                    let yNorm = 0.5 + 0.42 * decay * sin((t * 9.5 + phase * .pi * 2) * .pi)
                    let y = min(max(yNorm * size.height, 1), size.height - 1)
                    points.append(CGPoint(x: size.width * t, y: y))
                }
                guard let first = points.first else { return }
                path.move(to: first)
                for i in 1..<points.count {
                    let previous = points[i - 1]
                    let current = points[i]
                    let mid = CGPoint(
                        x: (previous.x + current.x) / 2,
                        y: (previous.y + current.y) / 2
                    )
                    path.addQuadCurve(to: mid, control: previous)
                }
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
        }
    }
}
