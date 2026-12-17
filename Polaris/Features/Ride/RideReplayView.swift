import Foundation
import MapKit
import SceneKit
import SwiftUI
import UIKit

/// 轨迹回放：默认以 3D 跟车视角打开，不自动播放。
struct RideReplayView: View {
    let vehicle: Vehicle
    let tracks: [RideTrack]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appearance: AppearanceStore

    @State private var progress: Double = 0
    @State private var playing = false
    @State private var rate: Double = 1
    @State private var follow = false
    /// 回放默认使用低亮的街区底图，可切换到日间。
    /// 3D 底图明暗。默认跟随「我的 → 外观」里的设置，
    /// 用户仍可在顶栏手动切换，切换后以手动选择为准。
    @State private var nightMode = false
    @State private var nightOverridden = false
    /// 3D 下临时切回全览看整段轨迹
    @State private var overview = false
    @State private var showFullMap = false
    @State private var prefer3D = true
    @State private var liveAddress: String?
    @State private var replayScene: SCNScene?
    @State private var replayGLB: URL?
    /// 只有仍在准备中才禁用播放：加载失败也允许播放，
    /// 否则 3D 模型出问题会把整条回放锁死，用户连 2D 路线都看不到。

    init(vehicle: Vehicle, track: RideTrack) {
        self.vehicle = vehicle
        self.tracks = [track]
        _replayGLB = State(initialValue: Self.cachedGLB(for: vehicle))
        self.track = track
        let breaks = Self.computeBreaks(from: [track])
        let breakSet = Set(breaks)
        let wallClock = ReplayClock.make(track)
        clock = ReplayClock.makeMotionTimeline(points: track.points, breaks: breakSet)
        coordinates = track.points.map { $0.mapCoordinate }
        speeds = Self.paddedSpeeds(track, wallClock: wallClock, breaks: breakSet)
        wallReal = Self.realTimes(track, wallClock: wallClock)
        startClockText = Self.wallText(track, clock, wallClock, wallReal, 0)
        endClockText = Self.wallText(track, clock, wallClock, wallReal, 1)
    }

    init(vehicle: Vehicle, tracks: [RideTrack]) {
        self.vehicle = vehicle
        self.tracks = tracks
        _replayGLB = State(initialValue: Self.cachedGLB(for: vehicle))
        let merged = RideTrack.merged(tracks)
        track = merged
        let breaks = Self.computeBreaks(from: tracks)
        let breakSet = Set(breaks)
        let wallClock = ReplayClock.make(merged)
        clock = ReplayClock.makeMotionTimeline(points: merged.points, breaks: breakSet)
        coordinates = merged.points.map { $0.mapCoordinate }
        speeds = Self.paddedSpeeds(merged, wallClock: wallClock, breaks: breakSet)
        wallReal = Self.realTimes(merged, wallClock: wallClock)
        startClockText = Self.wallText(merged, clock, wallClock, wallReal, 0)
        endClockText = Self.wallText(merged, clock, wallClock, wallReal, 1)
    }

    private static func cachedGLB(for vehicle: Vehicle) -> URL? {
        let selection = ReplayVehicleStore.selected(modelName: vehicle.modelName)
        if selection.localFile != nil || ReplayVehicleStore.prefersCatalog {
            return ReplayVehicleStore.cachedFile(for: selection)
        }
        if let file = GLBModelStore.cached(vin: vehicle.vinNo, remote: vehicle.model3DURL) { return file }
        guard vehicle.model3DURL == nil else { return nil }
        return ReplayVehicleStore.cachedFile(for: selection)
    }

    /// 合并后的轨迹与派生数据只算一次：回放播放时每帧刷新 body，
    /// 放在计算属性里会每帧重复 merge 全部轨迹点 + 重算时间轴，
    /// 长行程直接把主线程拖卡——回放页卡顿/卡死的主因
    private let track: RideTrack
    private let clock: (times: [TimeInterval], duration: TimeInterval)
    private let coordinates: [CLLocationCoordinate2D]
    private let speeds: [Double]
    /// realTimestamps 与点位等长且含有效时间戳时缓存为 Double 数组（否则 nil）
    private let wallReal: [Double]?
    private let startClockText: String
    private let endClockText: String

    /// 多段合并时的分段断点（points 下标），地图上段与段之间不连线。
    /// 顺序必须和 merged 内部的 startTime 升序一致。
    private var trackBreaks: [Int] {
        Self.computeBreaks(from: tracks)
    }

    private static func computeBreaks(from tracks: [RideTrack]) -> [Int] {
        let sorted = tracks.sorted { ($0.startTime ?? "") < ($1.startTime ?? "") }
        var acc = 0
        var result: [Int] = []
        for (index, _) in sorted.enumerated() where index > 0 {
            acc += sorted[index - 1].points.count
            result.append(acc)
        }
        return result
    }

    // MARK: - 数据

