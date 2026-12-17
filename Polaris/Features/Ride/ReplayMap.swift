import CoreLocation
import MapKit
import SceneKit
import SwiftUI
import UIKit
import WebKit

/// 轨迹回放地图：按速度分段着色（低蓝 → 高红），无光环。
/// 标记在两个采样点之间插值，回放时是平滑移动而不是逐点跳。
struct ReplayMap: UIViewRepresentable {
    let points: [CLLocationCoordinate2D]
    var speeds: [Double] = []
    /// 相对行程起点的秒，与 points 等长；有值则按真实时间插值
    var times: [TimeInterval] = []
    var duration: TimeInterval = 0
    let progress: Double
    let follow: Bool
    var playing = false
    /// 已知的进度推进速度（progress/秒）。播放时用标称值而非样本估计，避免抖动。
    var progressPerSecond: Double = 0
    /// 回放时切 3D 地形 + 追车相机
    var cinematic: Bool = false
    /// 3D 回放用夜景底图（低亮街区，参考图风格）；2D 不受影响
    var night: Bool = false
    /// SceneKit 立体车模（USDZ / 能转的 GLB）
    var modelScene: SCNScene? = nil
    /// 首页车模的 GLB 本地文件，使用同一套 WebGL 渲染器
    var glbFile: URL? = nil
    /// 3D 模式优先显示当前车辆的官方车模
    var use3D: Bool = false
    /// 全览边距。卡片/全屏都不跟车时用均匀边距，露出整段轨迹。
    var edgePadding: UIEdgeInsets = UIEdgeInsets(top: 52, left: 40, bottom: 52, right: 40)
    /// 多段合并回放时的分段断点（points 下标）：断点处不与上一段连线，
    /// 否则两段骑行的起终点之间会横穿城市画出一条假路线
    var breaks: [Int] = []

    func makeUIView(context: Context) -> MKMapView {
        let map = ReplayFitMapView()
        map.delegate = context.coordinator
        let coordinator = context.coordinator
        map.onLayoutReady = { [weak coordinator] ready in
            coordinator?.mapDidBecomeReady(ready)
        }
        MapAppearance.apply(to: map)
        map.showsUserLocation = false
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.backgroundColor = UIColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1)
        map.register(ReplayCursorView.self, forAnnotationViewWithReuseIdentifier: ReplayCursorView.reuseID)
        context.coordinator.edgePadding = edgePadding
        context.coordinator.times = times
        context.coordinator.duration = duration
        context.coordinator.modelScene = modelScene
        context.coordinator.glbFile = glbFile
        context.coordinator.use3D = use3D
        context.coordinator.progressPerSecond = progressPerSecond
        context.coordinator.night = night
        context.coordinator.configure(map: map, points: points, speeds: speeds, breaks: breaks)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.edgePadding = edgePadding
        context.coordinator.times = times
        context.coordinator.duration = duration
        context.coordinator.modelScene = modelScene
        context.coordinator.glbFile = glbFile
        context.coordinator.use3D = use3D
        context.coordinator.progressPerSecond = progressPerSecond
        context.coordinator.night = night
        context.coordinator.update(map: map, progress: progress, follow: follow, playing: playing, cinematic: cinematic)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        static let palette: [UIColor] = [
            UIColor(red: 0.12, green: 0.48, blue: 1.00, alpha: 1),
            UIColor(red: 0.00, green: 0.78, blue: 0.88, alpha: 1),
            UIColor(red: 0.10, green: 0.86, blue: 0.38, alpha: 1),
            UIColor(red: 1.00, green: 0.72, blue: 0.08, alpha: 1),
            UIColor(red: 1.00, green: 0.28, blue: 0.28, alpha: 1)
        ]

        private var allPoints: [CLLocationCoordinate2D] = []
        private var speeds: [Double] = []
        private var breaks: Set<Int> = []
        private var maxSpeed: Double = 40
        private var lineColors: [ObjectIdentifier: UIColor] = [:]
        private var lineWidths: [ObjectIdentifier: CGFloat] = [:]
        private var routeOverlay: ReplayTrackOverlay?
        private var routeInstalled = false
        private var nativeCursorInstalled = false
        private weak var trackRenderer: ReplayTrackRenderer?
        private var marker: ReplayCursorAnnotation?
        private var didFit = false
        private var didZoomFollow = false
        private var followEnabled = false
        private var playbackActive = false
        private var lerpUntil: CFTimeInterval = 0
        private var displayLink: CADisplayLink?
        private let tickProxy = TickProxy()
        private weak var mapView: MKMapView?
        var edgePadding = UIEdgeInsets(top: 52, left: 40, bottom: 52, right: 40)
        var times: [TimeInterval] = []
        var duration: TimeInterval = 0
        var modelScene: SCNScene?
        var glbFile: URL?
        var use3D = false
        /// 已知的进度推进速度（progress/秒），由 ReplayMap 下发
        var progressPerSecond: Double = 0
        /// 3D 夜景底图开关，由 `ReplayMap.night` 同步
        var night = false
        private var modelPoints: [Coordinate] = []
        private var progress: Double = 0
        /// 已渲染的车模进度，供街景路线窗口与光标使用
        private var renderedProgress: Double = 0
        private var prediction = ReplayProgressPrediction()
        private var cinematicEnabled = false
        /// 已应用的夜景开关状态，避免样式重复刷
        private var appliedNight = false
        private var displayHeading: CLLocationDirection = 0
        private var displayDistance: CLLocationDistance = 1100
        private var displayPitch: CGFloat = 52
        private var lastCourse: CLLocationDirection = 0
        /// 上一帧 onTick 时刻：平滑系数按真实帧间隔算，掉帧时不再放大滞后
        private var lastTickTime: CFTimeInterval = 0
        private var displaySpeed: Double = 0

        deinit {
            displayLink?.invalidate()
        }

