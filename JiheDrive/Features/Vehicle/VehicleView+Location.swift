import SwiftUI

/// VehicleView 的位置 / 骑行拆分：地图定位卡、骑行统计卡、寻车导航与格式化工具。
/// 仅本文件使用，成员保持 private；跨文件共享状态在主文件声明（internal）。
extension VehicleView {

    // MARK: - 位置 / 骑行

    func placeShortcuts() -> some View {
        HStack(spacing: 10) {
            Button {
                showShare = true
            } label: {
                entryButton(
                    icon: "person.2.fill",
                    title: "车辆分享",
                    subtitle: "临时分享/永久分享",
                    tint: Color(hex: 0x3D7EFF)
                )
            }
            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))

            Button {
                selectMainTab(.mirror)
                CarPlayLaunch.start()
            } label: {
                entryButton(
                    icon: "airplayvideo",
                    title: "CarPlay",
                    subtitle: "启动投屏",
                    tint: Color(hex: 0x0A84FF)
                )
            }
            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
        }
    }

    private func entryButton(icon: String, title: String, subtitle: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background {
                    Circle().fill(
                        LinearGradient(
                            colors: [tint.opacity(0.82), tint],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .shadow(color: tint.opacity(0.28), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text(subtitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 64)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.separator.opacity(0.45), lineWidth: 0.5)
        }
        .shadow(color: Theme.cardShadow, radius: 10, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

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
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x00B6FF))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.88)))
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
                                        .font(.system(size: 10, weight: .semibold))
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
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("车辆位置")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 0)
                    Button {
                        showFindNav = true
                    } label: {
                        Text("导航")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                    }
                    .buttonStyle(.plain)
                    .disabled(hideLocation || vehicle.coordinate == nil)
                }
                Text(hideLocation ? "位置已隐藏" : locationLabel(vehicle))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !hideLocation, !locationTimeLabel(vehicle).isEmpty {
                    Text(locationTimeLabel(vehicle))
                        .font(.system(size: 9.5, weight: .medium))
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
                withAnimation(Motion.quick) { hideLocation.toggle() }
            } label: {
                Image(systemName: hideLocation ? "eye.slash" : "eye")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(hideLocation ? Theme.orange : Theme.label)
                    .frame(width: 26, height: 26)
                    // 深色模式下白色圆压在深色地图上看不清图标：跟随系统切换底色
                    .background(Circle().fill(Color(uiColor: UIColor { traits in
                        traits.userInterfaceStyle == .dark
                            ? UIColor(white: 0.12, alpha: 0.78)
                            : UIColor(white: 1.0, alpha: 0.78)
                    })))
                    .shadow(color: Color.black.opacity(0.10), radius: 5, y: 1)
            }
            .buttonStyle(PressableStyle(scale: 0.88, brightness: 0))
            .padding(.top, 8)
            .padding(.trailing, 8)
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
                    .font(.system(size: 13, weight: .heavy))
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
                        .font(.system(size: 17, weight: .heavy, design: .rounded))
                        .foregroundStyle(Theme.label)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(unit)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.label)
                }
                Text(label)
                    .font(.system(size: 9.5))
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
                    .font(.system(size: 12.5, weight: .heavy, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(unit)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(Theme.secondary)
            }
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func mapBody(_ vehicle: Vehicle) -> some View {
        if showMap {
            Rectangle().fill(Theme.surfaceAlt)
        } else if let coordinate = vehicle.coordinate {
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
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.tertiary)
                }
            }
        }
    }

    var sharedHint: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("共享车辆")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.label)
                Text("仪表壁纸与车辆设置仅车主可用")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.orange.opacity(0.08))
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
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 0)
                    Text("全部")
                        .font(.system(size: 12, weight: .medium))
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
                            value: formatMonthDuration(),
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
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let unit {
                    Text(unit)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 位置 / 骑行工具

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

    /// 本月时长：服务端 ridingTimeMonthUnitMinute 是裸分钟数字符串（如 "853"），
    /// 直接显示格式不对——解析成分钟走统一的 durationText（与今日时长/骑行页同款 14h13min）；
    /// 不是纯数字（服务端哪天改了文案格式）就原样显示
    private func formatMonthDuration() -> String {
        guard let raw = model.selectedVehicle?.monthRideMinutes, !raw.isEmpty, raw != "—" else {
            return formatTodayDuration()
        }
        if let minutes = Int(raw) {
            return RideTrackService.durationText(minutes)
        }
        return raw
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

private struct CarShareUser: Identifiable {
    let id: String
    let name: String
    let phone: String
    /// 临时分享时长，单位小时。长期为 0
    let hours: Int
    /// true 走临时共享，结束用 PUT tempShare
    let temporary: Bool
    let avatar: String
    /// 分享记录 id，改权限时原样带回
    let recordId: String
    /// 取消永久分享用的 sharedUserId
    let shareUserId: String
    let allowLocation: Bool
    let allowRide: Bool
    let scalingRatio: Double

    var detail: String {
        if temporary {
            return ShareTimeOption.label(for: hours)
        }
        let location = allowLocation ? "定位已开启" : "定位已关闭"
        let ride = allowRide ? "骑行记录已开启" : "骑行记录已关闭"
        return "\(location) · \(ride)"
    }
}

private struct ShareTimeOption: Identifiable, Hashable {
    let id: String
    let label: String
    /// 提交给 tempShare 的小时数
    let hours: Int

    static let fallback = [
        ShareTimeOption(id: "6", label: "6 小时", hours: 6),
        ShareTimeOption(id: "24", label: "1 天", hours: 24),
        ShareTimeOption(id: "168", label: "7 天", hours: 168)
    ]

    static func label(for hours: Int) -> String {
        guard hours > 0 else { return "到时自动结束" }
        if hours < 24 { return "\(hours) 小时" }
        if hours.isMultiple(of: 24) {
            let days = hours / 24
            return days == 1 ? "1 天" : "\(days) 天"
        }
        return "\(hours) 小时"
    }
}

/// 共享这台车的用户。列表进永久 / 临时添加页，永久页对齐官方：车图、手机号、权限。
struct CarShareSheet: View {
    let vin: String
    var imageURL: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var users: [CarShareUser] = []
    @State private var loading = true
    @State private var error: String?
    @State private var options: [ShareTimeOption] = ShareTimeOption.fallback
    @State private var editing: CarShareUser?
    @State private var cancelling: CarShareUser?

    private let shareLimit = 3

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        shareLink(temporary: false, title: "永久分享", tint: Theme.brand)
                        shareLink(temporary: true, title: "临时分享", tint: Theme.orange)
                    }
                    if let error {
                        SoftBanner(text: error, icon: "exclamationmark.triangle.fill", tone: Theme.orange)
                    }
                    if loading && users.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 28)
                    } else if users.isEmpty {
                        Text("还没有可取消的共享")
                            .font(Theme.footnote)
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 20)
                    } else {
                        userList
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.groupedBackground)
            .safeAreaInset(edge: .top, spacing: 0) {
                ShareChrome(title: "车辆分享") { dismiss() }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Bool.self) { temporary in
                ShareComposePage(
                    vin: vin,
                    imageURL: imageURL,
                    temporary: temporary,
                    options: options,
                    existing: nil
                ) {
                    await reload()
                }
            }
            .sheet(item: $editing) { user in
                ShareComposePage(
                    vin: vin,
                    imageURL: imageURL,
                    temporary: user.temporary,
                    options: options,
                    existing: user
                ) {
                    await reload()
                }
                .sheetChrome()
            }
            .confirmationDialog(
                "取消分享",
                isPresented: Binding(
                    get: { cancelling != nil },
                    set: { if !$0 { cancelling = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("取消分享", role: .destructive) {
                    guard let user = cancelling else { return }
                    cancelling = nil
                    Task { await remove(user) }
                }
                Button("保留", role: .cancel) { cancelling = nil }
            } message: {
                Text(cancelling.map { "不再把这台车分享给 \($0.phone)" } ?? "")
            }
        }
        .sheetChrome()
        .task { await reload() }
    }

    private func count(temporary: Bool) -> Int {
        users.filter { $0.temporary == temporary }.count
    }

    private func canAdd(_ temporary: Bool) -> Bool {
        !loading && count(temporary: temporary) < shareLimit
    }

    @ViewBuilder
    private func shareLink(temporary: Bool, title: String, tint: Color) -> some View {
        let used = count(temporary: temporary)
        let entry = shareEntry(
            title: title,
            subtitle: used >= shareLimit ? "已满 \(shareLimit) 人" : "\(used)/\(shareLimit)",
            tint: used >= shareLimit ? Theme.secondary : tint
        )
        if canAdd(temporary) {
            NavigationLink(value: temporary) { entry }
                .buttonStyle(.plain)
        } else {
            Button {
                error = "\(title)最多 \(shareLimit) 人，取消一位后再添加"
            } label: {
                entry
            }
            .buttonStyle(.plain)
            .disabled(loading)
        }
    }

    private func shareEntry(title: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.label)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Circle()
                .fill(tint.opacity(0.14))
                .frame(width: 8, height: 8)
                .padding(12)
        }
    }

    private var userList: some View {
        let permanent = users.filter { !$0.temporary }
        let temporary = users.filter(\.temporary)
        return VStack(alignment: .leading, spacing: 14) {
            if !permanent.isEmpty {
                shareSection("永久分享", rows: permanent, limit: shareLimit)
            }
            if !temporary.isEmpty {
                shareSection("临时分享", rows: temporary, limit: shareLimit)
            }
        }
    }

    private func shareSubtitle(_ user: CarShareUser) -> String {
        if user.temporary {
            return user.name == "共享用户" ? user.detail : "\(user.phone) · \(user.detail)"
        }
        return user.name == "共享用户" ? user.detail : user.phone
    }

    private func shareSection(_ title: String, rows: [CarShareUser], limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title) \(rows.count)/\(limit)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(rows) { user in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            shareAvatar(user)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.name == "共享用户" ? user.phone : user.name)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Theme.label)
                                Text(shareSubtitle(user))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 8) {
                            Button { editing = user } label: {
                                Text(user.temporary ? "修改时长" : "修改权限")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.brand)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(Theme.brand.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            Button { cancelling = user } label: {
                                Text("取消分享")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.red)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 36)
                                    .background(Theme.red.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    HairLine(inset: 16)
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func shareAvatar(_ user: CarShareUser) -> some View {
        Group {
            if let url = URL(string: user.avatar), !user.avatar.isEmpty {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        shareAvatarPlaceholder
                    }
                }
            } else {
                shareAvatarPlaceholder
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
    }

    private var shareAvatarPlaceholder: some View {
        Image(systemName: "person.fill")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Theme.secondary)
            .frame(width: 40, height: 40)
            .background(Theme.surfaceAlt, in: Circle())
    }

    private func reload() async {
        loading = true
        error = nil
        defer { loading = false }
        let encoded = vin.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? vin
        do {
            let res = try await ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/carShare/\(encoded)",
                query: ["vinNo": vin]
            )
            let code = ZeehoClient.codeString(res["code"])
            guard code.isEmpty || code == "10000" else {
                error = ZeehoClient.errorText(res) ?? "共享用户加载失败"
                return
            }
            let steady = Self.parse(res["data"], temporary: false)
            async let tempTask = ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/vehicle/tempShare/list",
                query: ["vinNo": vin]
            )
            async let optTask = ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/vehicle/tempShare/timeOpts",
                query: ["vinNo": vin]
            )
            let tempRes = try? await tempTask
            let optRes = try? await optTask
            let timed = Self.parse(tempRes?["data"], temporary: true)
            users = steady + timed
            if let optRes, ZeehoClient.codeString(optRes["code"]).isEmpty || ZeehoClient.codeString(optRes["code"]) == "10000" {
                let parsed = Self.timeOptions(optRes["data"])
                if !parsed.isEmpty {
                    options = parsed
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove(_ user: CarShareUser) async {
        let res: [String: Any]?
        if user.temporary {
            let body: [String: Any] = [
                "fullName": user.name == "共享用户" ? "" : user.name,
                "id": user.id,
                "phone": user.phone,
                "shareHours": user.hours,
                "vinNo": vin,
                "status": "0"
            ]
            res = try? await ZeehoClient.shared.put(
                "/v1.0/app/cfmotoserverapp/vehicle/tempShare",
                body: body
            )
        } else {
            let encoded = vin.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? vin
            let sharedUserId = user.shareUserId.isEmpty ? user.id : user.shareUserId
            res = try? await ZeehoClient.shared.delete(
                "/v1.0/app/cfmotoserverapp/carShare/\(encoded)",
                query: ["sharePhone": user.phone, "sharedUserId": sharedUserId]
            )
        }
        let code = ZeehoClient.codeString(res?["code"])
        guard code.isEmpty || code == "10000" else {
            error = ZeehoClient.errorText(res ?? [:]) ?? "移除失败"
            return
        }
        users.removeAll { $0.id == user.id && $0.temporary == user.temporary }
    }

    private static func parse(_ data: Any?, temporary: Bool) -> [CarShareUser] {
        var seen = Set<String>()
        return rows(from: data).compactMap { raw in
            let row = flattened(raw)
            let phone = mobile(in: row)
            let avatar = text(row, ["userAvatar", "avatar", "headImg", "headImage", "avatarUrl", "photo"])
            let named = text(row, ["fullName", "shareName", "shareUserNickName", "nickName", "nickname", "userName", "realName"])
            let loose = text(row, ["name"])
            let candidate = !named.isEmpty ? named : loose
            let name = Self.isPersonName(candidate) ? candidate : ""
            guard !phone.isEmpty else { return nil }
            let hours = Int(text(row, ["shareHours", "shareTime", "hours"])) ?? 0
            let recordId = text(row, ["id", "shareId", "tempShareId"])
            let shareUserId = text(row, ["shareUserId", "sharedUserId", "userId"])
            let identity = temporary
                ? (recordId.isEmpty ? phone : recordId)
                : (shareUserId.isEmpty ? (recordId.isEmpty ? phone : recordId) : shareUserId)
            guard identity != "0", seen.insert(identity).inserted else { return nil }
            let scale = Double(text(row, ["scalingRatio"])) ?? 15
            return CarShareUser(
                id: identity,
                name: name.isEmpty ? "共享用户" : name,
                phone: phone,
                hours: hours,
                temporary: temporary,
                avatar: avatar,
                recordId: recordId,
                shareUserId: shareUserId,
                allowLocation: flag(row, ["positioning", "addrPosition", "positionStatus"]),
                allowRide: flag(row, ["rideHistory", "rideInfoStatus"]),
                scalingRatio: scale > 0 ? scale : 15
            )
        }
    }

    /// 列表可能包在 list / shareUserList 里，也可能就是一条带手机号的对象。
    private static func rows(from data: Any?) -> [[String: Any]] {
        if let list = data as? [[String: Any]] { return list }
        if let list = data as? [Any] { return list.compactMap { $0 as? [String: Any] } }
        guard let map = data as? [String: Any] else { return [] }
        let keys = [
            "list", "records", "shareList", "userList", "shareUserList", "shareUserVOList",
            "tempShareList", "voList", "rows", "users", "data"
        ]
        for key in keys {
            let nested = rows(from: map[key])
            if !nested.isEmpty { return nested }
        }
        if map["sharePhone"] != nil || map["sharedUserId"] != nil || map["shareUserId"] != nil {
            return [map]
        }
        return []
    }

    private static func flattened(_ row: [String: Any]) -> [String: Any] {
        var merged = row
        for key in ["user", "shareUser", "userInfo", "userVO"] {
            guard let nested = row[key] as? [String: Any] else { continue }
            for (field, value) in nested where merged[field] == nil {
                merged[field] = value
            }
        }
        return merged
    }

    /// timeOpts 的 data 可能是对象数组，也可能是小时数数组。只保留接口给出的档位。
    private static func timeOptions(_ data: Any?) -> [ShareTimeOption] {
        var seen = Set<Int>()
        return timeRows(data).compactMap { item in
            let hours: Int
            let label: String
            if let row = item as? [String: Any] {
                let hourText = text(row, ["shareHours", "hours", "hour", "shareTime", "time", "value", "dictValue", "itemValue"])
                hours = Int(Double(hourText) ?? -1)
                label = text(row, [
                    "label", "name", "desc", "title", "text", "dictLabel",
                    "shareTimeName", "timeName", "hourName", "remark"
                ])
            } else {
                hours = Int(Double(string(item)) ?? -1)
                label = ""
            }
            guard hours > 0, seen.insert(hours).inserted else { return nil }
            let id = "\(hours)"
            return ShareTimeOption(
                id: id,
                label: label.isEmpty ? ShareTimeOption.label(for: hours) : label,
                hours: hours
            )
        }
    }

    private static func timeRows(_ data: Any?) -> [Any] {
        if let list = data as? [Any] { return list }
        guard let map = data as? [String: Any] else { return [] }
        for key in ["list", "options", "timeOpts", "timeList", "opts", "records", "rows", "data", "shareTimeList"] {
            let nested = timeRows(map[key])
            if !nested.isEmpty { return nested }
        }
        return [map]
    }

    /// 只认分享对象自己的手机号，不从别的字段里捞一串数字。
    private static func mobile(in row: [String: Any]) -> String {
        let keyed = text(row, ["sharePhone", "phone", "mobile", "mobilePhone"])
        return phoneDigits(keyed) ?? ""
    }

    private static func phoneDigits(_ raw: String) -> String? {
        let digits = raw.filter(\.isNumber)
        guard digits.count == 11, digits.hasPrefix("1") else { return nil }
        return digits
    }

    private static func flag(_ row: [String: Any], _ keys: [String]) -> Bool {
        let value = text(row, keys).lowercased()
        return value == "1" || value == "true"
    }

    private static func isPersonName(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.allSatisfy(\.isNumber) else { return false }
        if value.contains("小时") || value.contains("分钟") || value == "天" { return false }
        return true
    }

    private static func string(_ raw: Any) -> String {
        if raw is NSNull { return "" }
        return "\(raw)".trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func text(_ json: [String: Any], _ keys: [String]) -> String {
        for key in keys {
            guard let raw = json[key], !(raw is NSNull) else { continue }
            let value = "\(raw)".trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, value != "<null>" { return value }
        }
        return ""
    }
}

/// 列表和添加页共用同一高度的顶栏，返回时内容不再上下跳。
private struct ShareChrome: View {
    let title: String
    let back: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.label)
            HStack {
                Button(action: back) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.label)
                        .frame(width: 36, height: 36)
                        .background(Theme.surface, in: Circle())
                }
                .buttonStyle(.plain)
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(Theme.groupedBackground)
    }
}