    /// 速度采样补齐到与轨迹点等长，保峰平滑并与云端极速对齐
    private static func paddedSpeeds(
        _ track: RideTrack,
        wallClock: (times: [TimeInterval], duration: TimeInterval),
        breaks: Set<Int>
    ) -> [Double] {
        ReplayClock.normalizedSpeeds(
            points: track.points,
            speeds: track.speedSamples,
            times: wallClock.times,
            breaks: breaks,
            peakSpeed: track.maxSpeed
        )
    }

    /// 每点对应的真实墙钟 epoch：优先用 realTimestamps，缺失时按墙钟时间轴重建，
    /// 保证等距重走时顶部/底部时刻依然精准还原真实骑行时刻。
    private static func realTimes(
        _ track: RideTrack,
        wallClock: (times: [TimeInterval], duration: TimeInterval)
    ) -> [Double]? {
        if track.realTimestamps.count == track.points.count,
           track.realTimestamps.contains(where: { $0 > 1_000_000_000 }) {
            return track.realTimestamps.map { Double($0) }
        }
        guard wallClock.times.count == track.points.count else { return nil }
        if let start = track.startedAt, start > 1_000_000_000 {
            return wallClock.times.map { start + $0 }
        }
        if let first = track.timestamps.first(where: { $0 > 1_000_000_000 }) {
            let origin = wallClock.times.first ?? 0
            return wallClock.times.map { first - origin + $0 }
        }
        return nil
    }

    /// 墙钟文本：在等距运动轴上按当前车模位置取样真实时刻，不再每帧重新 make
    private static func wallText(
        _ track: RideTrack,
        _ motionClock: (times: [TimeInterval], duration: TimeInterval),
        _ wallClock: (times: [TimeInterval], duration: TimeInterval)? = nil,
        _ real: [Double]?,
        _ ratio: Double
    ) -> String {
        let clamped = min(max(ratio, 0), 1)
        var epoch: TimeInterval?
        if let real {
            let sample = ReplayClock.sampleValue(real, times: motionClock.times, duration: motionClock.duration, progress: clamped)
            if sample > 1_000_000_000 { epoch = sample }
        }
        if let epoch {
            return clockFormatter.string(from: Date(timeIntervalSince1970: epoch))
        }
        let durationSec = wallClock?.duration ?? TimeInterval(max(track.durationMinutes, 1) * 60)
        let elapsed = durationSec * clamped
        if let start = track.startedAt, start > 1_000_000_000 {
            return clockFormatter.string(from: Date(timeIntervalSince1970: start + elapsed))
        }
        let total = Int(elapsed.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// 回放总时长：按等距运动轴总有效里程（米）换算为恒定巡航观感速度（约 55 m/s），
    /// 夹在 28s–240s 之间，无论 4G 点疏密如何，1x 车模在地图上始终匀速推进。
    private var playbackSeconds: Double {
        let totalMeters = max(clock.duration, 1)
        return min(240, max(28, totalMeters / 55.0))
    }

    private var currentSpeed: Double {
        ReplayClock.sampleValue(speeds, times: clock.times, duration: clock.duration, progress: progress)
    }

    private var maxSpeedValue: Double {
        max(track.maxSpeed ?? 0, speeds.max() ?? 0)
    }

    private var averageSpeed: Double {
        guard track.durationMinutes > 0 else { return 0 }
        return track.mileage / (Double(track.durationMinutes) / 60)
    }

    // MARK: - 页面

    var body: some View {
        fullMap
        .task(id: "\(playing)-\(rate)") {
            guard playing else { return }
            if progress >= 1 { progress = 0 }
            // SwiftUI 进度条与速度曲线只需 30Hz 刷新（大幅降低主线程 diff 压力），
            // 3D 车模与相机由 ReplayMap 内部 60fps CADisplayLink 按标称速度平滑插值。
            let base = progress
            let startedAt = CACurrentMediaTime()
            let perSecond = rate / playbackSeconds
            while playing && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000)
                if Task.isCancelled || !playing { break }
                let elapsed = CACurrentMediaTime() - startedAt
                let next = base + elapsed * perSecond
                if next >= 1 {
                    playing = false
                    progress = 0
                    break
                }
                progress = next
            }
        }
        .task(id: Int(progress * 8)) {
            await refreshLiveAddress()
        }
        .onChange(of: appearanceDark, initial: true) { _, dark in
            // 未手动切换过时，3D 底图跟随「我的 → 外观」设置
            if !nightOverridden {
                nightMode = dark
            }
        }
        .task {
            await loadReplayAssets()
        }
    }

    /// 3D 首先使用跟车视角，仍可切换到整条轨迹全览。
    private var cinematic: Bool { prefer3D }
    private var mapOnDark: Bool { appearance.resolvedScheme == .dark }
    /// 回放地图当前是否为深色底：3D 下由夜景开关决定，2D 跟随系统主题。
    /// 顶栏文字与图例按这个取值，不能只看系统深浅色。
    /// 底图明暗：3D 用夜景开关（默认跟随外观），2D 跟随外观解析值。
    private var mapIsDark: Bool { cinematic ? nightMode : mapOnDark }
    /// 外观设置解析出的实际深浅。
    private var appearanceDark: Bool { appearance.resolvedScheme == .dark }