        func configure(map: MKMapView, points: [CLLocationCoordinate2D], speeds: [Double], breaks: [Int] = []) {
            mapView = map
            tickProxy.owner = self
            allPoints = points
            modelPoints = points.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
            self.breaks = Set(breaks.filter { $0 > 0 && $0 < points.count })
            if speeds.count == points.count {
                // RideReplayView 已按真实墙钟完成速度归一化，避免再拿等距轴重复算速度
                self.speeds = speeds
            } else {
                var extra = speeds
                if extra.count > points.count { extra = Array(extra.prefix(points.count)) }
                extra.append(contentsOf: Array(repeating: extra.last ?? 0, count: max(0, points.count - extra.count)))
                self.speeds = extra
            }
            guard points.count > 1 else { return }

            maxSpeed = max(self.speeds.max() ?? 0, 1)

            let overlay = ReplayTrackOverlay(
                coordinates: points,
                speeds: self.speeds,
                breaks: self.breaks,
                maxSpeed: maxSpeed
            )
            routeOverlay = overlay
            installRouteIfReady(on: map)

            let start = MKPointAnnotation()
            start.coordinate = points[0]
            start.title = "起"
            map.addAnnotation(start)

            if let last = points.last {
                let end = MKPointAnnotation()
                end.coordinate = last
                end.title = "终"
                map.addAnnotation(end)
            }

            let current = ReplayCursorAnnotation()
            current.coordinate = points[0]
            current.speed = speeds.first ?? 0
            marker = current
            map.addAnnotation(current)
            nativeCursorInstalled = true
            applyOverview(map: map, points: points, pitched: false, animated: false)
        }

        private func overviewRect(for points: [CLLocationCoordinate2D]) -> MKMapRect? {
            guard points.count > 1 else { return nil }
            var rect = MKMapRect.null
            for coordinate in points {
                let point = MKMapPoint(coordinate)
                rect = rect.union(MKMapRect(x: point.x, y: point.y, width: 0, height: 0))
            }
            guard !rect.isNull, rect.size.width + rect.size.height > 0 else { return nil }
            let pad = max(rect.size.width, rect.size.height) * 0.18 + 120
            return rect.insetBy(dx: -pad, dy: -pad)
        }

        private func overviewCamera(for points: [CLLocationCoordinate2D], pitched: Bool, map: MKMapView) -> MKMapCamera? {
            guard let rect = overviewRect(for: points) else { return nil }
            var region = MKCoordinateRegion(rect)
            region.span.latitudeDelta = max(region.span.latitudeDelta, 0.003)
            region.span.longitudeDelta = max(region.span.longitudeDelta, 0.003)
            let fitted = map.bounds.width > 40 ? map.regionThatFits(region) : region
            let center = fitted.center
            let latM = fitted.span.latitudeDelta * 111_320
            let lonM = fitted.span.longitudeDelta * 111_320 * max(cos(center.latitude * .pi / 180), 0.2)
            let span = max(latM, lonM)
            let chrome = 1 + Double(edgePadding.top + edgePadding.bottom) / max(Double(map.bounds.height), 1) * 0.7
            let distance = max(span * (pitched ? 2.05 : 1.55) * chrome, pitched ? 520 : 380)
            return MKMapCamera(
                lookingAtCenter: center,
                fromDistance: distance,
                pitch: pitched ? 46 : 0,
                heading: 0
            )
        }

        /// 镜头中心是否还在轨迹附近（俯仰全览时 visibleMapRect 会拉到地平线，不能当全国窗口判断）
        private func cameraMissesRoute(_ map: MKMapView) -> Bool {
            guard let rect = overviewRect(for: allPoints) else { return false }
            let target = MKCoordinateRegion(rect).center
            let here = CLLocation(latitude: map.camera.centerCoordinate.latitude,
                                  longitude: map.camera.centerCoordinate.longitude)
            let want = CLLocation(latitude: target.latitude, longitude: target.longitude)
            let span = max(rect.size.width, rect.size.height)
            let spanMeters = MKMetersPerMapPointAtLatitude(target.latitude) * span
            if here.distance(from: want) > max(spanMeters * 0.55, 500) { return true }
            if map.camera.centerCoordinateDistance > max(spanMeters * 14, 80_000) { return true }
            return false
        }

        private func applyOverview(map: MKMapView, points: [CLLocationCoordinate2D], pitched: Bool, animated: Bool) {
            guard points.count > 1 else { return }
            guard let camera = overviewCamera(for: points, pitched: pitched, map: map) else { return }
            map.setCamera(camera, animated: animated)
            didFit = !cameraMissesRoute(map)
        }

        private func fit(map: MKMapView, points: [CLLocationCoordinate2D], pitched: Bool = false, animated: Bool = false) {
            guard points.count > 1 else { return }
            if didFit, !cameraMissesRoute(map) { return }
            applyOverview(map: map, points: points, pitched: pitched, animated: animated)
        }

        /// 与 jihe 原始实现一致：路线只用地图原生覆盖层绘制。
        /// 覆盖层由 MapKit 提供投影矩阵，缩放与俯仰都跟着底图走，
        /// 不会再出现自绘方案那种同一条轨迹被重复描边、看起来像多条线路的问题。
        private func installRouteIfReady(on map: MKMapView) {
            guard let map = map as? ReplayFitMapView, let overlay = routeOverlay,
                  map.bounds.width > 40, map.bounds.height > 40 else { return }
            if !routeInstalled {
                routeInstalled = true
                map.addOverlay(overlay, level: .aboveLabels)
            }
            if !nativeCursorInstalled, let marker {
                nativeCursorInstalled = true
                map.addAnnotation(marker)
            }
        }

        func mapDidBecomeReady(_ map: MKMapView) {
            installRouteIfReady(on: map)
            refreshCursor(on: map)
            // 地图刚完成布局时 annotation view 往往还没物化，`map.view(for: marker)`
            // 返回 nil，这一次 refreshCursor 什么也做不了；补几次延迟重试，
            // 确保光标视图一旦建立就能立刻挂上 GLB 车模。
            if cinematicEnabled {
                scheduleCursorRefresh(map, delays: [0.05, 0.20, 0.60, 1.20, 2.50])
            }
            guard !followEnabled, !didZoomFollow else { return }
            scheduleOverview(map: map, pitched: cinematicEnabled)
            syncTrackWidth(on: map, force: true)
        }