/// 官方添加页：车图、手机号、权限设置。临时分享在手机号下多一段时长。
private struct ShareComposePage: View {
    let vin: String
    var imageURL: URL?
    let temporary: Bool
    let options: [ShareTimeOption]
    let existing: CarShareUser?
    let onAdded: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var phone: String
    @State private var allowLocation: Bool
    @State private var allowRide: Bool
    @State private var selectedTime: String
    @State private var adding = false
    @State private var error: String?

    init(
        vin: String,
        imageURL: URL?,
        temporary: Bool,
        options: [ShareTimeOption],
        existing: CarShareUser?,
        onAdded: @escaping () async -> Void
    ) {
        self.vin = vin
        self.imageURL = imageURL
        self.temporary = temporary
        self.options = options
        self.existing = existing
        self.onAdded = onAdded
        _phone = State(initialValue: existing?.phone ?? "")
        _allowLocation = State(initialValue: existing?.allowLocation ?? true)
        _allowRide = State(initialValue: existing?.allowRide ?? false)
        let matched = existing.flatMap { user in options.first { $0.hours == user.hours }?.id }
        _selectedTime = State(initialValue: matched ?? options.first { $0.hours == 24 }?.id ?? options.first?.id ?? "24")
    }

    private var editing: Bool { existing != nil }