    /// 回放 3D 车模固定使用随包 AE8。
    /// 包内文件必定可用，不再经过网络链路，也不会因为首页从未选择过车模而拿不到模型。
    /// 仅当 AE8 意外缺失时才回退到官方接口下发的模型。
    private func loadReplayAssets() async {
        if replayGLB == nil {
            if let bundled = ReplayVehicleStore.cachedFile(for: ReplayVehicleCatalog.replayModel) {
                replayGLB = bundled
                // 随包文件已经确定存在，无需等待 WebGL 上报就绪：
                // 车模是本地资源，渲染只是首帧时间，不应阻塞回放。
                return
            }
        }
        let vin = vehicle.vinNo
        if replayGLB == nil {
            replayGLB = Self.cachedGLB(for: vehicle)
        }
        if replayGLB == nil, let remote = vehicle.model3DURL, vehicle.isGLBModel {
            let file = try? await GLBModelStore.localFile(for: remote, vin: vin)
            guard !Task.isCancelled else { return }
            replayGLB = file
            // 文件落盘即可用；首帧渲染不应阻塞回放
        }
        if Task.isCancelled || replayGLB != nil { return }
        if replayScene == nil, let hit = ReplayMapModel.cached(vin: vin) {
            replayScene = hit
            return
        }
        if replayScene == nil, let cached = VehicleModelLoader.cachedScene(vin: vin) {
            replayScene = ReplayMapModel.prepared(from: cached, vin: vin)
            return
        }
        if replayScene == nil, let remote = vehicle.model3DURL, !vehicle.isGLBModel {
            var local = ResourceCache.existingFile(for: remote, folder: "models")
            if local == nil {
                local = await ResourceCache.file(for: remote, folder: "models")
            }
            guard !Task.isCancelled else { return }
            if let local, let scene = ReplayMapModel.scene(from: local, vin: vin) {
                replayScene = scene
                return
            }
        }
        guard !Task.isCancelled else { return }
    }

    private var traveledKm: Double {
        max(0, track.mileage * min(max(progress, 0), 1))
    }

    private var startPlace: String {
        AmapGeocode.placeDetail(track.startAddress)
            ?? track.startAddress
            ?? "起点"
    }

    private var endPlace: String {
        AmapGeocode.placeDetail(track.endAddress)
            ?? track.endAddress
            ?? "终点"
    }