        /// 布局后多次补齐光标刷新：annotation view 是异步创建的，
        /// 单次调用在暂停场景下可能错过挂载时机。
        private func scheduleCursorRefresh(_ map: MKMapView, delays: [Double]) {
            for delay in delays {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak map] in
                    guard let self, let map else { return }
                    self.refreshCursor(on: map)
                }
            }
        }

        /// 镜头变焦后整层重绘。逐帧失效会让已画瓦片和后加载瓦片各留一版线宽。
        private func syncTrackWidth(on map: MKMapView, force: Bool = false) {
            let next = mapPointsPerScreenPoint(of: map)
            guard next > 0, let renderer = trackRenderer else { return }
            let current = renderer.mapPointsPerScreenPoint
            if !force, current > 0 {
                let ratio = next / current
                if ratio < 1.18, ratio > 0.85 { return }
            }
            renderer.mapPointsPerScreenPoint = next
            renderer.setNeedsDisplay()
        }

        private func mapPointsPerScreenPoint(of map: MKMapView) -> CGFloat {
            let bounds = map.bounds
            guard bounds.width > 40, bounds.height > 40 else { return 0 }
            let mid = CGPoint(x: bounds.midX, y: bounds.midY)
            let left = map.convert(CGPoint(x: mid.x - 40, y: mid.y), toCoordinateFrom: map)
            let right = map.convert(CGPoint(x: mid.x + 40, y: mid.y), toCoordinateFrom: map)
            let meters = CLLocation(latitude: left.latitude, longitude: left.longitude)
                .distance(from: CLLocation(latitude: right.latitude, longitude: right.longitude))
            guard meters > 0.05 else { return 0 }
            return meters * MKMapPointsPerMeterAtLatitude(left.latitude) / 80
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            // 路线由原生覆盖层自行重绘；这里只需让车模跟随新的投影
            refreshCursor(on: mapView)
        }

        func mapViewDidFinishLoadingMap(_ mapView: MKMapView) {
            guard !followEnabled, !didZoomFollow else { return }
            if cameraMissesRoute(mapView) {
                scheduleOverview(map: mapView, pitched: cinematicEnabled)
            }
        }

        func update(map: MKMapView, progress: Double, follow: Bool, playing: Bool, cinematic: Bool) {
            let progressChanged = progress != self.progress
            playbackActive = playing
            if !playing { stopLink() }
            mapView = map
            map.isZoomEnabled = true
            map.isScrollEnabled = true
            applyStyle(map: map, cinematic: cinematic)
            if !follow, (!didFit || cameraMissesRoute(map)) {
                applyOverview(map: map, points: allPoints, pitched: cinematic, animated: false)
            }
            guard allPoints.count > 1 else {
                refreshCursor(on: map)
                return
            }

            let now = CACurrentMediaTime()
            prediction.setNominalVelocity(playing && follow ? self.progressPerSecond : 0)
            prediction.record(from: self.progress, to: progress, at: now, playing: playing && follow)
            self.progress = progress

            if !follow {
                followEnabled = false
                stopLink()
                _ = applyPose(progress: progress, on: map)
                // 3D 页面主动开启全览时会关闭跟车，保留俯仰并框住整段路线。
                if cinematicEnabled {
                    if didZoomFollow || !didFit {
                        didZoomFollow = false
                        applyOverview(map: map, points: allPoints, pitched: true, animated: false)
                    }
                    return
                }
                // 播完会把进度清零：拉回全览。中途暂停仍停在当前镜头。
                if didZoomFollow, progress <= 0.001 {
                    didZoomFollow = false
                    didFit = false
                    applyOverview(map: map, points: allPoints, pitched: cinematicEnabled, animated: true)
                } else if !didZoomFollow, (!didFit || cameraMissesRoute(map)) {
                    applyOverview(map: map, points: allPoints, pitched: cinematicEnabled, animated: false)
                }
                return
            }

            followEnabled = true
            if !playing, didZoomFollow {
                let pose = applyPose(progress: progress, on: map)
                if progressChanged && cinematicEnabled { snapChase(on: map, at: pose) }
                return
            }
            if playing { startLink() }
            // 跟车时钟已经在画光标/相机：SwiftUI 60Hz 再 applyPose 会和预测位置互抢，轨迹线跟着抖
            if displayLink != nil, didZoomFollow {
                return
            }
            let pose = applyPose(progress: progress, on: map)
            if !didZoomFollow {
                didZoomFollow = true
                lerpUntil = now + (cinematic ? 0.28 : 0.12)
                if cinematicEnabled {
                    snapChase(on: map, at: pose)
                } else {
                    let camera = MKMapCamera(
                        lookingAtCenter: pose,
                        fromDistance: 1800,
                        pitch: 0,
                        heading: 0
                    )
                    map.setCamera(camera, animated: false)
                }
                // 镜头落到追车距离后按新比例整层重绘，避免全览瓦片被放大后线宽翻倍
                syncTrackWidth(on: map, force: true)
            }
        }

        private func applyStyle(map: MKMapView, cinematic: Bool) {
            let styleChanged = cinematic != cinematicEnabled
            let nightChanged = appliedNight != night
            guard styleChanged || nightChanged else { return }
            cinematicEnabled = cinematic
            appliedNight = night
            installRouteIfReady(on: map)
            if cinematic {
                // 只在 2D→3D 时重置跟车状态；仅切夜景不应把近景镜头打回全览
                if styleChanged {
                    didZoomFollow = false
                    displayHeading = lastCourse
                    displayDistance = 520
                    displayPitch = 58
                }
                if night {
                    MapAppearance.applyCinematicNight(to: map)
                } else {
                    MapAppearance.applyCinematic(to: map)
                }
                if followEnabled, !didZoomFollow {
                    let pose = applyPose(progress: progress, on: map)
                    snapChase(on: map, at: pose)
                } else if !followEnabled {
                    // 默认 3D：立刻框住整段轨迹；切地形/未布局时补几次，避免全国窗口
                    scheduleOverview(map: map, pitched: true)
                }
            } else {
                MapAppearance.apply(to: map)
                let camera = map.camera
                camera.pitch = 0
                camera.heading = 0
                map.setCamera(camera, animated: false)
                scheduleOverview(map: map, pitched: false)
            }
            syncTrackWidth(on: map, force: true)
            refreshCursor(on: map)
        }

        private func scheduleOverview(map: MKMapView, pitched: Bool) {
            didFit = false
            applyOverview(map: map, points: allPoints, pitched: pitched, animated: false)
            for delay in [0.02, 0.12, 0.35, 0.8] as [Double] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak map] in
                    guard let self, let map, !self.followEnabled, !self.didZoomFollow else { return }
                    if pitched != self.cinematicEnabled { return }
                    if !self.cameraMissesRoute(map) {
                        self.didFit = true
                        self.syncTrackWidth(on: map, force: false)
                        return
                    }
                    self.applyOverview(map: map, points: self.allPoints, pitched: pitched, animated: false)
                    self.syncTrackWidth(on: map, force: true)
                }
            }
        }

        private func snapChase(on map: MKMapView, at pose: CLLocationCoordinate2D) {
            displayHeading = lastCourse
            let shot = chaseShot(at: pose, progress: progress, speed: marker?.speed ?? 0, snap: true)
            map.setCamera(shot, animated: false)
            didZoomFollow = true
        }

        /// 光标统一走原生 annotation：车模由 `ReplayCursorView` 渲染，
        /// 位置由 MapKit 投影，与 overlay 路线同源，不再需要自绘路线视图配合。
        func refreshCursor(on map: MKMapView) {
            guard let marker else { return }
            if let view = map.view(for: marker) as? ReplayCursorView {
                applyCursor(view, speed: marker.speed, heading: marker.heading, map: map)
            }
        }

        private func applyCursor(
            _ view: ReplayCursorView,
            speed: Double,
            heading: CLLocationDirection,
            map: MKMapView
        ) {
            view.apply(
                speed: speed,
                modelScene: modelScene,
                glbFile: glbFile,
                use3D: use3D,
                heading: heading,
                mapHeading: map.camera.heading,
                playing: followEnabled,
                progress: progress,
                lockHeading: cinematicEnabled && followEnabled
            )
        }

        @discardableResult
        private func applyPose(progress: Double, on map: MKMapView) -> CLLocationCoordinate2D {
            renderedProgress = progress
            let sample = ReplayClock.interpolate(
                points: modelPoints,
                speeds: speeds,
                times: times,
                duration: duration,
                progress: progress,
                breaks: breaks
            )
            let current = CLLocationCoordinate2D(
                latitude: sample.point.latitude,
                longitude: sample.point.longitude
            )
            let heading = course(at: progress, from: current)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            marker?.coordinate = current
            CATransaction.commit()
            if displaySpeed <= 0.01 {
                displaySpeed = sample.speed
            } else {
                displaySpeed += (sample.speed - displaySpeed) * 0.16
            }
            let kmh = displaySpeed
            marker?.speed = kmh
            marker?.heading = heading
            refreshCursor(on: map)
            return current
        }

        private func course(at progress: Double, from current: CLLocationCoordinate2D) -> CLLocationDirection {
            let here = CLLocation(latitude: current.latitude, longitude: current.longitude)
            var dest = current
            var step = 0.0015
            var reached = 0.0
            for _ in 0..<12 {
                let look = min(1, progress + step)
                let ahead = ReplayClock.interpolate(
                    points: modelPoints,
                    speeds: speeds,
                    times: times,
                    duration: duration,
                    progress: look,
                    breaks: breaks
                ).point
                dest = CLLocationCoordinate2D(latitude: ahead.latitude, longitude: ahead.longitude)
                reached = here.distance(from: CLLocation(latitude: dest.latitude, longitude: dest.longitude))
                if reached >= 16 || look >= 1 { break }
                step += 0.002
            }
            if reached < 2.5 {
                return lastCourse
            }
            lastCourse = bearing(from: current, to: dest)
            return lastCourse
        }

        private func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> CLLocationDirection {
            let lat1 = a.latitude * .pi / 180
            let lat2 = b.latitude * .pi / 180
            let dLon = (b.longitude - a.longitude) * .pi / 180
            let y = sin(dLon) * cos(lat2)
            let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
            let deg = atan2(y, x) * 180 / .pi
            return (deg + 360).truncatingRemainder(dividingBy: 360)
        }

        /// 后上方追车：镜头看向车前方路面，车落在画面偏下，距离/俯仰随车速拉开。
        private func chaseShot(
            at vehicle: CLLocationCoordinate2D,
            progress: Double,
            speed: Double,
            snap: Bool,
            blend: Double = 1
        ) -> MKMapCamera {
            let capped = min(max(speed, 0), 72)
            let t = capped / 72
            // 近景追车：镜头压在车后上方，街区和路口要占满画面；
            // 之前 980–1340m 更像全览，车模只剩一个小点。
            let wantDistance = 420 + 180 * t
            let wantPitch = 55 - 5 * t
            if snap {
                displayDistance = wantDistance
                displayPitch = wantPitch
            } else {
                displayDistance += (wantDistance - displayDistance) * blend
                displayPitch += (wantPitch - displayPitch) * blend
            }
            // 瞄准点沿前方路线走，不按车头直线延伸：弯道能提前进画，
            // 车留在可见地图的中下部，下方留给底部面板。
            let lookAhead = 32 + 38 * t
            let heading = lookAheadHeading(from: vehicle, progress: progress, distance: lookAhead) ?? displayHeading
            let focus = shift(vehicle, heading: heading, meters: lookAhead)
            return MKMapCamera(
                lookingAtCenter: focus,
                fromDistance: displayDistance,
                pitch: displayPitch,
                heading: displayHeading
            )
        }

        /// 用前方轨迹确定镜头朝向，偏移距离由 chaseShot 限制。
        /// 短行程和稀疏采样都不能把镜头直接跳到几百米外的采样点或终点。
        private func lookAheadHeading(
            from vehicle: CLLocationCoordinate2D,
            progress: Double,
            distance: CLLocationDistance
        ) -> CLLocationDirection? {
            let here = CLLocation(latitude: vehicle.latitude, longitude: vehicle.longitude)
            var cursor = progress
            for _ in 0..<24 {
                cursor = min(1, cursor + 0.004)
                let sample = ReplayClock.interpolate(
                    points: modelPoints,
                    speeds: speeds,
                    times: times,
                    duration: duration,
                    progress: cursor,
                    breaks: breaks
                ).point
                let point = CLLocation(latitude: sample.latitude, longitude: sample.longitude)
                if here.distance(from: point) >= distance {
                    return bearing(from: vehicle, to: point.coordinate)
                }
                if cursor >= 1 { break }
            }
            return nil
        }

        private func shift(
            _ origin: CLLocationCoordinate2D,
            heading: CLLocationDirection,
            meters: CLLocationDistance
        ) -> CLLocationCoordinate2D {
            let rad = heading * .pi / 180
            let dLat = meters * cos(rad) / 111_320
            let cosLat = max(0.2, cos(origin.latitude * .pi / 180))
            let dLon = meters * sin(rad) / (111_320 * cosLat)
            return CLLocationCoordinate2D(
                latitude: origin.latitude + dLat,
                longitude: origin.longitude + dLon
            )
        }

        private func blendHeading(to next: CLLocationDirection, k: Double) -> CLLocationDirection {
            var delta = next - displayHeading
            while delta > 180 { delta -= 360 }
            while delta < -180 { delta += 360 }
            displayHeading += delta * k
            if displayHeading < 0 { displayHeading += 360 }
            if displayHeading >= 360 { displayHeading -= 360 }
            return displayHeading
        }

        private func startLink() {
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: tickProxy, selector: #selector(TickProxy.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 55, maximum: 120, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        private func stopLink() {
            displayLink?.invalidate()
            displayLink = nil
        }

        fileprivate func onTick(_ link: CADisplayLink) {
            guard playbackActive, followEnabled, let map = mapView else { return }
            if isUserGesture(on: map) { return }

            let now = CACurrentMediaTime()
            let predicted = prediction.progress(from: progress, at: now)
            let target = applyPose(progress: predicted, on: map)
            if now < lerpUntil { return }

            // 平滑系数按真实帧间隔算：CADisplayLink.duration 是屏幕刷新周期，
            // 掉帧时按它算会让相机/光标滞后放大——转弯时车模看起来歪就是这个
            let frame = lastTickTime > 0 ? min(0.1, now - lastTickTime) : (link.duration > 0 ? link.duration : 1.0 / 60.0)
            lastTickTime = now
            if cinematicEnabled {
                let turnK = min(1, 1 - exp(-frame / 0.18))
                let zoomK = min(1, 1 - exp(-frame / 0.36))
                _ = blendHeading(to: lastCourse, k: turnK)
                let camera = chaseShot(at: target, progress: predicted, speed: displaySpeed, snap: false, blend: zoomK)
                let moved = hypot(map.camera.centerCoordinate.latitude - camera.centerCoordinate.latitude,
                                  map.camera.centerCoordinate.longitude - camera.centerCoordinate.longitude)
                var turned = abs(map.camera.heading - camera.heading)
                if turned > 180 { turned = 360 - turned }
                guard moved > 0.0000005 || turned > 0.1
                        || abs(map.camera.centerCoordinateDistance - camera.centerCoordinateDistance) > 2 else {
                    return
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                map.camera = camera
                CATransaction.commit()
                return
            }

            let current = map.centerCoordinate
            let dLat = abs(current.latitude - target.latitude)
            let dLng = abs(current.longitude - target.longitude)
            let next: CLLocationCoordinate2D
            if dLat > 0.012 || dLng > 0.012 {
                next = target
            } else {
                let k = 1 - exp(-frame / 0.065)
                next = CLLocationCoordinate2D(
                    latitude: current.latitude + (target.latitude - current.latitude) * k,
                    longitude: current.longitude + (target.longitude - current.longitude) * k
                )
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            map.centerCoordinate = next
            CATransaction.commit()
        }

        /// 用户手势是否进行中：只查浅层子视图，不递归整棵视图树。
        /// GLB 车模路径下地图里挂着 WKWebView（层级极深），每帧全树递归很伤主线程
        private func isUserGesture(on map: MKMapView) -> Bool {
            func active(_ view: UIView, depth: Int) -> Bool {
                if view.gestureRecognizers?.contains(where: {
                    $0.state == .began || $0.state == .changed
                }) == true {
                    return true
                }
                guard depth > 0 else { return false }
                return view.subviews.contains(where: { active($0, depth: depth - 1) })
            }
            return active(map, depth: 5)
        }

        private final class TickProxy: NSObject {
            weak var owner: Coordinator?
            @objc func tick(_ link: CADisplayLink) {
                owner?.onTick(link)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if overlay is ReplayTrackOverlay {
                let renderer = ReplayTrackRenderer(overlay: overlay)
                let scale = mapPointsPerScreenPoint(of: mapView)
                if scale > 0 { renderer.mapPointsPerScreenPoint = scale }
                trackRenderer = renderer
                return renderer
            }
            guard let line = overlay as? MKPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = lineColors[ObjectIdentifier(line)] ?? UIColor.systemBlue
            renderer.lineWidth = lineWidths[ObjectIdentifier(line)] ?? 5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cursor = annotation as? ReplayCursorAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: ReplayCursorView.reuseID,
                    for: cursor
                ) as? ReplayCursorView
                    ?? ReplayCursorView(annotation: cursor, reuseIdentifier: ReplayCursorView.reuseID)
                view.annotation = cursor
                applyCursor(view, speed: cursor.speed, heading: cursor.heading, map: mapView)
                return view
            }
            guard let point = annotation as? MKPointAnnotation else { return nil }
            let kind = point.title ?? ""
            let identifier = "replay-\(kind)"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MKAnnotationView(annotation: point, reuseIdentifier: identifier)
            view.annotation = point
            view.canShowCallout = false
            view.image = markerImage(for: kind)
            view.centerOffset = CGPoint(x: 0, y: -14)
            view.zPriority = MKAnnotationViewZPriority(rawValue: 750)
            return view
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            for view in views {
                if let cursor = view as? ReplayCursorView {
                    applyCursor(cursor, speed: marker?.speed ?? 0, heading: marker?.heading ?? 0, map: mapView)
                }
            }
            for (index, view) in views.enumerated() {
                guard !(view.annotation is ReplayCursorAnnotation) else { continue }
                let end = view.frame
                view.frame.origin.y -= 36
                view.alpha = 0
                UIView.animate(
                    withDuration: 0.45,
                    delay: 0.06 * Double(index),
                    usingSpringWithDamping: 0.72,
                    initialSpringVelocity: 0.4,
                    options: [.curveEaseOut]
                ) {
                    view.frame = end
                    view.alpha = 1
                }
            }
        }

        private func markerImage(for title: String) -> UIImage {
            switch title {
            case "起": return pinImage(fill: UIColor(red: 0.20, green: 0.78, blue: 0.45, alpha: 1), label: "起")
            case "终": return pinImage(fill: UIColor(red: 1.0, green: 0.55, blue: 0.18, alpha: 1), label: "终")
            default: return fallbackVehicleDot()
            }
        }

        /// 起终点：水滴针 + 白字
        private func pinImage(fill: UIColor, label: String) -> UIImage {
            let size = CGSize(width: 36, height: 44)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                let head = CGRect(x: 4, y: 2, width: 28, height: 28)

                cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 6, color: UIColor.black.withAlphaComponent(0.28).cgColor)

                let path = UIBezierPath()
                path.addArc(
                    withCenter: CGPoint(x: head.midX, y: head.midY),
                    radius: 13,
                    startAngle: .pi * 0.75,
                    endAngle: .pi * 0.25,
                    clockwise: true
                )
                path.addLine(to: CGPoint(x: head.midX, y: size.height - 3))
                path.close()
                fill.setFill()
                path.fill()

                cg.setShadow(offset: .zero, blur: 0, color: nil)
                UIColor.white.withAlphaComponent(0.92).setFill()
                cg.fillEllipse(in: head.insetBy(dx: 7, dy: 7))

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 11, weight: .bold),
                    .foregroundColor: fill
                ]
                let text = label as NSString
                let textSize = text.size(withAttributes: attrs)
                text.draw(
                    at: CGPoint(x: head.midX - textSize.width / 2, y: head.midY - textSize.height / 2 - 0.5),
                    withAttributes: attrs
                )
            }
        }

        /// 当前车：外圈光晕 + 白环 + 品牌蓝实心
        private func fallbackVehicleDot() -> UIImage {
            let size = CGSize(width: 44, height: 44)
            let brand = UIColor(red: 0.12, green: 0.48, blue: 1.0, alpha: 1)
            return UIGraphicsImageRenderer(size: size).image { ctx in
                let cg = ctx.cgContext
                let center = CGPoint(x: size.width / 2, y: size.height / 2)

                cg.setShadow(offset: .zero, blur: 10, color: brand.withAlphaComponent(0.55).cgColor)
                brand.withAlphaComponent(0.25).setFill()
                cg.fillEllipse(in: CGRect(x: 2, y: 2, width: 40, height: 40))
                cg.setShadow(offset: .zero, blur: 0, color: nil)

                UIColor.white.setFill()
                cg.fillEllipse(in: CGRect(x: 10, y: 10, width: 24, height: 24))

                brand.setFill()
                cg.fillEllipse(in: CGRect(x: 14, y: 14, width: 16, height: 16))

                // 中心小白点
                UIColor.white.setFill()
                cg.fillEllipse(in: CGRect(x: center.x - 2.5, y: center.y - 2.5, width: 5, height: 5))
            }
        }
    }
}