    private var pageTitle: String {
        if editing { return temporary ? "修改时长" : "修改权限" }
        return temporary ? "临时分享" : "永久分享"
    }

    private var ready: Bool {
        phone.trimmingCharacters(in: .whitespaces).count >= 11 && !adding
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    vehiclePhoto
                    phoneField
                        .padding(.top, 8)
                    if temporary {
                        durationRow
                            .padding(.top, 16)
                    }
                    if !(temporary && editing) {
                        Text("权限设置")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.secondary)
                            .padding(.top, 22)
                            .padding(.bottom, 8)
                        permissionCard
                        Text("温馨提示：被分享者的感应解锁功能会根据车主设置而变化，当车主开启感应解锁 2.0 时，被分享者需进行配对后才能使用")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.tertiary)
                            .lineSpacing(3)
                            .padding(.top, 14)
                    }
                    if let error {
                        SoftBanner(text: error, icon: "exclamationmark.triangle.fill", tone: Theme.orange)
                            .padding(.top, 12)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            confirmButton
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .background(Theme.groupedBackground)
        .safeAreaInset(edge: .top, spacing: 0) {
            ShareChrome(title: pageTitle) { dismiss() }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var vehiclePhoto: some View {
        Group {
            if let imageURL {
                AsyncImage(url: imageURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else {
                        photoPlaceholder
                    }
                }
            } else {
                photoPlaceholder
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 176)
        .padding(.vertical, 8)
    }

    private var photoPlaceholder: some View {
        Image(systemName: "bicycle")
            .font(.system(size: 48, weight: .light))
            .foregroundStyle(Theme.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var phoneField: some View {
        HStack(spacing: 8) {
            TextField("请输入手机号", text: $phone)
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber)
                .disabled(editing)
                .font(.system(size: 16))
            Image(systemName: "person")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var durationChoices: [ShareTimeOption] {
        options.isEmpty ? ShareTimeOption.fallback : options
    }

    private var selectedHours: Int {
        durationChoices.first { $0.id == selectedTime }?.hours
            ?? Int(selectedTime)
            ?? existing?.hours
            ?? 24
    }

    private var durationRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("分享时长")
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondary)
            Picker("分享时长", selection: $selectedTime) {
                ForEach(durationChoices) { option in
                    Text(option.label)
                        .font(.system(size: 20, weight: .semibold))
                        .tag(option.id)
                }
            }
            .pickerStyle(.wheel)
            .frame(height: 168)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var permissionCard: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $allowLocation) {
                Text("查看车辆定位")
                    .font(.system(size: 16, weight: .semibold))
            }
            .tint(Color(hex: 0x34C759))
            .padding(.horizontal, 16)
            .frame(height: 54)
            HairLine(inset: 16)
            Toggle(isOn: $allowRide) {
                Text("查看骑行记录")
                    .font(.system(size: 16, weight: .semibold))
            }
            .tint(Color(hex: 0x34C759))
            .padding(.horizontal, 16)
            .frame(height: 54)
            HairLine(inset: 16)
            statusRow("感应解锁")
            HairLine(inset: 16)
            statusRow("远程开关锁")
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func statusRow(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.label)
            Spacer()
            Text("已开启")
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    private var confirmButton: some View {
        Button {
            Task { await add() }
        } label: {
            Text(adding ? "正在保存" : (editing ? "保存" : "确认添加"))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(
                    Capsule().fill(ready ? Color(hex: 0x3A3A3C) : Color(hex: 0xC7C7CC))
                )
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
        .disabled(!ready)
    }

    private func add() async {
        let number = phone.trimmingCharacters(in: .whitespaces)
        guard number.count >= 11 else { return }
        adding = true
        defer { adding = false }
        let path: String
        let body: [String: Any]
        if temporary {
            path = "/v1.0/app/cfmotoserverapp/vehicle/tempShare"
            let keptName = existing?.name == "共享用户" ? "" : (existing?.name ?? "")
            var payload: [String: Any] = [
                "fullName": keptName,
                "phone": number,
                "shareHours": selectedHours,
                "vinNo": vin
            ]
            if editing {
                let record = existing?.recordId ?? ""
                payload["id"] = record.isEmpty ? (existing?.id ?? "") : record
            }
            body = payload
        } else {
            // 永久分享走 carShare/notRegistered，定位和骑行记录是 positioning / rideHistory。
            path = "/v1.0/app/cfmotoserverapp/carShare/notRegistered"
            body = [
                "abnormalRideRule": "",
                "abnormalRideStatus": "0",
                "addrPosition": "",
                "allowUnregistered": true,
                "beforeSetUserFlag": "0",
                "carUserId": "",
                "eco": "",
                "endTime": "",
                "endTimestamp": "",
                "firstClaimType": "",
                "id": existing?.recordId ?? "",
                "isOrNotContinue": "0",
                "naturalMode": "",
                "nickName": "",
                "phone": "",
                "positioning": allowLocation ? "1" : "0",
                "qrCodeInfo": NSNull(),
                "radius": "",
                "recordExpireTime": "",
                "registerStatus": 1,
                "registered": NSNull(),
                "remainingTime": 0,
                "residualSeconds": 0,
                "rideHistory": allowRide ? "1" : "0",
                "rideRangeName": "",
                "rideRangeRule": "",
                "rideRangeStatus": "0",
                "rideTimeFrom": "",
                "rideTimeTo": "",
                "scalingRatio": existing?.scalingRatio ?? 15.0,
                "shareEndDate": "",
                "shareHours": 0,
                "shareMode": "",
                "shareName": "",
                "sharePhone": number,
                "shareStartDate": "",
                "shareType": "permanent",
                "shareUserId": "",
                "shareUserNickName": "",
                "sport": "",
                "status": 0,
                "useDays": 0,
                "userAvatar": "",
                "userName": "",
                "userPhone": "",
                "vehicleName": "",
                "vinNo": vin
            ]
        }
        do {
            let res = try await (temporary && editing
                ? ZeehoClient.shared.put(path, body: body)
                : ZeehoClient.shared.post(path, body: body))
            let code = ZeehoClient.codeString(res["code"])
            guard code.isEmpty || code == "10000" else {
                error = ZeehoClient.errorText(res) ?? (editing ? "保存失败" : "添加失败")
                return
            }
            await onAdded()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