    private func refreshLiveAddress() async {
        let sample = ReplayClock.interpolate(
            points: track.points,
            speeds: speeds,
            times: clock.times,
            duration: clock.duration,
            progress: progress,
            breaks: Set(trackBreaks)
        )
        if let text = await AmapGeocode.reverse(
            longitude: sample.point.longitude,
            latitude: sample.point.latitude
        ) {
            liveAddress = text
        }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.label)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Theme.surface))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
            .accessibilityLabel("返回")

            VStack(alignment: .leading, spacing: 2) {
                Text("轨迹回放")
                    .scaledFont(20, weight: .semibold)
                    .foregroundStyle(Theme.label)
                Text(subtitle)
                    .scaledFont(12.5)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Button {
                showFullMap = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Theme.surface))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
            .accessibilityLabel("全屏")
        }
    }

    private var subtitle: String {
        let time = track.startTime ?? "未记录时间"
        if tracks.count > 1 {
            return "\(tracks.count) 段 · \(time)"
        }
        return time
    }

    // MARK: - 路线卡

    private var routeCard: some View {
        ZStack {
            ReplayMap(
                points: coordinates,
                speeds: speeds,
                times: clock.times,
                duration: clock.duration,
                progress: progress,
                follow: false,
                breaks: trackBreaks
            )
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    Button {
                        if progress >= 1 { progress = 0 }
                        playing.toggle()
                    } label: {
                        chip(text: playing ? "暂停" : "回放", icon: playing ? "pause.fill" : "play.fill", tint: .white)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                    Button {
                        showFullMap = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(DomainColor.c2563EB)
                            .frame(width: 36, height: 36)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
                            .shadow(color: Color.black.opacity(0.12), radius: 6, y: 2)
                    }
                    .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                    .accessibilityLabel("全屏")
                }

                Spacer(minLength: 0)

                HStack(alignment: .bottom) {
                    chip(text: String(format: "%.1f km", track.mileage), icon: "point.topleft.down.curvedto.point.bottomright.up", tint: .white)
                    Spacer(minLength: 0)
                    TrackSpeedLegend(compact: true)
                }
            }
            .padding(12)
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
        )
        .shadow(color: Theme.cardShadow, radius: 20, x: 0, y: 6)
    }

    private func chip(text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .scaledFont(11, weight: .medium)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.48)))
    }

    // MARK: - 指标

    private var metricsCard: some View {
        AppleCard(padding: 14) {
            VStack(spacing: 12) {
                HStack(spacing: 0) {
                    metric("里程", String(format: "%.1f", track.mileage), "km")
                    metricDivider
                    metric("时长", "\(track.durationMinutes)", "分钟")
                    metricDivider
                    metric("最高", String(format: "%.0f", maxSpeedValue), "km/h")
                }
                HairLine()
                HStack(spacing: 0) {
                    metric("均速", String(format: "%.0f", averageSpeed), "km/h")
                    metricDivider
                    metric("当前", String(format: "%.0f", currentSpeed), "km/h")
                    metricDivider
                    metric("轨迹点", "\(track.points.count)", "个")
                }
            }
        }
    }

    private func metric(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .scaledFont(11.5)
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .scaledFont(21, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(unit)
                    .scaledFont(11)
                    .foregroundStyle(Theme.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var metricDivider: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(width: 0.5, height: 26)
    }

    // MARK: - 速度曲线

    private var speedCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("速度曲线")
                        .font(Theme.headline)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 0)
                    Text(speeds.count > 1 ? String(format: "峰值 %.0f km/h", maxSpeedValue) : "无速度采样")
                        .scaledFont(11.5)
                        .foregroundStyle(Theme.secondary)
                }

                if speeds.count > 1 {
                    SpeedCurve(
                        speeds: speeds,
                        times: clock.times,
                        duration: clock.duration,
                        progress: progress,
                        tint: Theme.brand
                    ) { value in
                        playing = false
                        progress = min(max(value, 0), 1)
                    }
                } else {
                    Text("这段轨迹没有速度采样，只能看路线")
                        .font(Theme.footnote)
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 96)
                }

                HStack(spacing: 0) {
                    Text(timeText(0))
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    Text("拖动曲线可定位")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                    Spacer(minLength: 0)
                    Text(timeText(1))
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: - 起终点

    private var placeCard: some View {
        AppleCard(padding: 14) {
            VStack(spacing: 10) {
                placeRow(
                    icon: "location.fill",
                    tint: Theme.green,
                    title: "起点",
                    value: AmapGeocode.placeDetail(track.startAddress)
                        ?? track.startAddress
                        ?? "未记录地址"
                )
                HairLine()
                placeRow(
                    icon: "flag.checkered",
                    tint: Theme.orange,
                    title: "终点",
                    value: AmapGeocode.placeDetail(track.endAddress)
                        ?? track.endAddress
                        ?? "未记录地址"
                )
                HairLine()
                placeRow(
                    icon: "clock",
                    tint: Theme.secondary,
                    title: "出发",
                    value: track.startTime ?? "未记录时间"
                )
            }
        }
    }

    private func placeRow(icon: String, tint: Color, title: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18)
            Text(title)
                .scaledFont(13)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 12)
            Text(value)
                .scaledFont(13, weight: .medium)
                .foregroundStyle(Theme.label)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footnote: some View {
        Text("轨迹点由车机通过 4G 上报，约 10 秒一个点，所以路线会有折角；速度与里程按轮胎校准还原，仅用于回看。")
            .scaledFont(11.5)
            .foregroundStyle(Theme.tertiary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    // MARK: - 播放条

    private var playbackBar: some View {
        HStack(spacing: 12) {
            Button {
                if progress >= 1 { progress = 0 }
                playing.toggle()
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(AppleProColors.onAction)
                    .frame(width: 46, height: 46)
                    .background(
                        Circle().fill(Theme.brand)
                    )
                    .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 5)
            }
            .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
            .accessibilityLabel(playing ? "暂停回放" : "播放回放")

            VStack(spacing: 2) {
                HStack(spacing: 0) {
                    Text(timeText(progress))
                        .scaledFont(11, weight: .semibold)
                        .foregroundStyle(Theme.label)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    Text(String(format: "%.0f%%", progress * 100))
                        .scaledFont(11)
                        .foregroundStyle(Theme.secondary)
                        .monospacedDigit()
                }

                Slider(value: $progress, in: 0...1) { editing in
                    if editing { playing = false }
                }
                .tint(Theme.brand)
            }

            Button {
                rate = rate >= 4 ? 1 : rate * 2
            } label: {
                Text("\(Int(rate))x")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .frame(width: 38, height: 30)
                    .background(Capsule().fill(Theme.surfaceAlt))
            }
            .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
            .accessibilityLabel("播放速度")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 22, x: 0, y: 8)
        .padding(.horizontal, Theme.page)
        .padding(.bottom, 8)
    }

    // MARK: - 全屏地图（顶栏 + 速度折线 + 时间轴，按真实时间戳回放）

    private var fullMap: some View {
        ReplayMap(
            points: coordinates,
            speeds: speeds,
            times: clock.times,
            duration: clock.duration,
            progress: progress,
            // 暂停后仍停在近景追车镜头：图 2 里 3D 不播放时看不出效果，
            // 现在只要进 3D 就跟着车，需要看整段轨迹时用顶栏「全览」回到全览。
            follow: (follow || cinematic) && !overview,
            playing: playing,
            progressPerSecond: playing ? rate / playbackSeconds : 0,
            cinematic: cinematic,
            night: cinematic && nightMode,
            modelScene: prefer3D ? replayScene : nil,
            glbFile: prefer3D ? replayGLB : nil,
            use3D: prefer3D,
            edgePadding: UIEdgeInsets(top: 120, left: 40, bottom: 280, right: 40),
            breaks: trackBreaks
        )
        .ignoresSafeArea()
        .safeAreaInset(edge: .top, spacing: 0) {
            fullMapChrome
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .trailing, spacing: 8) {
                TrackSpeedLegend(compact: true, onDark: mapIsDark)
                    .padding(.trailing, 16)
                fullMapBottomPanel
            }
        }
    }

    @ViewBuilder
    private var fullMapChrome: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.black.opacity(0.42)))
                    .shadow(color: Color.black.opacity(0.28), radius: 8, y: 2)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
            .accessibilityLabel("关闭")

            VStack(alignment: .leading, spacing: 6) {
                placeLine(role: "起点", color: DomainColor.c34D399, text: startPlace, onMap: true)
                placeLine(role: "终点", color: DomainColor.cFB923C, text: endPlace, onMap: true)
            }

            Spacer(minLength: 8)

            // 3D 下切回整段轨迹全览；再点一次回到追车
            if prefer3D {
                Button {
                    overview.toggle()
                } label: {
                    Image(systemName: overview ? "car.fill" : "map.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.42)))
                        .shadow(color: Color.black.opacity(0.28), radius: 8, y: 2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                .accessibilityLabel(overview ? "返回跟车视角" : "查看整段轨迹")

                Button {
                    nightOverridden = true
                    nightMode.toggle()
                } label: {
                    Image(systemName: nightMode ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.42)))
                        .shadow(color: Color.black.opacity(0.28), radius: 8, y: 2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                .accessibilityLabel(nightMode ? "切换为日间底图" : "切换为夜景底图")
            }

            Button {
                prefer3D.toggle()
            } label: {
                HStack(spacing: 0) {
                    Text("3D")
                        .foregroundStyle(prefer3D ? AppleProColors.onAction : Color.white.opacity(0.62))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(prefer3D ? Theme.brand : Color.clear)
                        )
                    Text("2D")
                        .foregroundStyle(!prefer3D ? AppleProColors.onAction : Color.white.opacity(0.62))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(!prefer3D ? Theme.brand : Color.clear)
                        )
                }
                .scaledFont(12, weight: .bold)
                .padding(3)
                .background(Capsule().fill(Color.black.opacity(0.42)))
                .shadow(color: Color.black.opacity(0.28), radius: 8, y: 2)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
            .accessibilityLabel(prefer3D ? "切换为2D圆点" : "切换为3D车模")
        }
        .padding(.horizontal, Theme.page)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .background(
            LinearGradient(
                colors: [
                    (mapIsDark ? Color.black : DomainColor.cF2F3F5).opacity(mapIsDark ? 0.55 : 0.92),
                    (mapIsDark ? Color.black : DomainColor.cF2F3F5).opacity(0.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        )
    }

    private func locationBanner(onMap: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(format: "%.1f km", track.mileage))
                    .scaledFont(32, weight: .bold, design: .rounded)
                    .foregroundStyle(onMap ? Color.white : Theme.label)
                    .shadow(color: onMap ? Color.black.opacity(0.45) : .clear, radius: 8, y: 2)
                    .monospacedDigit()
                if progress > 0.02, progress < 0.995 {
                    Text(String(format: "已骑 %.1f km", traveledKm))
                        .scaledFont(11, weight: .semibold)
                        .foregroundStyle(onMap ? Color.white.opacity(0.7) : Theme.secondary)
                        .monospacedDigit()
                }
                placeLine(
                    role: "起点",
                    color: DomainColor.c34D399,
                    text: liveAddress ?? startPlace,
                    onMap: onMap
                )
                placeLine(
                    role: "终点",
                    color: DomainColor.cFB923C,
                    text: endPlace,
                    onMap: onMap
                )
            }
            Spacer(minLength: 8)
        }
    }

    private func placeLine(role: String, color: Color, text: String, onMap: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            Text(text)
                .scaledFont(12, weight: .semibold)
                // 地图上方的文字按底图明暗取色：浅色底图用深字，深色底图用白字。
                // 原来固定白色，浅色模式下几乎看不见。
                .foregroundStyle(onMap ? (mapIsDark ? Color.white : DomainColor.c1B1F27)
                                       : Theme.label)
                .shadow(color: onMap ? (mapIsDark ? Color.black.opacity(0.55)
                                                  : Color.white.opacity(0.75))
                                     : .clear,
                        radius: 4, y: 1)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityLabel(role + " " + text)
    }

    /// 底部：速度折线 + 时间轴，玻璃底板；图例单独叠在地图右下角
    private var fullMapBottomPanel: some View {
        // 面板背景由底图明暗决定，文字也必须跟同一基准取色：
        // 否则深色底图配浅色主题时，正文与次要文字都会糊在背景里。
        let ink: Color = mapIsDark ? Color.white : Theme.label
        let mute: Color = mapIsDark ? Color.white.opacity(0.72) : Theme.secondary
        let faint: Color = mapIsDark ? Color.white.opacity(0.55) : Theme.tertiary
        return VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.1f", track.mileage))
                    .scaledFont(28, weight: .bold, design: .rounded)
                    .foregroundStyle(ink)
                    .monospacedDigit()
                Text("km")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(mute)
                if progress > 0.02, progress < 0.995 {
                    Text(String(format: "已骑 %.1f", traveledKm))
                        .scaledFont(12, weight: .medium)
                        .foregroundStyle(faint)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                Text(RideTrackService.durationText(track.durationMinutes))
                    .scaledFont(12, weight: .medium)
                    .foregroundStyle(mute)
            }

            if speeds.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("速度")
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(mute)
                        Spacer(minLength: 0)
                        Text(String(format: "峰值 %.0f km/h", maxSpeedValue))
                            .scaledFont(11)
                            .foregroundStyle(faint)
                            .monospacedDigit()
                    }

                    SpeedCurve(
                        speeds: speeds,
                        times: clock.times,
                        duration: clock.duration,
                        progress: progress,
                        tint: Theme.brand,
                        height: 72,
                        onDark: mapIsDark
                    ) { value in
                        playing = false
                        progress = min(max(value, 0), 1)
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    if progress >= 1 { progress = 0 }
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(AppleProColors.onAction)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Theme.brand))
                }
                .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                .accessibilityLabel(playing ? "暂停回放" : "播放回放")

                ReplayTimeline(
                    progress: $progress,
                    playing: $playing,
                    current: wallClock(progress),
                    start: startClockText,
                    end: endClockText,
                    speed: speeds.count > 1 ? currentSpeed : nil,
                    // 面板是半透明玻璃材质，自身的明暗跟系统主题走，
                    // 不能用底图明暗判断，否则深色底图配浅色面板时车速数字会发暗看不清。
                    onDark: mapOnDark
                )

                Button {
                    rate = rate >= 4 ? 1 : rate * 2
                } label: {
                    Text("\(Int(rate))x")
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(ink)
                        .frame(width: 40, height: 32)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                .accessibilityLabel("播放速度")
                .accessibilityValue("\(Int(rate))x")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: 22,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 22,
                style: .continuous
            )
            .fill(.thinMaterial)
            .overlay {
                UnevenRoundedRectangle(
                    topLeadingRadius: 22,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 22,
                    style: .continuous
                )
                // 浅色模式下提高不透明度：面板原本只有 0.55，
                // 叠在浅色街景上会让正文与次要文字对比度不足。
                .fill(Theme.surface.opacity(mapIsDark ? 0.18 : 0.86))
            }
            .overlay {
                UnevenRoundedRectangle(
                    topLeadingRadius: 22,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 22,
                    style: .continuous
                )
                .strokeBorder(Color.white.opacity(mapIsDark ? 0.16 : 0.45), lineWidth: 0.7)
            }
            .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: - 工具

    private func timeText(_ ratio: Double) -> String {
        wallClock(ratio)
    }

    /// 每帧调用的墙钟文本：走缓存数据 + 静态 formatter，
    /// 之前每次新建 DateFormatter + 重新 make 时间轴，回放时主线程吃不消
    private func wallClock(_ ratio: Double) -> String {
        Self.wallText(track, clock, nil, wallReal, ratio)
    }
}