/// 尺寸落地后再框轨迹：makeUIView 时 bounds 为 0，fit 会停在全国默认窗口
final class ReplayFitMapView: MKMapView {
    var onLayoutReady: ((MKMapView) -> Void)?
    private var lastSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 40, size.height > 40, size != lastSize else { return }
        lastSize = size
        onLayoutReady?(self)
    }
}

// MARK: - 整条轨迹一张 overlay：追车时不再每段 polyline 各自重投影而跳动

final class ReplayTrackOverlay: NSObject, MKOverlay {
    let coordinates: [CLLocationCoordinate2D]
    let speeds: [Double]
    let breaks: Set<Int>
    let maxSpeed: Double
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(coordinates: [CLLocationCoordinate2D], speeds: [Double], breaks: Set<Int>, maxSpeed: Double) {
        self.coordinates = coordinates
        self.speeds = speeds
        self.breaks = breaks
        self.maxSpeed = max(maxSpeed, 1)
        var rect = MKMapRect.null
        for item in coordinates {
            let point = MKMapPoint(item)
            rect = rect.union(MKMapRect(x: point.x, y: point.y, width: 0, height: 0))
        }
        let pad = max(rect.size.width, rect.size.height) * 0.12 + 8000
        self.boundingMapRect = rect.insetBy(dx: -pad, dy: -pad)
        self.coordinate = coordinates.first ?? CLLocationCoordinate2D()
        super.init()
    }
}

final class ReplayTrackRenderer: MKOverlayRenderer {
    /// 最近一次整层重绘时，画面中心 1 屏幕点对应的地图点。用来判断镜头是否变焦。
    var mapPointsPerScreenPoint: CGFloat = 1

    override func canDraw(_ mapRect: MKMapRect, zoomScale: MKZoomScale) -> Bool {
        overlay.boundingMapRect.intersects(mapRect)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let route = overlay as? ReplayTrackOverlay else { return }
        let coords = route.coordinates
        guard coords.count > 1 else { return }

        // 全轨迹共用画面中心的线宽。远处瓦片的 zoomScale 更小，
        // 再除一次会把还没跑到的路段画成一条宽带。
        // 线宽略加粗：色带按速度分段绘制，过细时相邻band 之间会露出缝隙，
        // 视觉上像出现了并行的第二条线。
        let core = 5.2 * max(mapPointsPerScreenPoint, 0.00001)
        let points = coords.map { point(for: MKMapPoint($0)) }

        func connected(_ index: Int) -> Bool {
            index >= 0 && index < coords.count - 1 && !route.breaks.contains(index + 1)
        }

        context.setShouldAntialias(true)
        context.setAllowsAntialiasing(true)
        // 圆头 + 圆角：相邻速度色带在接缝处自然重叠，不会露出底图裂隙
        context.setLineCap(.round)
        context.setLineJoin(.round)

        var i = 0
        while i < coords.count - 1 {
            guard connected(i) else {
                i += 1
                continue
            }
            let tone = Self.tone(at: i, route: route)
            var end = i + 1
            while end < coords.count - 1, connected(end),
                  Self.tone(at: end, route: route) == tone {
                end += 1
            }
            context.setStrokeColor(ReplayMap.Coordinator.palette[tone].cgColor)
            context.setLineWidth(core)
            context.beginPath()
            context.move(to: points[i])
            for k in (i + 1)...end {
                context.addLine(to: points[k])
            }
            context.strokePath()
            i = end
        }
    }