// MARK: - 抽象路线图

/// 卡片里的路线：不加载地图瓦片，只按经纬度等比投影画线 + 网格，
/// 回放进度用亮色段和光点表示。
private struct RouteCanvas: View {
    let coords: [Coordinate]
    let progress: Double

    private var plane: RoutePlane? { RoutePlane.make(coords) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let points = plane.map { $0.projected(in: size, inset: 30) } ?? []

            ZStack {
                grid(size: size)

                if points.count > 1 {
                    let full = polyline(points)
                    let traveled = polyline(traveledPoints(points))

                    full.stroke(
                        DomainColor.c4D9BFF.opacity(0.55),
                        style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
                    )
                    .blur(radius: 10)

                    full.stroke(
                        Color.white.opacity(0.18),
                        style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
                    )

                    traveled.stroke(
                        LinearGradient(
                            colors: [DomainColor.c8FC4FF, DomainColor.c3D7DFF],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)
                    )

                    marker(at: points[0], color: Theme.green, size: 9)
                    marker(at: points[points.count - 1], color: Theme.orange, size: 9)
                    marker(at: currentPoint(points), color: DomainColor.c3D7DFF, size: 13, ring: 3)
                }
            }
        }
    }

    private func grid(size: CGSize) -> some View {
        Path { path in
            for i in 1..<6 {
                let x = size.width * CGFloat(i) / 6
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            for i in 1..<4 {
                let y = size.height * CGFloat(i) / 4
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
    }

    private func polyline(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() {
                path.addLine(to: point)
            }
        }
    }

    private func marker(at point: CGPoint, color: Color, size: CGFloat, ring: CGFloat = 2) -> some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: ring))
            .shadow(color: Color.black.opacity(0.12), radius: 6, x: 0, y: 0)
            .position(point)
    }

    /// 已回放的部分：按进度截断折线
    private func traveledPoints(_ points: [CGPoint]) -> [CGPoint] {
        let clamped = min(max(progress, 0), 1)
        guard points.count > 1 else { return points }
        let raw = clamped * Double(points.count - 1)
        let index = min(points.count - 2, max(0, Int(raw)))
        let fraction = CGFloat(raw - Double(index))
        let head = Array(points[0...index])
        let a = points[index]
        let b = points[index + 1]
        let tail = CGPoint(
            x: a.x + (b.x - a.x) * fraction,
            y: a.y + (b.y - a.y) * fraction
        )
        return head + [tail]
    }

    private func currentPoint(_ points: [CGPoint]) -> CGPoint {
        traveledPoints(points).last ?? points[0]
    }
}

/// 经纬度 → 等比平面坐标（0...w / 0...h，长边为 1）
private struct RoutePlane {
    let points: [CGPoint]
    let width: CGFloat
    let height: CGFloat

    static func make(_ coords: [Coordinate]) -> RoutePlane? {
        guard coords.count > 1 else { return nil }
        let lats = coords.map { $0.latitude }
        let lngs = coords.map { $0.longitude }
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLng = lngs.min(), let maxLng = lngs.max() else { return nil }

        // 经度随纬度收缩，否则高纬度的路线会被拉扁
        let k = max(0.2, cos((minLat + maxLat) / 2 * .pi / 180))
        let rawWidth = max(0.0000001, (maxLng - minLng) * k)
        let rawHeight = max(0.0000001, maxLat - minLat)
        let norm = max(rawWidth, rawHeight)

        let points = coords.map { coordinate in
            CGPoint(
                x: CGFloat((coordinate.longitude - minLng) * k / norm),
                y: CGFloat((maxLat - coordinate.latitude) / norm)
            )
        }
        return RoutePlane(
            points: points,
            width: CGFloat(rawWidth / norm),
            height: CGFloat(rawHeight / norm)
        )
    }

    func projected(in size: CGSize, inset: CGFloat) -> [CGPoint] {
        let availableWidth = max(1, size.width - inset * 2)
        let availableHeight = max(1, size.height - inset * 2)
        let scale = min(availableWidth / max(width, 0.0001), availableHeight / max(height, 0.0001))
        let drawWidth = width * scale
        let drawHeight = height * scale
        let dx = (size.width - drawWidth) / 2
        let dy = (size.height - drawHeight) / 2
        return points.map { CGPoint(x: dx + $0.x * scale, y: dy + $0.y * scale) }
    }
}