    static func tone(at index: Int, route: ReplayTrackOverlay) -> Int {
        toneIndex(speed(at: index, route: route), maxSpeed: route.maxSpeed)
    }

    private static func speed(at index: Int, route: ReplayTrackOverlay) -> Double {
        guard index >= 0, index < route.speeds.count else { return 0 }
        let next = min(index + 1, route.speeds.count - 1)
        return max(route.speeds[index], route.speeds[next])
    }

    private static func toneIndex(_ value: Double, maxSpeed: Double) -> Int {
        let ratio = min(max(value / maxSpeed, 0), 1)
        if ratio < 0.22 { return 0 }
        if ratio < 0.42 { return 1 }
        if ratio < 0.62 { return 2 }
        if ratio < 0.82 { return 3 }
        return 4
    }
}

// MARK: - 回放光标：速度气泡，0 显示「静止」

final class ReplayCursorAnnotation: MKPointAnnotation {
    var speed: Double = 0
    var heading: CLLocationDirection = 0
}

final class ReplayCursorView: MKAnnotationView {
    static let reuseID = "replay-cursor"
    private static let dotSize: CGFloat = 14
    private static let model3DSize = CGSize(width: 150, height: 110)
    /// GLB 车模默认朝向偏移：setYaw 走 -90° 车头前后反，+90° 才对准轨迹（b62 实测）
    private static let modelYawBias: CLLocationDirection = 90
    /// 每个模型文件的朝向残差：截图实锤直线行驶车头偏右约 5°（顺时针），
    /// 正值 = 屏幕上逆时针修正。换模型文件若歪的方向/幅度不同，调这里。
    private static let modelYawTrim: CLLocationDirection = 8

    private let bubble = UILabel()
    private let dot = UIView()
    private let sceneView = SCNView()
    private var web: ReplayMapGLBView?
    private var yawNode: SCNNode?
    private var attachedScene: SCNScene?
    private var requestedGLB: URL?
    private var shownHeading: CLLocationDirection?
    private var idleSince: CFTimeInterval?
    private var showing3D = false

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        clipsToBounds = false
        zPriority = .max
        displayPriority = .required
        collisionMode = .none
        frame = CGRect(x: 0, y: 0, width: Self.dotSize, height: Self.dotSize)
        centerOffset = .zero

        bubble.font = .systemFont(ofSize: 11, weight: .bold)
        bubble.textColor = .white
        bubble.textAlignment = .center
        bubble.layer.cornerRadius = 8
        bubble.layer.masksToBounds = true

        dot.backgroundColor = UIColor(red: 0.12, green: 0.48, blue: 1.0, alpha: 1)
        dot.layer.cornerRadius = Self.dotSize / 2
        dot.layer.borderWidth = 2.5
        dot.layer.borderColor = UIColor.white.cgColor
        dot.frame = bounds

        sceneView.backgroundColor = .clear
        sceneView.isOpaque = false
        sceneView.layer.isOpaque = false
        sceneView.autoenablesDefaultLighting = false
        sceneView.antialiasingMode = .multisampling4X
        sceneView.allowsCameraControl = false
        sceneView.isUserInteractionEnabled = false
        sceneView.rendersContinuously = true
        sceneView.preferredFramesPerSecond = 60
        sceneView.isHidden = true

        addSubview(dot)
        addSubview(sceneView)
        addSubview(bubble)
        apply(speed: 0)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(
        speed: Double,
        modelScene: SCNScene? = nil,
        glbFile: URL? = nil,
        use3D: Bool = false,
        heading: CLLocationDirection = 0,
        mapHeading: CLLocationDirection = 0,
        playing: Bool = false,
        progress: Double = 0,
        lockHeading: Bool = false
    ) {
        // 还没点播放（进度在起点）不显示速度气泡，更不会标「静止」
        let awaitingPlay = !playing && progress < 0.02
        if awaitingPlay {
            idleSince = nil
            bubble.isHidden = true
        } else {
            bubble.isHidden = false
            let now = CACurrentMediaTime()
            if playing, speed < 1.2 {
                if idleSince == nil { idleSince = now }
            } else {
                idleSince = nil
            }
            let idle = playing && (idleSince.map { now - $0 >= 0.7 } ?? false)
            let text = idle ? "静止" : String(format: "%.0f km/h", speed)
            if bubble.text != text {
                bubble.text = text
            }
            bubble.backgroundColor = idle
                ? UIColor(red: 0.39, green: 0.45, blue: 0.53, alpha: 0.94)
                : UIColor(red: 0.12, green: 0.48, blue: 1.0, alpha: 0.94)
        }
        let textSize = bubble.sizeThatFits(CGSize(width: 120, height: 20))
        let width = max(44, textSize.width + 14)

        showing3D = use3D
        let showModel = use3D && (glbFile != nil || modelScene != nil)
        // 暂停时不再 60fps 连续渲染（SHL-22）：播放或交互时才连续渲染
        sceneView.rendersContinuously = showModel && modelScene != nil && glbFile == nil && playing
        if showModel {
            bounds = CGRect(origin: .zero, size: Self.model3DSize)
            if let glbFile {
                sceneView.isHidden = true
                sceneView.isPlaying = false
                attachGLB(glbFile)
                web?.isHidden = false
                web?.frame = bounds
                updateModelVisibility()
                pointGLB(heading: heading, mapHeading: mapHeading, lock: lockHeading)
            } else if let modelScene {
                attachScene(modelScene)
                sceneView.isHidden = false
                sceneView.frame = bounds
                web?.isHidden = true
                sceneView.isPlaying = playing
                updateModelVisibility()
                pointScene(heading: heading, mapHeading: mapHeading, lock: lockHeading)
            }
        } else {
            shownHeading = nil
            sceneView.isHidden = true
            sceneView.isPlaying = false
            web?.isHidden = true
            bounds = CGRect(x: 0, y: 0, width: Self.dotSize, height: Self.dotSize)
            updateModelVisibility()
        }
        dot.frame = CGRect(x: bounds.midX - Self.dotSize / 2, y: bounds.midY - Self.dotSize / 2,
                           width: Self.dotSize, height: Self.dotSize)
        bubble.frame = CGRect(x: bounds.midX - width / 2, y: -24, width: width, height: 20)
    }