// MARK: - 速度曲线

/// 面积 + 折线，峰值处标数值，进度竖线跟着回放走，拖动可定位
/// 时间轴：墙钟时刻 + 可拖进度，按真实时间戳走
private struct ReplayTimeline: View {
    @Binding var progress: Double
    @Binding var playing: Bool
    let current: String
    let start: String
    let end: String
    var speed: Double?
    var onDark: Bool = true

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                Text(current)
                    .scaledFont(13, weight: .semibold, design: .rounded)
                    .foregroundStyle(onDark ? Color.white : Theme.label)
                    .monospacedDigit()
                Spacer(minLength: 0)
                if let speed {
                    Text(String(format: "%.0f km/h", speed))
                        .scaledFont(12, weight: .semibold)
                        .foregroundStyle(onDark ? DomainColor.c38BDF8 : AppleProColors.action)
                        .monospacedDigit()
                }
            }

            GeometryReader { geo in
                let x = geo.size.width * CGFloat(min(max(progress, 0), 1))
                ZStack(alignment: .leading) {
                    Capsule().fill(onDark ? Color.white.opacity(0.16) : Theme.separator.opacity(0.7))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: onDark
                                    ? [DomainColor.c3B82F6, DomainColor.c38BDF8]
                                    : [DomainColor.c5B8CFF, DomainColor.c0EA5E9],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(8, x))
                    Circle()
                        .fill(onDark ? Color.white : DomainColor.c5B8CFF)
                        .frame(width: 14, height: 14)
                        .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
                        .offset(x: min(max(x - 7, 0), geo.size.width - 14))
                }
                .frame(height: 14)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            playing = false
                            progress = min(max(Double(value.location.x / max(geo.size.width, 1)), 0), 1)
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("回放进度")
                .accessibilityValue(accessibilityValue)
                .accessibilityHint("上下轻扫调整回放进度")
                .accessibilityAdjustableAction { direction in
                    adjustProgress(direction)
                }
            }
            .frame(height: 44)

            HStack {
                Text(start)
                Spacer(minLength: 0)
                Text(end)
            }
            .scaledFont(11, weight: .medium, design: .rounded)
            .foregroundStyle(onDark ? Color.white.opacity(0.55) : Theme.tertiary)
            .monospacedDigit()
        }
    }

    private var accessibilityValue: String {
        let percent = Int((min(max(progress, 0), 1) * 100).rounded())
        if let speed {
            return "\(current)，\(percent)%，\(String(format: "%.0f km/h", speed))"
        }
        return "\(current)，\(percent)%"
    }

    private func adjustProgress(_ direction: AccessibilityAdjustmentDirection) {
        playing = false
        let step = 0.05
        switch direction {
        case .increment:
            progress = min(1, progress + step)
        case .decrement:
            progress = max(0, progress - step)
        @unknown default:
            break
        }
    }
}

private struct SpeedCurve: View {
    let speeds: [Double]
    var times: [TimeInterval] = []
    var duration: TimeInterval = 0
    let progress: Double
    var tint: Color = Theme.brand
    var height: CGFloat = 112
    var onDark: Bool = false
    let onScrub: (Double) -> Void

    private var maxValue: Double { max(1, speeds.max() ?? 1) }
    /// 和进度条、地图共用同一段墙钟，不能再用 times.last 另算一条轴
    private var span: TimeInterval { max(duration, 1) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let points = laid(out: size)

            ZStack(alignment: .topLeading) {
                grid(size: size)

                if points.count > 1 {
                    area(points, height: size.height)
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.28), tint.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    line(points)
                        .stroke(
                            tint,
                            style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                        )

                    peakTag(points, size: size)
                    cursor(size: size)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let ratio = Double(value.location.x / max(size.width, 1))
                        onScrub(ratio)
                    }
            )
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("速度曲线")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("上下轻扫按速度曲线定位回放")
        .accessibilityAdjustableAction { direction in
            adjustProgress(direction)
        }
    }

    private var accessibilityValue: String {
        let clamped = min(max(progress, 0), 1)
        let speed = ReplayClock.sampleValue(speeds, times: times, duration: span, progress: clamped)
        return String(format: "%.0f%%，%.0f km/h", clamped * 100, speed)
    }

    private func adjustProgress(_ direction: AccessibilityAdjustmentDirection) {
        let step = 0.05
        switch direction {
        case .increment:
            onScrub(min(1, progress + step))
        case .decrement:
            onScrub(max(0, progress - step))
        @unknown default:
            break
        }
    }

    private func grid(size: CGSize) -> some View {
        Path { path in
            for i in 0..<3 {
                let y = size.height * CGFloat(i) / 2
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(
            (onDark ? Color.white : Theme.separator).opacity(onDark ? 0.22 : 0.6),
            style: StrokeStyle(lineWidth: 0.5, dash: [3, 3])
        )
    }

    /// 顶部留空给峰值标签；x 和回放 progress 共用同一段墙钟时长
    private func laid(out size: CGSize) -> [CGPoint] {
        guard speeds.count > 1 else { return [] }
        let top: CGFloat = 14
        let usable = max(1, size.height - top)
        let useTime = times.count == speeds.count && span > 0
        var points = speeds.enumerated().map { index, speed in
            let x: CGFloat
            if useTime {
                x = size.width * CGFloat(min(max(times[index] / span, 0), 1))
            } else {
                x = size.width * CGFloat(index) / CGFloat(speeds.count - 1)
            }
            let ratio = min(max(speed / maxValue, 0), 1)
            let y = top + usable * (1 - CGFloat(ratio))
            return CGPoint(x: x, y: y)
        }
        if let last = points.last, last.x < size.width - 1 {
            points.append(CGPoint(x: size.width, y: last.y))
        }
        return points
    }

    private func line(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() {
                path.addLine(to: point)
            }
        }
    }

    private func area(_ points: [CGPoint], height: CGFloat) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            path.move(to: CGPoint(x: first.x, y: height))
            path.addLine(to: first)
            for point in points.dropFirst() {
                path.addLine(to: point)
            }
            path.addLine(to: CGPoint(x: last.x, y: height))
            path.closeSubpath()
        }
    }

    @ViewBuilder
    private func peakTag(_ points: [CGPoint], size: CGSize) -> some View {
        if let peak = points.max(by: { $0.y > $1.y }) {
            Text(String(format: "%.0f", maxValue))
                .scaledFont(11, weight: .semibold)
                .foregroundStyle(tint)
                .monospacedDigit()
                .position(x: min(max(peak.x, 18), size.width - 18), y: max(peak.y - 9, 7))
        }
    }

    private func cursor(size: CGSize) -> some View {
        let clamped = min(max(progress, 0), 1)
        let x = size.width * CGFloat(clamped)
        let speed = ReplayClock.sampleValue(speeds, times: times, duration: span, progress: clamped)
        let top: CGFloat = 14
        let usable = max(1, size.height - top)
        let y = top + usable * (1 - CGFloat(min(max(speed / maxValue, 0), 1)))
        return ZStack {
            // 已播放区间淡色遮罩，和时间轴同 progress
            Rectangle()
                .fill(tint.opacity(0.08))
                .frame(width: max(0, x), height: size.height)
                .frame(maxWidth: .infinity, alignment: .leading)

            Path { path in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            .stroke(tint.opacity(0.55), style: StrokeStyle(lineWidth: 1.2))

            Circle()
                .fill(Color.white)
                .frame(width: 12, height: 12)
                .shadow(color: Color.black.opacity(0.12), radius: 4, y: 1)
                .overlay(
                    Circle()
                        .fill(tint)
                        .frame(width: 7, height: 7)
                )
                .position(x: x, y: y)
        }
    }
}