    /// 只负责蓝点与气泡偏移的可见性。不再有任何「车模准备状态」上报。
    private func updateModelVisibility() {
        dot.isHidden = showing3D
        centerOffset = showing3D ? CGPoint(x: 0, y: -18) : .zero
    }

    private func attachScene(_ scene: SCNScene) {
        guard attachedScene !== scene else { return }
        attachedScene = scene
        sceneView.scene = scene
        yawNode = scene.rootNode.childNode(withName: "replay-yaw", recursively: false)
        sceneView.pointOfView = scene.rootNode.childNode(withName: "replay-cam", recursively: false)
    }

    private func attachGLB(_ file: URL) {
        guard requestedGLB != file else { return }
        requestedGLB = file
        web?.removeFromSuperview()
        let view = ReplayMapGLBPool.borrow(file)
        view.isHidden = false
        insertSubview(view, belowSubview: bubble)
        web = view
    }

    private func screenHeading(
        heading: CLLocationDirection,
        mapHeading: CLLocationDirection,
        lock: Bool
    ) -> CLLocationDirection {
        var screen = heading - mapHeading
        while screen < 0 { screen += 360 }
        while screen >= 360 { screen -= 360 }
        if lock || shownHeading == nil {
            shownHeading = screen
            return screen
        }
        let from = shownHeading ?? screen
        var delta = screen - from
        while delta > 180 { delta -= 360 }
        while delta < -180 { delta += 360 }
        let next = from + delta * 0.22
        var wrapped = next
        while wrapped < 0 { wrapped += 360 }
        while wrapped >= 360 { wrapped -= 360 }
        shownHeading = wrapped
        return wrapped
    }

    /// 车头对准轨迹方向；气泡不转。追车时不再二次滤波，避免和镜头抢朝向。
    private func pointScene(heading: CLLocationDirection, mapHeading: CLLocationDirection, lock: Bool) {
        let wrapped = screenHeading(heading: heading, mapHeading: mapHeading, lock: lock)
            + Self.modelYawBias + Self.modelYawTrim
        SCNTransaction.begin()
        SCNTransaction.animationDuration = lock ? 0 : 0.08
        yawNode?.eulerAngles.y = -Float(wrapped * .pi / 180)
        SCNTransaction.commit()
    }

    private func pointGLB(heading: CLLocationDirection, mapHeading: CLLocationDirection, lock: Bool) {
        let wrapped = screenHeading(heading: heading, mapHeading: mapHeading, lock: lock) + Self.modelYawBias + Self.modelYawTrim
        // Rotate the actual model, leaving the bubble and WebView upright.
        web?.setYaw(wrapped)
    }
}

/// 回放地图 GLB：按文件常驻，进回放不再重新 parse；换车（换文件）才重建。
enum ReplayMapGLBPool {
    private static var views: [String: ReplayMapGLBView] = [:]
    private static var order: [String] = []

    static func borrow(_ file: URL) -> ReplayMapGLBView {
        let key = file.path
        if let existing = views[key], existing.superview == nil {
            return existing
        }
        let view = ReplayMapGLBView.make()
        view.loadGLB(file)
        if views[key]?.superview != nil { return view }
        views[key] = view
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > 2, let old = order.first {
            order.removeFirst()
            views.removeValue(forKey: old)
        }
        return view
    }
}

/// 地图上的 GLB 车模与首页共享渲染器，通过独立 scheme 加载。
final class ReplayMapGLBView: WKWebView, WKNavigationDelegate {
    private static let mapScheme = "jhmap3d"

    private let schemeHandler: ModelSchemeHandler
    private var loadedFile: URL?
    private var lastYaw = Double.nan
    private var desiredYaw = 0.0

    static func make() -> ReplayMapGLBView {
        let handler = ModelSchemeHandler()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: mapScheme)
        let view = ReplayMapGLBView(handler: handler, configuration: config)
        view.navigationDelegate = view
        return view
    }

    private init(handler: ModelSchemeHandler, configuration: WKWebViewConfiguration) {
        self.schemeHandler = handler
        super.init(frame: .zero, configuration: configuration)
        isOpaque = false
        backgroundColor = .clear
        underPageBackgroundColor = .clear
        isUserInteractionEnabled = false
        scrollView.isScrollEnabled = false
        scrollView.backgroundColor = .clear
        scrollView.bounces = false
        scrollView.contentInsetAdjustmentBehavior = .never
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func loadGLB(_ file: URL) {
        guard loadedFile != file else { return }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              GLBContainer.isValidHeader(Data(data.prefix(12)), fileSize: data.count) else {
            return
        }
        loadedFile = file
        lastYaw = .nan
        // token 化路径：与车辆页同理，避免 WKWebView 共享缓存串台（换车后地图车模不变）
        let token = String(UUID().uuidString.prefix(8)).lowercased()
        schemeHandler.replace(token: token, glb: data, extra: ModelViewerAsset.shared.webResources)
        let html = ModelViewerAsset.html(interactive: false, autoRotate: false, replay: true)
        let base = URL(string: "\(Self.mapScheme)://local/\(token)/index.html")!
        loadHTMLString(html, baseURL: base)
    }

    func setYaw(_ degrees: Double) {
        desiredYaw = degrees
        guard lastYaw.isNaN || abs(degrees - lastYaw) > 0.6 else { return }
        lastYaw = degrees
        evaluateJavaScript("window.jhSetYaw && window.jhSetYaw(\(degrees))", completionHandler: nil)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let paused = window == nil
        evaluateJavaScript("window.jhSetPaused && window.jhSetPaused(\(paused))", completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // 不再维护车模状态：加载失败不阻塞回放，也不显示任何状态提示。
    }

    /// 挂后台 WebContent 进程被回收时，地图上的立体车会消失；回来立即重载
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let file = loadedFile else { return }
        loadedFile = nil
        loadGLB(file)
    }
}
