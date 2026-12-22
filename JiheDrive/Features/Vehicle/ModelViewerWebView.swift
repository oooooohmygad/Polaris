import SwiftUI
import UIKit
import WebKit

/// WKWebView 子类：进入视图层级后把外层 SwiftUI 滚动视图的 pan 挂上「必须先失败」依赖。
/// 首页整页滚动后主视觉进了 ScrollView——外层 pan 一起手就取消 WKWebView 的触摸，
/// JS 收不到 touchmove，OrbitControls 转不动（"3D 拖不动"根因）。
/// 挂上依赖后：触摸落在车模上 → 3D 旋转优先、页面不滚；触摸在别处不影响滚动。
final class ModelWebView: WKWebView {
    var onEnterHierarchy: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onEnterHierarchy?() }
    }
}

/// 用 model-viewer 渲染 GLB 车模（与安卓版同一套资源与相机参数）。
/// GLB 通过自定义 scheme 提供，避免 file:// 的跨域限制。
struct ModelViewerWebView: UIViewRepresentable {
    let glbFile: URL
    var reuseKey: String = ""
    var interactive: Bool = true
    var autoRotate: Bool = false
    var resetToken: Int = 0
    /// 首页第一次显示时，在 WebView 内启动入场动画。
    var playEntrance: Bool = false
    /// 页面不在前台时置 false：暂停渲染，翻页不吃 WebGL
    var active: Bool = true
    var lightsOn: Bool? = nil        // 全车灯（不含转向灯）：深色主题 true / 浅色 false
    var isDark: Bool = false         // 深色主题：入场车道/风线配色随主题切换
    /// 大灯光锥仰角 0~100（大灯调节页专用）：0 明显下压 → 100 抬升过水平
    var beamPercent: Int? = nil
    /// 模型水平偏移（米，默认视角下 +x 画面向右）：大灯页把车靠右，光束朝左侧留出可视空间
    var modelOffsetX: Double = 0
    /// 相机初始距离（米），0 用默认 4.35；拉远可看到更长光束
    var cameraDistance: Double = 0
    var onDrag: ((Bool) -> Void)? = nil
    var onOrbitChanged: ((Bool) -> Void)? = nil
    var onReady: (() -> Void)? = nil
    var onLoading: (() -> Void)? = nil
    var onFailure: (() -> Void)? = nil
    var seatOpen: Bool = false       // 坐垫目标状态
    var seatToken: Int = 0           // 每次变更 +1 触发下发
    var onSeatDebug: ((String) -> Void)? = nil        // 坐垫挂载诊断（真机排查"点了没反应"）
    var onSeatChange: ((Bool) -> Void)? = nil        // JS 即时回传坐垫开关状态
    var onSeatProgress: ((Double) -> Void)? = nil    // 0~1 开合进度
    /// 完全独立实例：不进共享池（石栏大灯页专用——beam/灯光状态绝不影响车辆首页的模型实例）
    var isolated: Bool = false

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.reuseKey = isolated ? "" : reuseKey
        context.coordinator.onDrag = onDrag
        context.coordinator.onOrbitChanged = onOrbitChanged
        context.coordinator.onReady = onReady
        context.coordinator.onLoading = onLoading
        context.coordinator.onFailure = onFailure
        context.coordinator.onSeatDebug = onSeatDebug
        context.coordinator.onSeatChange = onSeatChange
        context.coordinator.onSeatProgress = onSeatProgress
        context.coordinator.resetToken = resetToken
        context.coordinator.playEntrance = playEntrance
        context.coordinator.active = active
        context.coordinator.desiredLightsOn = lightsOn
        context.coordinator.desiredDark = isDark
        context.coordinator.desiredBeamPercent = beamPercent
        context.coordinator.modelOffsetX = modelOffsetX
        context.coordinator.cameraDistance = cameraDistance
        context.coordinator.desiredSeatOpen = seatOpen
        context.coordinator.desiredSeatToken = seatToken

        if !isolated, let pooled = ModelViewerPool.view(for: reuseKey) {
            pooled.removeFromSuperview()
            Self.clearWebChrome(pooled)
            bind(pooled, context: context)
            let token = ModelViewerPool.token(for: reuseKey)
            if !ModelViewerPool.isStale(reuseKey),
               let token, ModelSchemeHandler.shared.contains(token: token),
               ModelViewerPool.file(for: reuseKey) == glbFile {
                // 预热中的页面也可以接管，挂到窗口后由 jhWake 为当前尺寸重绘。
                context.coordinator.adopt(glbFile, token: token, interactive: interactive, autoRotate: autoRotate)
                context.coordinator.applyDesired(pooled, force: true) // 复用页补发坐垫/灯光状态
            } else {
                context.coordinator.load(into: pooled, glbFile: glbFile, interactive: interactive, autoRotate: autoRotate, force: true)
            }
            return pooled
        }

        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.userContentController.add(context.coordinator, name: "orbit")
        configuration.setURLSchemeHandler(context.coordinator.scheme, forURLScheme: ModelSchemeHandler.scheme)

        let view = ModelWebView(frame: .zero, configuration: configuration)
        Self.clearWebChrome(view)
        view.clipsToBounds = false
        view.scrollView.clipsToBounds = false
        view.scrollView.isScrollEnabled = false
        view.scrollView.bounces = false
        view.scrollView.delaysContentTouches = false
        view.scrollView.canCancelContentTouches = false
        view.isUserInteractionEnabled = interactive
        view.navigationDelegate = context.coordinator
        installGestures(on: view, coordinator: context.coordinator)
        context.coordinator.load(into: view, glbFile: glbFile, interactive: interactive, autoRotate: autoRotate)
        if !isolated {
            ModelViewerPool.store(view, for: reuseKey, file: glbFile)
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        Self.clearWebChrome(view)
        view.isUserInteractionEnabled = interactive
        context.coordinator.onDrag = onDrag
        context.coordinator.onOrbitChanged = onOrbitChanged
        context.coordinator.onReady = onReady
        context.coordinator.onLoading = onLoading
        context.coordinator.onFailure = onFailure
        context.coordinator.onSeatDebug = onSeatDebug
        context.coordinator.onSeatChange = onSeatChange
        context.coordinator.onSeatProgress = onSeatProgress
        context.coordinator.desiredLightsOn = lightsOn
        context.coordinator.desiredDark = isDark
        context.coordinator.desiredBeamPercent = beamPercent
        context.coordinator.modelOffsetX = modelOffsetX
        context.coordinator.cameraDistance = cameraDistance
        context.coordinator.desiredSeatOpen = seatOpen
        context.coordinator.desiredSeatToken = seatToken
        context.coordinator.applyDesired(view, force: false) // 状态变化即时下发（token 变化触发）
        context.coordinator.activeView = view
        context.coordinator.installCaptureMonitor()
        context.coordinator.installForegroundMonitor()
        let tokenExpired = context.coordinator.documentToken
            .map { !ModelSchemeHandler.shared.contains(token: $0) } ?? false
        if context.coordinator.currentFile != glbFile || tokenExpired {
            context.coordinator.load(into: view, glbFile: glbFile, interactive: interactive, autoRotate: autoRotate, force: true)
        }
        if context.coordinator.resetToken != resetToken {
            context.coordinator.resetToken = resetToken
            view.evaluateJavaScript("window.jhResetOrbit && window.jhResetOrbit()", completionHandler: nil)
        }
        let entranceChanged = context.coordinator.playEntrance != playEntrance
        context.coordinator.playEntrance = playEntrance
        if context.coordinator.active != active || entranceChanged {
            context.coordinator.active = active
            context.coordinator.wake(view)
            // 暂停期间（切到其他 Tab）主题切换下发的灯光状态从未渲染过：
            // 恢复前台时强制补发全部期望状态（灯光/坐垫/光束均幂等），杜绝深浅色切换后近光不灭
            if active { context.coordinator.applyDesired(view, force: true) }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.activeView = nil
        coordinator.onReady = nil
        coordinator.onLoading = nil
        coordinator.onFailure = nil
        (uiView as? ModelWebView)?.onEnterHierarchy = nil
        uiView.evaluateJavaScript("window.jhSetPaused && window.jhSetPaused(true)", completionHandler: nil)
        uiView.removeFromSuperview()
    }

    /// WebKit 默认白底会盖住主题舞台；每次挂上/复用都清掉。
    static func clearWebChrome(_ view: WKWebView) {
        view.isOpaque = false
        view.backgroundColor = .clear
        view.underPageBackgroundColor = .clear
        view.scrollView.isOpaque = false
        view.scrollView.backgroundColor = .clear
        view.scrollView.indicatorStyle = .white
    }

    private func bind(_ view: WKWebView, context: Context) {
        Self.clearWebChrome(view)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "orbit")
        view.configuration.userContentController.add(context.coordinator, name: "orbit")
        view.navigationDelegate = context.coordinator
        view.isUserInteractionEnabled = interactive
        installGestures(on: view, coordinator: context.coordinator)
    }

    private func installGestures(on view: WKWebView, coordinator: Coordinator) {
        view.gestureRecognizers?.forEach { rec in
            if rec is UIPanGestureRecognizer || rec is UITapGestureRecognizer {
                view.removeGestureRecognizer(rec)
            }
        }
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleOuterPan(_:)))
        pan.cancelsTouchesInView = false
        pan.delegate = coordinator
        view.addGestureRecognizer(pan)
        coordinator.modelPan = pan

        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        tap.numberOfTapsRequired = 2
        tap.cancelsTouchesInView = false
        tap.delegate = coordinator
        view.addGestureRecognizer(tap)

        // 链接外层滚动视图：makeUIView 时视图还没进层级，等 didMoveToWindow 再找
        if let modelView = view as? ModelWebView {
            modelView.onEnterHierarchy = { [weak modelView, weak coordinator] in
                guard let modelView, let coordinator else { return }
                coordinator.wake(modelView)
                guard let pan = coordinator.modelPan else { return }
                var node: UIView? = modelView
                while let parent = node?.superview {
                    node = parent
                    if let outer = parent as? UIScrollView {
                        // 触摸在车模上时外层滚动必须等本 pan 失败——本 pan 任何位移都会起手，
                        // 于是页面不滚、JS 触摸不被取消，OrbitControls 正常接管
                        coordinator.linkedOuterScroll = outer
                        outer.panGestureRecognizer.require(toFail: pan)
                        break
                    }
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, UIGestureRecognizerDelegate, WKScriptMessageHandler {
        let scheme = ModelSchemeHandler.shared
        weak var activeView: WKWebView?
        private var captureObserver: NSObjectProtocol?
        private var foregroundObserver: NSObjectProtocol?
        deinit {
            if let captureObserver { NotificationCenter.default.removeObserver(captureObserver) }
            if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        }

        /// 回前台兜底：WebKit 从后台恢复后可能不再派发 rAF（入场动画卡在起点/画面冻住）。
        /// didBecomeActive 时重新 wake 一次，让 JS 强制重排并巡检 rAF 是否复活
        func installForegroundMonitor() {
            guard foregroundObserver == nil else { return }
            foregroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, let view = self.activeView, view.window != nil else { return }
                self.wake(view)
                self.applyDesired(view, force: true)
            }
        }

        /// 录屏/投屏状态变化 → 通知 JS 降采样，给捕获编码管线让 GPU
        func installCaptureMonitor() {
            guard captureObserver == nil else { return }
            captureObserver = NotificationCenter.default.addObserver(
                forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main
            ) { [weak self] note in
                let captured = (note.object as? UIScreen)?.isCaptured ?? UIScreen.main.isCaptured
                self?.activeView?.evaluateJavaScript(
                    "window.jhSetCapture && window.jhSetCapture(\(captured))",
                    completionHandler: nil
                )
            }
        }

        var onDrag: ((Bool) -> Void)?
        var onOrbitChanged: ((Bool) -> Void)?
        var onReady: (() -> Void)?
        var onLoading: (() -> Void)?
        var onFailure: (() -> Void)?
        var onSeatDebug: ((String) -> Void)?
        var onSeatChange: ((Bool) -> Void)?
        var onSeatProgress: ((Double) -> Void)?
        var resetToken = 0
        var playEntrance = false
        private let presentationID = UUID().uuidString
        var active = true
        var reuseKey = ""
        var desiredLightsOn: Bool?
        var desiredDark = false
        var desiredBeamPercent: Int?
        /// 模型水平偏移 / 相机初始距离（大灯调节页用，普通页面为 0）
        var modelOffsetX: Double = 0
        var cameraDistance: Double = 0
        var desiredSeatOpen: Bool = false
        var desiredSeatToken: Int = 0
        private var appliedLights: Bool?
        private var appliedDark: Bool?
        private var appliedBeam: Int?
        private var appliedSeatToken: Int?
        private var appliedSeatOpen: Bool?
        private var loadedFile: URL?
        private var loadedInteractive: Bool?
        private var loadedOffsetX: Double = 0
        private var loadedCameraDistance: Double = 0
        private var loadedAutoRotate = false
        private var navigation: WKNavigation?
        private(set) var documentToken: String?
        var currentFile: URL? { loadedFile }
        /// 车模区 pan（require(toFail:) 的依赖方，页面滚动须让它先失败）
        var modelPan: UIPanGestureRecognizer?
        /// 外层宿主滚动视图（首页整页滚动/弹层 ScrollView），兜底转发时用
        weak var linkedOuterScroll: UIScrollView?

        /// 坐垫/灯光状态即时下发；force=true 用于页面就绪/复用后补发
        func applyDesired(_ view: WKWebView, force: Bool) {
            if force || appliedLights != desiredLightsOn {
                appliedLights = desiredLightsOn
                if let on = desiredLightsOn {
                    view.evaluateJavaScript("window.jhSetLights && window.jhSetLights(\(on))", completionHandler: nil)
                }
            }
            if force || appliedDark != desiredDark {
                appliedDark = desiredDark
                view.evaluateJavaScript("window.jhSetDark && window.jhSetDark(\(desiredDark))", completionHandler: nil)
            }
            if force || appliedBeam != desiredBeamPercent {
                appliedBeam = desiredBeamPercent
                if let p = desiredBeamPercent {
                    view.evaluateJavaScript("window.jhSetBeamAngle && window.jhSetBeamAngle(\(p))", completionHandler: nil)
                }
            }
            // 坐垫开合除了 token 还看 seatOpen 本身：乐观开盖（点击「打开坐垫」）只翻状态不一定带 token，
            // 只认 token 会把开坐垫指令漏下发给模型 → 图标显示已打开、车模坐垫仍合着
            if force || appliedSeatToken != desiredSeatToken || appliedSeatOpen != desiredSeatOpen {
                appliedSeatToken = desiredSeatToken
                appliedSeatOpen = desiredSeatOpen
                view.evaluateJavaScript("window.jhSetSeat && window.jhSetSeat(\(desiredSeatOpen))", completionHandler: nil)
                reportSeatDebug(view)
            }
        }

        /// 回读坐垫挂载状态（pivot 是否建立、命中哪个节点）
        func reportSeatDebug(_ view: WKWebView) {
            guard let onSeatDebug else { return }
            view.evaluateJavaScript(
                "JSON.stringify(window.jhSeatDebug ? window.jhSeatDebug() : {pivot:false,node:'no-fn'})"
            ) { value, _ in
                if let text = value as? String { onSeatDebug(text) }
            }
        }

        func adopt(_ glbFile: URL, token: String, interactive: Bool, autoRotate: Bool) {
            loadedFile = glbFile
            loadedInteractive = interactive
            loadedAutoRotate = autoRotate
            documentToken = token
        }

        func wake(_ view: WKWebView) {
            let paused = !active || view.window == nil
            // 页面在录屏期间加载/唤醒也要立刻降采样，不能等下一次 capturedDidChange
            let captured = UIScreen.main.isCaptured
            view.evaluateJavaScript(
                "window.jhSetPaused && window.jhSetPaused(\(paused)); window.jhSetCapture && window.jhSetCapture(\(captured)); if (!\(paused)) { window.jhWake && window.jhWake('\(presentationID)', \(playEntrance)); window.jhResume && window.jhResume(); }",
                completionHandler: nil
            )
        }

        @objc func handleOuterPan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                onDrag?(true)
                // 兜底：外层滚动 pan 抢到手势时（require(toFail:) 未生效的环境），
                // JS 侧触摸已被取消，直接把位移转发给 JS 驱动相机，车模至少能转。
                // 正常路径触摸不被取消，OrbitControls 原生接管，不走这里。
                if let outer = linkedOuterScroll,
                   outer.panGestureRecognizer.state == .began || outer.panGestureRecognizer.state == .changed,
                   let view = gesture.view as? WKWebView {
                    let t = gesture.translation(in: view)
                    gesture.setTranslation(.zero, in: view)
                    if t.x != 0 || t.y != 0 {
                        view.evaluateJavaScript(
                            "window.jhOrbitDelta && window.jhOrbitDelta(\(t.x),\(t.y))",
                            completionHandler: nil
                        )
                    }
                }
            default:
                onDrag?(false)
            }
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let view = gesture.view as? WKWebView else { return }
            view.evaluateJavaScript("window.jhResetOrbit && window.jhResetOrbit()", completionHandler: nil)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func load(into view: WKWebView, glbFile: URL, interactive: Bool, autoRotate: Bool, force: Bool = false) {
            // 偏移/相机距离也是加载参数：变化时同样需要重载
            guard force || loadedFile != glbFile || loadedInteractive != interactive
                    || loadedOffsetX != modelOffsetX || loadedCameraDistance != cameraDistance else { return }
            let previousToken = documentToken ?? ModelViewerPool.token(for: reuseKey)
            let token = UUID().uuidString.lowercased()
            adopt(glbFile, token: token, interactive: interactive, autoRotate: autoRotate)
            navigation = nil
            ModelViewerPool.clearStale(reuseKey)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.documentToken == token else { return }
                self.onLoading?()
            }
            guard let data = try? Data(contentsOf: glbFile, options: .mappedIfSafe),
                  data.count > 1024,
                  let script = ModelViewerAsset.shared.scriptData else {
                documentToken = nil
                fail()
                return
            }
            loadedOffsetX = modelOffsetX
            loadedCameraDistance = cameraDistance
            ModelViewerPool.remember(file: glbFile, for: reuseKey)
            var extra: [String: (data: Data, mime: String)] = [:]
            if let d = ModelViewerAsset.shared.threeData { extra["/three.module.min.js"] = (d, "text/javascript") }
            if let d = ModelViewerAsset.shared.gltfLoaderData { extra["/GLTFLoader.js"] = (d, "text/javascript") }
            if let d = ModelViewerAsset.shared.orbitControlsData { extra["/OrbitControls.js"] = (d, "text/javascript") }
            if let d = ModelViewerAsset.shared.rgbeLoaderData { extra["/RGBELoader.js"] = (d, "text/javascript") }
            if let d = ModelViewerAsset.shared.neutralHdrData { extra["/neutral.hdr"] = (d, "application/octet-stream") }
            if let d = ModelViewerAsset.shared.roomEnvironmentData { extra["/RoomEnvironment.js"] = (d, "text/javascript") }
            if let d = ModelViewerAsset.shared.bufferUtilsData { extra["/BufferGeometryUtils.js"] = (d, "text/javascript") }
            // 每次加载用唯一 token 子路径：所有页面曾经共用 jhmodel://local/model.glb，
            // WKWebView 的 URL 缓存跨实例共享，切车后新页面拉 model.glb 会命中
            // 上一台车的缓存响应——表现为"切车后 3D 还是第一台车的模型"。
            // token 化后每台车的资源 URL 都不同，缓存永不串台。
            scheme.replace(token: token, retiring: previousToken, glb: data, script: script, extra: extra,
                           pinToken: !reuseKey.isEmpty)
            ModelViewerPool.rememberToken(token, for: reuseKey)

            let html = ModelViewerAsset.html(
                interactive: interactive,
                autoRotate: autoRotate,
                token: token,
                modelOffsetX: modelOffsetX,
                cameraDistance: cameraDistance,
                fitHero: reuseKey.hasPrefix("hero-")
            )
            let base = URL(string: "\(ModelSchemeHandler.scheme)://local/\(token)/index.html")!
            navigation = view.loadHTMLString(html, baseURL: base)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard self.navigation == nil || self.navigation === navigation else { return }
            applyDesired(webView, force: true)
            wake(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard self.navigation == nil || self.navigation === navigation,
                  (error as NSError).code != NSURLErrorCancelled else { return }
            fail()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.webView(webView, didFail: navigation, withError: error)
        }

        private func fail() {
            ModelViewerPool.markStale(reuseKey)
            let failedToken = documentToken
            DispatchQueue.main.async { [weak self] in
                guard let self, self.documentToken == failedToken else { return }
                self.onFailure?()
            }
        }

        /// WebContent 被系统回收时重建页面，离屏的实例在下次取出时重建。
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ModelViewerPool.markStale(reuseKey)
            guard let loadedFile, let loadedInteractive else { return }
            if (webView as? ModelWebView)?.onEnterHierarchy != nil {
                load(into: webView, glbFile: loadedFile, interactive: loadedInteractive,
                     autoRotate: loadedAutoRotate, force: true)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "orbit" else { return }
            var rotated: Bool?
            var seatOpen: Bool?
            var seatProgress: Double?
            var modelReady = false
            var modelSizeLog: [Double]?
            let token = documentToken
            if let map = message.body as? [String: Any] {
                guard map["token"] as? String == token else { return }
                if (map["failed"] as? Bool) == true {
                    fail()
                    return
                }
                rotated = map["rotated"] as? Bool
                seatOpen = map["seatOpen"] as? Bool
                seatProgress = map["progress"] as? Double
                modelReady = (map["ready"] as? Bool) == true && (map["presentation"] as? String) == presentationID
                modelSizeLog = map["size"] as? [Double]
            } else if let flag = message.body as? Bool {
                rotated = flag
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.documentToken == token else { return }
                if let s = modelSizeLog, s.count >= 3 {
                    NSLog("[ModelViewer] glb size \(s[0]) x \(s[1]) x \(s[2]) (token \((token ?? "-").prefix(8)))")
                }
                if modelReady, self.active, message.webView?.window != nil {
                    self.onReady?()
                    // 模型就绪后回读坐垫挂载状态（真机排查"点了模型不动"）
                    if let view = message.webView { self.reportSeatDebug(view) }
                }
                if let seatProgress { self.onSeatProgress?(seatProgress) }
                if let seatOpen { self.onSeatChange?(seatOpen) }
                if let rotated { self.onOrbitChanged?(rotated) }
            }
        }
    }
}

/// 同一 VIN 复用 WKWebView，切页/刷新不再重新解析 GLB
enum ModelViewerPool {
    private static var views: [String: WKWebView] = [:]
    private static var files: [String: URL] = [:]
    /// WebContent 进程被回收的复用视图，取出时必须强制重载
    private static var staleKeys: Set<String> = []

    static func view(for key: String) -> WKWebView? {
        guard !key.isEmpty else { return nil }
        return views[key]
    }

    static func file(for key: String) -> URL? {
        guard !key.isEmpty else { return nil }
        return files[key]
    }

    static func markStale(_ key: String) {
        guard !key.isEmpty else { return }
        staleKeys.insert(key)
    }

    static func isStale(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        return staleKeys.contains(key)
    }

    static func clearStale(_ key: String) {
        guard !key.isEmpty else { return }
        staleKeys.remove(key)
    }

    static func remember(file: URL, for key: String) {
        guard !key.isEmpty else { return }
        files[key] = file
    }

    private static var tokens: [String: String] = [:]

    static func token(for key: String) -> String? {
        guard !key.isEmpty else { return nil }
        return tokens[key]
    }

    static func rememberToken(_ token: String, for key: String) {
        guard !key.isEmpty else { return }
        tokens[key] = token
    }

    static func store(_ view: WKWebView, for key: String, file: URL? = nil) {
        guard !key.isEmpty else { return }
        views[key] = view
        if let file {
            files[key] = file
        }
    }
}

// MARK: - 资源

enum ModelViewerAsset {
    static let shared = ScriptStore()

    final class ScriptStore {
        let scriptData: Data?              // model-viewer.min.js（地图回放仍用）
        let threeData: Data?               // three.js 自绘 viewer（看车/首页 3D）
        let gltfLoaderData: Data?
        let orbitControlsData: Data?
        let roomEnvironmentData: Data?
        let bufferUtilsData: Data?
        let rgbeLoaderData: Data?          // HDR 环境加载器
        let neutralHdrData: Data?          // 官方 model-viewer neutral 环境贴图

        init() {
            func load(_ name: String, _ ext: String) -> Data? {
                Bundle.main.url(forResource: name, withExtension: ext)
                    .flatMap { try? Data(contentsOf: $0) }
            }
            scriptData = load("model-viewer.min", "js")
            threeData = load("three.module.min", "js")
            gltfLoaderData = load("GLTFLoader", "js")
            orbitControlsData = load("OrbitControls", "js")
            roomEnvironmentData = load("RoomEnvironment", "js")
            bufferUtilsData = load("BufferGeometryUtils", "js")
            rgbeLoaderData = load("RGBELoader", "js")
            neutralHdrData = load("neutral", "hdr")
        }
    }

    /// three.js 自绘 viewer（three r160 + GLTFLoader + OrbitControls + RoomEnvironment）。
    /// 相机参数与原 model-viewer 对齐：orbit 0deg 90deg 4.35m / target 0.02 0.74 / fov 26。
    /// JS 桥：jhSetSeat(坐垫开合) / jhSeatState / jhSetLights(全车灯自发光+近光侧散光扇,不含转向灯) / jhResetOrbit。
    static func html(interactive: Bool, autoRotate: Bool, token: String,
                     modelOffsetX: Double = 0, cameraDistance: Double = 0, fitHero: Bool = false) -> String {
        let camDist = cameraDistance > 0 ? cameraDistance : 4.35
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
        <script type="importmap">
        {"imports": {"three": "./three.module.min.js"}}
        </script>
        <style>
          :root { color-scheme: none; background: transparent; }
          html, body, #viewer {
            margin: 0; padding: 0; width: 100%; height: 100%;
            background: transparent !important; overflow: hidden;
            touch-action: none;
          }
          #viewer canvas {
            display: block; touch-action: none;
            background: transparent !important;
          }
        </style>
        </head>
        <body>
        <div id="viewer"></div>
        <script>
        window.jhPost = (message) => {
          window.webkit?.messageHandlers.orbit?.postMessage({ ...message, token: '\(token)' });
        };
        window.addEventListener('error', (event) => {
          if (event instanceof ErrorEvent || event.target?.id === 'vehicle-renderer') {
            window.jhPost({ failed: true });
          }
        }, true);
        </script>
        <script type="module" id="vehicle-renderer">
        import * as THREE from 'three';
        import { GLTFLoader } from './GLTFLoader.js';
        import { OrbitControls } from './OrbitControls.js';
        import { RGBELoader } from './RGBELoader.js';

        const INTERACTIVE = \(interactive);
        const AUTO_ROTATE = \(autoRotate);
        const FIT_HERO = \(fitHero);
        const host = document.getElementById('viewer');
        const scene = new THREE.Scene();
        scene.background = null; // 透明，露出 SwiftUI 渐变舞台
        // 整车容器：入场动画绕包围盒中心动，gltf.scene 相对它居中
        const carRoot = new THREE.Group();
        scene.add(carRoot);

        const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true, premultipliedAlpha: true });
        renderer.setClearColor(0x000000, 0);
        renderer.setClearAlpha(0);
        renderer.domElement.style.background = 'transparent';
        renderer.toneMapping = THREE.ACESFilmicToneMapping;
        renderer.toneMappingExposure = 1.05;
        renderer.outputColorSpace = THREE.SRGBColorSpace;
        host.appendChild(renderer.domElement);

        // 官方 model-viewer neutral 环境贴图：环境光保持原样（自带几块灯板的效果，
        // 用户明确要求不要动），银色漆等按贴图原样呈现。
        const pmrem = new THREE.PMREMGenerator(renderer);
        let environmentReady = false;
        function finishEnvironment() {
          pmrem.dispose();
          environmentReady = true;
          needsRender = true;
        }
        new RGBELoader().load('neutral.hdr', (hdr) => {
          hdr.mapping = THREE.EquirectangularReflectionMapping;
          scene.environment = pmrem.fromEquirectangular(hdr).texture;
          hdr.dispose();
          finishEnvironment();
        }, undefined, finishEnvironment);

        // 相机与视点同时抬高 0.14：模型在画面里整体下移，避免车顶贴着上边缘
        const MODEL_OFFSET_X = \(modelOffsetX); // 大灯页把车靠右，光束朝左留出可视空间
        const DEFAULT_POS = new THREE.Vector3(0.02, 0.88, \(camDist));
        const DEFAULT_TARGET = new THREE.Vector3(0.02, 0.88, 0);
        const camera = new THREE.PerspectiveCamera(26, 1, 0.1, 100);
        camera.position.copy(DEFAULT_POS);

        const controls = new OrbitControls(camera, renderer.domElement);
        controls.target.copy(DEFAULT_TARGET);
        controls.enableDamping = true;
        controls.dampingFactor = 0.08;
        controls.enablePan = false;
        controls.enableRotate = INTERACTIVE;
        controls.enableZoom = INTERACTIVE;
        const D2R = Math.PI / 180;
        controls.minPolarAngle = 84 * D2R;
        controls.maxPolarAngle = 94 * D2R;
        controls.minDistance = INTERACTIVE ? 2.5 : 4.1;
        controls.maxDistance = INTERACTIVE ? 6.6 : 4.7;
        controls.autoRotate = AUTO_ROTATE;
        controls.autoRotateSpeed = 2.33; // ≈14°/s，对齐原 rotation-per-second

        function post(msg) {
          window.jhPost(msg);
        }

        let needsRender = true;
        controls.addEventListener('change', () => { needsRender = true; });
        controls.addEventListener('start', () => { if (INTERACTIVE) { cancelEntrance(); post({ rotated: true }); } });

        let modelSize = new THREE.Vector3();
        function fitHomeCamera() {
          if (!FIT_HERO || modelSize.x <= 0 || modelSize.y <= 0) return;
          // 以停车姿态的包围盒计算取景距离，同时给近侧车身和画布四边留量。
          const halfFov = Math.tan(THREE.MathUtils.degToRad(camera.fov / 2));
          const requiredX = modelSize.x / 2 / (halfFov * camera.aspect * 0.89);
          const requiredY = (modelSize.y / 2 + Math.abs(DEFAULT_TARGET.y - ENTRANCE_HOME.y)) / (halfFov * 0.81);
          const distance = modelSize.z / 2 + Math.max(requiredX, requiredY);
          const ratio = distance / DEFAULT_POS.z;
          if (ratio === 1) return;
          DEFAULT_POS.z = distance;
          controls.minDistance = distance * 0.50;
          controls.maxDistance = distance * 1.50;
          if (!entranceFrame && !resetFrame) {
            camera.position.sub(controls.target).multiplyScalar(ratio).add(controls.target);
          }
        }

        let viewportWidth = 0;
        let viewportHeight = 0;
        let captureMode = false;
        function resize() {
          const w = host.clientWidth;
          const h = host.clientHeight;
          if (!w || !h) return;
          // 录屏时降低采样率，给 ReplayKit 捕获和编码留出 GPU 时间。
          const ratio = Math.min(window.devicePixelRatio || 1, captureMode ? 2 : 3);
          if (renderer.getPixelRatio() !== ratio) renderer.setPixelRatio(ratio);
          if (w === viewportWidth && h === viewportHeight) {
            needsRender = true;
            return;
          }
          viewportWidth = w;
          viewportHeight = h;
          renderer.setSize(w, h);
          camera.aspect = w / h;
          fitHomeCamera();
          camera.updateProjectionMatrix();
          needsRender = true;
        }
        // 录屏/投屏（ReplayKit 广播也会置 isCaptured）时进一步降采样给编码让路
        window.jhSetCapture = (p) => {
          captureMode = !!p;
          resize();
        };
        window.addEventListener('resize', resize);
        // 容器尺寸变化（弹层档位、首帧布局）也要重排，只靠 window.resize 不够
        if (window.ResizeObserver) new ResizeObserver(resize).observe(host);
        resize();
        // 预热发生在进窗口之前，画布尺寸是占位的；挂上屏幕后再排一次，否则首帧是空的
        window.jhWake = (presentation, playEntrance) => {
          currentPresentation = presentation;
          pendingEntrance = playEntrance && presentation !== playedEntrance ? presentation : null;
          needsRender = true;
          readyPending = true;
        };

        // ---------- 坐垫：挂 SeatPivot 铰链节点，0.6s 缓动开合 ----------
        // 节点名随车型：AE4=FR-Seat-T；AE8=SEAT-Seat-T（与 SEAT-SeatTex-T 同挂 SEAT 组，转父组才整体掀）
        // 车头朝 -x（AE4/AE8 世界坐标实测：大灯/前轮 x<0，尾灯/后轮 x>0），坐垫沿 x 长 0.7~0.8m，
        // 铰链 = 坐垫包围盒前缘(min.x) + 底部(min.y) + 横向中点(z)，绕 z 轴正转尾部上抬。
        const OPEN_ANGLE = 38 * D2R; // 55° 时尾巴前扫过大，观感像坐垫往前飞
        let pivot = null;
        let seatAnim = null;
        let seatTarget = false; // 最近一次 jhSetSeat 的目标，模型就绪前先记下
        let seatNodeName = '';  // 命中的坐垫节点名，空=没找到（诊断用）

        // 兜底搜索：精确名都没有时，取名字含 seat 且体积最大的部件（排除贴图/材质节点）
        function findSeatNode(root) {
          const exact = root.getObjectByName('FR-Seat-T') || root.getObjectByName('SEAT-Seat-T');
          if (exact) return exact;
          let best = null, bestVol = 0;
          root.traverse((o) => {
            const n = String(o.name || '');
            if (!/seat/i.test(n)) return;
            if (/tex|texture|material|mat$|light/i.test(n)) return;
            const box = new THREE.Box3().setFromObject(o);
            if (box.isEmpty()) return;
            const sz = box.getSize(new THREE.Vector3());
            const vol = sz.x * sz.y * sz.z;
            if (vol > bestVol) { bestVol = vol; best = o; }
          });
          return best;
        }

        function setupSeat(root) {
          const node = findSeatNode(root);
          if (!node) { seatNodeName = ''; return; }
          seatNodeName = node.name || '?'
          const seat = (node.name === 'SEAT-Seat-T' && node.parent) ? node.parent : node;
          seat.updateWorldMatrix(true, false);
          const box = new THREE.Box3().setFromObject(seat);
          // 铰链不能放在 bbox 最前缘：坐垫总成前缘伸进踏板区，绕它转整块坐垫会往前扫
          // 30cm+（用户看到"向前移动"）。收到 15% 长度处，前扫收敛到 ~12cm，观感贴近真车。
          const hingeWorld = new THREE.Vector3(
            box.min.x + (box.max.x - box.min.x) * 0.15,
            box.min.y,
            (box.min.z + box.max.z) / 2);
          pivot = new THREE.Object3D();
          pivot.name = 'SeatPivot';
          const parent = seat.parent;
          pivot.position.copy(parent.worldToLocal(hingeWorld.clone()));
          parent.add(pivot);
          parent.remove(seat);
          pivot.add(seat);
          seat.position.sub(pivot.position);
        }

        function applySeat(progress) {
          const t = Math.min(Math.max(progress, 0), 1);
          const e = t < 0.5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2;
          pivot.rotation.z = OPEN_ANGLE * e;
          needsRender = true;
        }
        function driveSeat(want) {
          const from = pivot.rotation.z / OPEN_ANGLE;
          if ((from > 0.05) === want && !seatAnim) return; // 状态一致不重复播
          seatAnim = { from: from, target: want ? 1 : 0, t: 0, report: 0 };
          post({ seatOpen: want, progress: want ? 1 : 0, phase: 'start' }); // 目标状态即时上报
        }
        window.jhSetSeat = (open) => {
          seatTarget = !!open;
          if (!pivot) return; // 模型未就绪：记下目标，setupSeat 后补挂
          driveSeat(seatTarget);
        };
        // 诊断：坐垫是否挂上、命中哪个节点、当前角度，便于真机定位"点了没反应"
        window.jhSeatDebug = () => ({
          pivot: !!pivot,
          node: seatNodeName,
          target: seatTarget,
          degrees: pivot ? +(pivot.rotation.z * 180 / Math.PI).toFixed(1) : null,
          modelReady: !!window.__jhModelReady
        });
        window.jhSeatState = () => {
          if (!pivot) return { ready: false };
          const p = Math.min(Math.max(pivot.rotation.z / OPEN_ANGLE, 0), 1);
          return { ready: true, open: p > 0.05, progress: p };
        };

        // ---------- 灯光：全车灯（不含转向灯）。灯面改自发光 + 近光投真实光域 ----------
        // AE4 / AE8 车模已解包核对，灯节点命名一致：L-LowBeam / L-HighBeam /
        //   L-TailLight / L-BrakeLight / L-TurnSignal-L / L-TurnSignal-R，AE8 另有 L-LightBar / K-Light。
        // 只认真实灯节点名，不用裸 brake/light 关键词猜——旧逻辑会把 FW/RW-BrakeFlange-T（刹车盘）
        //   当成刹车灯，深色主题点灯时刹车盘发红光。刹车盘(flange)与转向灯(turn)一律排除。
        function lampSpec(nodeName) {
          const n = String(nodeName || '').toLowerCase().replace(/[^a-z0-9]/g, '');
          if (!n) return null;
          // 灯节点以 L- / K- 开头；刹车盘 FW/RW-BrakeFlange、转向灯 L-TurnSignal 都不是灯
          if (n.charAt(0) !== 'l' && n.charAt(0) !== 'k') return null;
          if (n.indexOf('flange') >= 0 || n.indexOf('turn') >= 0) return null;
          if (n.indexOf('lightbar') >= 0) return [0xfff2d0, 10];
          if (n.indexOf('brakelight') >= 0) return [0xff1a00, 14];
          if (n.indexOf('taillight') >= 0 || n === 'klight') return [0xff1a00, 8];
          if (n.indexOf('highbeam') >= 0) return [0xffffff, 14];
          if (n.indexOf('lowbeam') >= 0) return [0xfff2d0, 10];
          return null;
        }
        // ---------- 车灯光域：扁宽近光（用户定稿：横向拉伸、竖向有厚度、沿轴渐隐、无地面光斑）----------
        // 双层光锥（外层扁宽渐隐 + 内层光束芯）+ 灯口眩光；地面光斑已按用户要求移除。
        // 车头朝 -x（AE4 实测）；灯口取 L-HighBeam/L-LowBeam 包围盒中心（节点原点≠灯面中心）。
        // 画布是透明背景，AdditiveBlending 会被 alpha 合成吃掉，必须用普通混合。
        let beamDir = new THREE.Vector3(-1, -0.06, 0); // 车辆页默认近光：微下压（≈3.4°，太低/太平都不要），大灯调节页由 jhSetBeamAngle 按高度百分比接管
        let beamGroup = null;
        let beamOrigin = null;
        const beams = { outer: null, core: null, glow: null };
        function makeAxisFadeTexture() { // 锥体轴向渐隐：灯口亮 → 末端淡（ConeGeometry 顶点在灯口）
          const c = document.createElement('canvas');
          c.width = 2; c.height = 64;
          const ctx = c.getContext('2d');
          const g = ctx.createLinearGradient(0, 0, 0, 64);
          g.addColorStop(0, '#ffffff');
          g.addColorStop(1, '#000000');
          ctx.fillStyle = g;
          ctx.fillRect(0, 0, 2, 64);
          return new THREE.CanvasTexture(c);
        }
        function makeRadialTexture() { // 径向渐隐（带 alpha）：灯口眩光用
          const c = document.createElement('canvas');
          c.width = 128; c.height = 128;
          const ctx = c.getContext('2d');
          const g = ctx.createRadialGradient(64, 64, 4, 64, 64, 62);
          g.addColorStop(0, 'rgba(255,255,255,1)');
          g.addColorStop(0.35, 'rgba(255,255,255,0.55)');
          g.addColorStop(1, 'rgba(255,255,255,0)');
          ctx.fillStyle = g;
          ctx.fillRect(0, 0, 128, 128);
          return new THREE.CanvasTexture(c);
        }
        let beamGeo = null, fadeTex = null, radialTex = null;
        function beamAssets() {
          if (beamGeo) return;
          const g = new THREE.ConeGeometry(1, 1, 40, 1, true);
          g.translate(0, -0.5, 0); // 锥顶移到原点，锥体沿 -y 展开
          beamGeo = g;
          fadeTex = makeAxisFadeTexture();
          radialTex = makeRadialTexture();
        }
        function makeBeamCone(opacity) {
          beamAssets();
          const m = new THREE.MeshBasicMaterial({
            color: 0xfff2d0, transparent: true, opacity: opacity,
            alphaMap: fadeTex, blending: THREE.NormalBlending,
            side: THREE.DoubleSide, depthWrite: false
          });
          return new THREE.Mesh(beamGeo, m);
        }
        function makeGlow() {
          beamAssets();
          const m = new THREE.SpriteMaterial({
            color: 0xfff2d0, transparent: true, opacity: 0.5,
            map: radialTex, blending: THREE.NormalBlending, depthWrite: false
          });
          const s = new THREE.Sprite(m);
          s.scale.set(0.42, 0.42, 1);
          return s;
        }
        function aimBeam(cone, from, dir, len, vertical, lateral) {
          cone.scale.set(vertical, len, lateral); // x=竖向厚度 / y=长度 / z=横向宽度（车头朝 -x，旋转后 z 即左右）
          cone.position.copy(from);
          cone.quaternion.setFromUnitVectors(new THREE.Vector3(0, -1, 0), dir.clone().normalize());
        }
        function buildBeam(root) {
          const lampNode = root.getObjectByName('L-HighBeam') || root.getObjectByName('L-LowBeam');
          if (!lampNode) return;
          // 灯口取 L-HighBeam/L-LowBeam 包围盒中心（节点原点≠灯面中心）。
          // 模型已落在停车姿态，更新世界矩阵后再读取灯口位置。
          carRoot.updateMatrixWorld(true);
          beamOrigin = new THREE.Box3().setFromObject(lampNode).getCenter(new THREE.Vector3());
          if (beamGroup) { // 复用页换模型：只更新灯口
            applyBeam();
            return;
          }
          beamGroup = new THREE.Group();
          beamGroup.name = 'HeadBeamFX';
          beams.outer = makeBeamCone(0.30);
          beams.core = makeBeamCone(0.38);
          beams.glow = makeGlow();
          beams.outer.renderOrder = 11;
          beams.core.renderOrder = 12;
          beams.glow.renderOrder = 13;
          beamGroup.add(beams.outer, beams.core, beams.glow);
          beamGroup.visible = false;
          scene.add(beamGroup);
        }
        function applyBeam() {
          needsRender = true;
          if (!beamGroup || !beamOrigin) return;
          // 光束锚在停车位，等车辆入场结束后再显示。
          beamGroup.visible = lightsState && !entranceActive;
          // 开灯不压暗环境光：日间观感一致，光域靠普通混合保证可见
          if (!lightsState) return;
          const dir = beamDir.clone().normalize();
          aimBeam(beams.outer, beamOrigin, dir, 6.0, 0.85, 1.7);  // 扁宽外锥：横向 1.7 / 竖向 0.85（侧看有厚度，不显薄片）
          aimBeam(beams.core, beamOrigin, dir, 5.4, 0.42, 0.85);  // 光束芯：更细更亮
          beams.glow.position.copy(beamOrigin).addScaledVector(dir, 0.07);
        }
        window.jhSetBeamAngle = (p) => {
          const t = Math.min(Math.max(Number(p) || 0, 0), 100) / 100;
          beamDir.y = -0.26 + t * 0.56; // 0% 下压收敛到约15°（不能太低）→ 100% 抬升越过水平线
          beamDir.normalize();
          if (beamGroup && beamOrigin && lightsState) {
            applyBeam(); // 光锥、眩光一起重摆
          }
          needsRender = true;
        };
        const lampMats = [];
        let lightsState = false; // 最近一次 jhSetLights 的目标状态，模型就绪后立即补挂
        let darkState = false; // 最近一次 jhSetDark 的目标状态（车道/风线配色用）
        function applyLights(on) {
          for (const m of lampMats) {
            if (on) {
              m.emissive.setHex(m.userData.onColor);
              m.emissiveIntensity = m.userData.onInt;
            } else {
              m.emissive.setHex(0x000000);
              m.emissiveIntensity = 0;
            }
          }
          applyBeam();
        }
        window.jhSetLights = (on) => {
          lightsState = !!on;
          applyLights(lightsState);
        };
        window.jhSetDark = (d) => {
          darkState = !!d;
          if (darkState === laneTextureDark || !laneTex) return;
          laneTex.dispose();
          laneTex = makeLaneTexture();
          laneTextureDark = darkState;
          if (laneMatRef) { laneMatRef.map = laneTex; laneMatRef.needsUpdate = true; }
          needsRender = true;
        };
        // 调试用：jhLampInfo() 看收集到了哪些灯材质、当前开关状态
        window.jhLampInfo = () => ({ mats: lampMats.map((m) => m.name || 'unnamed'), lights: lightsState });

        new GLTFLoader().load('model.glb', (gltf) => {
          carRoot.add(gltf.scene);
          setupSeat(gltf.scene);
          // 模型加载晚于页面下发：补挂最近的坐垫目标状态（灯光同理见下方 applyLights）
          if (pivot && ((pivot.rotation.z / OPEN_ANGLE) > 0.05) !== seatTarget) {
            driveSeat(seatTarget);
          }
          // 统一收集灯材质：只按真实灯节点名（lampSpec），不再用材质名/裸关键词兜底。
          // 材质可能是数组；unlit 材质没有 emissive，要换成标准材质，否则点灯无效。
          gltf.scene.traverse((o) => {
            if (!o.isMesh) return;
            const isArray = Array.isArray(o.material);
            const list = isArray ? o.material : [o.material];
            let replaced = false;
            const processed = [];
            for (const mat of list) {
              if (!mat) { processed.push(mat); continue; }
              const spec = lampSpec(o.name);
              if (!spec) { processed.push(mat); continue; }
              let m = mat;
              if (!m.emissive) {
                const std = new THREE.MeshStandardMaterial({
                  color: m.color ? m.color.getHex() : 0xffffff,
                  map: m.map || null,
                  transparent: !!m.transparent,
                  opacity: m.opacity != null ? m.opacity : 1,
                  side: m.side
                });
                std.name = m.name || '';
                m = std;
                replaced = true;
              }
              if (lampMats.indexOf(m) < 0) {
                m.toneMapped = false;
                m.userData.onColor = spec[0];
                m.userData.onInt = spec[1];
                m.emissive.setHex(0x000000);
                m.emissiveIntensity = 0;
                lampMats.push(m);
              }
              processed.push(m);
            }
            if (replaced) o.material = isArray ? processed : processed[0];
          });
          // 模型加载晚于页面就绪：补挂最近的灯光/坐垫目标状态
          if (lampMats.length > 0) applyLights(lightsState);
          // 对齐 model-viewer 的 camera-target auto 语义：把包围盒中心挪到
          // 相机 target（0.02, 0.74, 0），模型不再依赖原始坐标摆放；
          // MODEL_OFFSET_X 在居中的基础上再平移（大灯页靠右看光束角度）
          const box = new THREE.Box3().setFromObject(gltf.scene);
          if (box.isEmpty()) { post({ failed: true }); return; }
          modelSize.copy(box.getSize(new THREE.Vector3()));
          const center = box.getCenter(new THREE.Vector3());
          carScene = gltf.scene;
          carAnims = gltf.animations || [];
          gltf.scene.position.sub(center);
          entranceHome();
          fitHomeCamera();
          buildBeam(gltf.scene);
          applyBeam();
          needsRender = true;
          window.__jhModelReady = true;
          readyPending = true; // 首帧渲染完成后再上报 ready，避免揭掉 loading 后还有空窗
        }, undefined, () => post({ failed: true }));

        // ---------- 主循环：按需渲染，静止时不耗 CPU（低配机友好） ----------
        // 页面切走时 jhSetPaused(true)：跳过渲染与动画推进，只留 rAF 空转
        const pausedBox = { value: true };
        let readyPending = false;
        let currentPresentation = null;
        let pendingEntrance = null;
        let playedEntrance = null;
        window.jhSetPaused = (p) => {
          pausedBox.value = !!p;
          if (pausedBox.value && entranceFrame) finishEntrance();
          if (!pausedBox.value) needsRender = true;
        };
        const clock = new THREE.Clock();
        let loopRafId = 0;
        let loopLastAt = 0;
        let hasRenderedModel = false;
        function loop() {
          loopRafId = requestAnimationFrame(loop);
          loopLastAt = Date.now();
          const dt = clock.getDelta();
          if (pausedBox.value) return;
          if (!entranceFrame) controls.update(); // 入场动画手动推相机，不能让阻尼插手
          if (seatAnim) {
            seatAnim.t += dt / 0.6;
            const done = seatAnim.t >= 1;
            const raw = done ? seatAnim.target
                             : seatAnim.from + (seatAnim.target - seatAnim.from) * seatAnim.t;
            applySeat(raw);
            const openNow = seatAnim.target === 1;
            seatAnim.report -= dt;
            if (done || seatAnim.report <= 0) {
              seatAnim.report = 0.1; // 动画期间每 100ms 上报一次进度
              post({ seatOpen: openNow, progress: Math.round(Math.min(Math.max(raw,0),1) * 1000) / 1000, phase: done ? 'done' : 'moving' });
            }
            if (done) seatAnim = null;
          }
          if (needsRender && host.clientWidth && host.clientHeight) {
            const ready = window.__jhModelReady && environmentReady;
            // 先在占位层后绘制停车姿态，让车身材质和纹理在动画计时前准备好。
            if (ready && hasRenderedModel && pendingEntrance) startEntrance();
            renderer.render(scene, camera);
            needsRender = controls.autoRotate;
            if (ready && readyPending) {
              if (pendingEntrance) {
                needsRender = true;
              } else {
                readyPending = false;
                const presentation = currentPresentation;
                requestAnimationFrame(() => {
                  if (!pausedBox.value && !pendingEntrance && presentation === currentPresentation) {
                    post({ ready: true, presentation, size: modelSize.toArray().map((v) => +v.toFixed(3)) });
                  }
                });
              }
            }
            if (ready) hasRenderedModel = true;
          }
        }
        // ---------- 入场动画：斜向骑入回正 + 浅淡车道 + 贴车风线 ----------
        let entranceFrame = 0;
        let entranceWatchdog = null;
        let entranceLastTick = 0; // 最近一帧 tick 的墙钟时间（rAF 是否还活着的判据）
        let entranceDust = null;
        let entranceActive = false;
        let laneTex = null;
        let laneTextureDark = false;
        let laneMatRef = null; // 入场车道材质引用：主题切换时即时换贴图
        let streakTex = null;
        const ENTRANCE_P0 = { x: 2.8, z: -2.7 };     // 贝塞尔起点：右后方远处
        const ENTRANCE_P1 = { x: 2.13, z: -1.28 };   // 控制点1：沿起点切线，单弧连续转弯（无 S 弯折返）
        const ENTRANCE_P2 = { x: 1.45, z: 0 };       // 控制点2：z 与 HOME 同高=终点切线水平，停稳前车头已摆正（无停稳扳正动作）
        const ENTRANCE_CAM = { x: 0.5, y: 0.05, z: 0.7 }; // 相机起始比默认稍远稍右，随入场推回
        const ENTRANCE_HOME = { x: 0.02, y: 0.74, z: 0 };
        let carScene = null, carAnims = null; // 模型动画剪辑清单（轮转已改为轮组物理滚动，不再播放剪辑）
        // 三次贝塞尔：起点右后远方 → 先朝左前直行 → 顺滑弯向镜头 → 末端沿 home 平面朝左滑正（全程切线连续，无折角）
        const pathP = (u) => {
          const iu = 1 - u;
          const w0 = iu * iu * iu, w1 = 3 * iu * iu * u, w2 = 3 * iu * u * u, w3 = u * u * u;
          return new THREE.Vector3(
            ENTRANCE_P0.x * w0 + ENTRANCE_P1.x * w1 + ENTRANCE_P2.x * w2 + ENTRANCE_HOME.x * w3 + MODEL_OFFSET_X,
            0.003,
            ENTRANCE_P0.z * w0 + ENTRANCE_P1.z * w1 + ENTRANCE_P2.z * w2 + ENTRANCE_HOME.z * w3
          );
        };
        // 车头对齐轨迹切线：本地车头 = -x，运动方向 (dx,dz) 对应 yaw=atan2(dz,-dx)
        // 车头对齐轨迹切线：贝塞尔解析一阶导（有限差分在末端有窗口滞后，会有残余角导致停稳扳正）
        const pathYaw = (u) => {
          const iu = 1 - u;
          const dx = 3 * ((ENTRANCE_P1.x - ENTRANCE_P0.x) * iu * iu + 2 * (ENTRANCE_P2.x - ENTRANCE_P1.x) * u * iu + (ENTRANCE_HOME.x - ENTRANCE_P2.x) * u * u);
          const dz = 3 * ((ENTRANCE_P1.z - ENTRANCE_P0.z) * iu * iu + 2 * (ENTRANCE_P2.z - ENTRANCE_P1.z) * u * iu + (ENTRANCE_HOME.z - ENTRANCE_P2.z) * u * u);
          return Math.hypot(dx, dz) < 1e-5 ? 0 : Math.atan2(dz, -dx);
        };
        function entranceHome() {
          entranceActive = false;
          carRoot.position.set(ENTRANCE_HOME.x + MODEL_OFFSET_X, ENTRANCE_HOME.y, ENTRANCE_HOME.z);
          carRoot.rotation.set(0, 0, 0);
          applyBeam(); // 兜底归位/取消/收尾共用：车回到停车位，光束按当前灯态恢复
          needsRender = true;
        }
        function stopDust() {
          if (!entranceDust) return;
          laneMatRef = null;
          scene.remove(entranceDust.lane);
          entranceDust.lane.geometry.dispose();
          entranceDust.lane.material.dispose();
          carRoot.remove(entranceDust.wind);
          entranceDust.streakGeo.dispose();
          entranceDust.windMat.dispose();
          entranceDust = null;
        }
        function cancelEntrance(snapCam) {
          if (!entranceFrame) return;
          cancelAnimationFrame(entranceFrame);
          entranceFrame = 0;
          if (entranceWatchdog) { clearTimeout(entranceWatchdog); entranceWatchdog = null; }
          entranceHome();
          stopDust();
          if (snapCam) {
            camera.position.copy(DEFAULT_POS);
            controls.target.copy(DEFAULT_TARGET);
            needsRender = true;
          }
        }
        /// 收尾/兜底：无论 rAF 是否还活，都把车摆回原位并直接提交一帧
        /// （后台恢复后 WebKit 可能不再派发 rAF，只置 needsRender 没人消费，画面冻在入场起点）
        function finishEntrance() {
          if (entranceFrame) cancelAnimationFrame(entranceFrame);
          entranceFrame = 0;
          if (entranceWatchdog) { clearTimeout(entranceWatchdog); entranceWatchdog = null; }
          entranceHome();
          stopDust();
          camera.position.copy(DEFAULT_POS);
          controls.target.copy(DEFAULT_TARGET);
          camera.lookAt(DEFAULT_TARGET);
          needsRender = true;
          if (!pausedBox.value && host.clientWidth && host.clientHeight) renderer.render(scene, camera);
        }
        // 地面车道贴图：深灰蓝路面 + 两侧实线 + 中间白色虚线（整体调淡）
        function makeLaneTexture() {
          const c = document.createElement('canvas');
          c.width = 256; c.height = 1024;
          const x = c.getContext('2d');
          const g = x.createLinearGradient(0, 0, 256, 0);
          if (darkState) {
            // 深色：路面压暗成浅地面上的暗色导引带，线用冷灰蓝低亮度，避免白虚线在暗背景上扎眼
            g.addColorStop(0, 'rgba(0,0,0,0)');
            g.addColorStop(0.10, 'rgba(0,0,0,0.22)');
            g.addColorStop(0.5, 'rgba(0,0,0,0.30)');
            g.addColorStop(0.90, 'rgba(0,0,0,0.22)');
            g.addColorStop(1, 'rgba(0,0,0,0)');
            x.fillStyle = g;
            x.fillRect(0, 0, 256, 1024);
            x.fillStyle = 'rgba(138,158,188,0.30)';
            x.fillRect(30, 0, 7, 1024);
            x.fillRect(219, 0, 7, 1024);
            x.fillStyle = 'rgba(138,158,188,0.38)';
            for (let y = 0; y < 1024; y += 128) x.fillRect(123, y, 10, 76);
          } else {
            g.addColorStop(0, 'rgba(64,80,104,0)');
            g.addColorStop(0.10, 'rgba(64,80,104,0.16)');
            g.addColorStop(0.5, 'rgba(52,68,92,0.20)');
            g.addColorStop(0.90, 'rgba(64,80,104,0.16)');
            g.addColorStop(1, 'rgba(64,80,104,0)');
            x.fillStyle = g;
            x.fillRect(0, 0, 256, 1024);
            x.fillStyle = 'rgba(255,255,255,0.55)';
            x.fillRect(30, 0, 7, 1024);
            x.fillRect(219, 0, 7, 1024);
            x.fillStyle = 'rgba(255,255,255,0.62)';
            for (let y = 0; y < 1024; y += 128) x.fillRect(123, y, 10, 76);
          }
          const t = new THREE.CanvasTexture(c);
          t.anisotropy = renderer.capabilities.getMaxAnisotropy();
          t.wrapS = THREE.ClampToEdgeWrapping;
          t.wrapT = THREE.RepeatWrapping;
          return t;
        }
        // 风线贴图：横向长条，前后渐隐、上下柔边
        function makeStreakTexture() {
          const c = document.createElement('canvas');
          c.width = 256; c.height = 32;
          const x = c.getContext('2d');
          const v = x.createLinearGradient(0, 0, 0, 32);
          v.addColorStop(0, 'rgba(255,255,255,0)');
          v.addColorStop(0.5, 'rgba(255,255,255,1)');
          v.addColorStop(1, 'rgba(255,255,255,0)');
          x.fillStyle = v;
          x.fillRect(0, 0, 256, 32);
          x.globalCompositeOperation = 'destination-in';
          const h = x.createLinearGradient(0, 0, 256, 0);
          h.addColorStop(0, 'rgba(0,0,0,0)');
          h.addColorStop(0.4, 'rgba(0,0,0,0.45)');
          h.addColorStop(0.82, 'rgba(0,0,0,1)');
          h.addColorStop(1, 'rgba(0,0,0,0)');
          x.fillStyle = h;
          x.fillRect(0, 0, 256, 32);
          return new THREE.CanvasTexture(c);
        }
        function startEntrance() {
          playedEntrance = pendingEntrance;
          pendingEntrance = null;
          cancelEntrance();
          if (resetFrame) {
            cancelAnimationFrame(resetFrame);
            resetFrame = 0;
          }
          entranceActive = true;
          const start = pathP(0);
          carRoot.position.set(start.x, ENTRANCE_HOME.y, start.z);
          carRoot.rotation.set(0, pathYaw(0), 0);
          controls.target.copy(DEFAULT_TARGET);
          camera.position.set(DEFAULT_POS.x + ENTRANCE_CAM.x, DEFAULT_POS.y + ENTRANCE_CAM.y, DEFAULT_POS.z + ENTRANCE_CAM.z);
          camera.lookAt(DEFAULT_TARGET);
          if (!laneTex) {
            laneTex = makeLaneTexture();
            laneTextureDark = darkState;
          }
          if (!streakTex) streakTex = makeStreakTexture();
          renderer.initTexture(laneTex);
          renderer.initTexture(streakTex);
          laneTex.offset.y = 0;
          if (beamGroup) beamGroup.visible = false; // 光束锚在原位，车开走会显得"灯躺地上"，入场期间先藏掉

          // 地面车道：浅淡弯道，沿入场轨迹铺设；首尾沿切线延伸，端部 alpha 渐隐不发硬
          const laneMat = new THREE.MeshBasicMaterial({
            map: laneTex, transparent: true, opacity: 0,
            blending: THREE.NormalBlending, depthWrite: false, side: THREE.DoubleSide,
            vertexColors: true
          });
          laneMatRef = laneMat; // 主题切换时即时换贴图用
          const hw = 0.78; // 半宽
          // 车道高度 = 轮胎接地高度：模型以包围盒中心为原点，HOME 的 y=0.74 只是把车心抬到视高，
          // 胎底实际在 ENTRANCE_HOME.y - modelSize.y/2；写死 0.003 会让车道离地 16cm、车像浮在坡上
          const laneY = ENTRANCE_HOME.y - modelSize.y * 0.5 + 0.004;
          const centers = [];
          const N = 48;
          for (let i = 0; i <= N; i++) centers.push(pathP(i / N));
          // 首尾延伸必须用解析切线（pathYaw），用相邻采样差方向会在接缝处折出硬角
          const dirAt = (u) => {
            const yaw = pathYaw(u);
            return new THREE.Vector3(-Math.cos(yaw), 0, Math.sin(yaw));
          };
          const backDir = dirAt(0).negate();
          const fwdDir = dirAt(1);
          centers.unshift(centers[0].clone().addScaledVector(backDir, 2.2));
          centers.push(centers[N + 1].clone().addScaledVector(fwdDir, 1.1)); // 近端伸进停车位底下，车道一直铺到车停的位置
          // 累计弧长 → v 坐标（每 4.2m 一格虚线周期），同时做端部 alpha 渐隐
          const vArr = [0], mArr = [0];
          for (let i = 1; i < centers.length; i++) {
            mArr.push(mArr[i - 1] + centers[i].distanceTo(centers[i - 1]));
            vArr.push(mArr[i] / 4.2);
          }
          const totalM = mArr[mArr.length - 1];
          const pos = [], uv = [], col = [], idx = [];
          for (let i = 0; i < centers.length; i++) {
            const prev = centers[Math.max(0, i - 1)], next = centers[Math.min(centers.length - 1, i + 1)];
            const tx = next.x - prev.x, tz = next.z - prev.z;
            const tl = Math.hypot(tx, tz) || 1;
            const pxn = tz / tl, pzn = -tx / tl; // 轨迹垂直方向
            pos.push(centers[i].x + pxn * hw, laneY, centers[i].z + pzn * hw);
            pos.push(centers[i].x - pxn * hw, laneY, centers[i].z - pzn * hw);
            uv.push(0, vArr[i], 1, vArr[i]);
            const a = Math.min(1, mArr[i] / 0.9, (totalM - mArr[i]) / 1.0);
            col.push(1, 1, 1, a, 1, 1, 1, a);
          }
          for (let i = 0; i < centers.length - 1; i++) {
            const a = i * 2;
            idx.push(a, a + 2, a + 1, a + 1, a + 2, a + 3);
          }
          const laneGeo = new THREE.BufferGeometry();
          laneGeo.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
          laneGeo.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
          laneGeo.setAttribute('color', new THREE.Float32BufferAttribute(col, 4));
          laneGeo.setIndex(idx);
          const lane = new THREE.Mesh(laneGeo, laneMat);
          lane.renderOrder = 1;
          scene.add(lane);
          const laneBase = 0.52;

          // 车身风线：贴着车体两侧与车头向后掠
          const wind = new THREE.Group();
          const windMat = new THREE.MeshBasicMaterial({
            map: streakTex, color: 0x5177aa, transparent: true, opacity: 0,
            blending: THREE.NormalBlending, depthWrite: false, depthTest: false, side: THREE.DoubleSide
          });
          const streakGeo = new THREE.PlaneGeometry(1, 0.05);
          const streaks = [];
          // sz=离车身中线的横向距离(米)，sy=车高百分比，tilt=轻微上扬角；车头朝本地 -x，风从车头掠向车尾
          const sideCfg = [
            { sz: 0.26, sy: -0.22, th: 0.8, ph: 0.00, sp: 1.00, tilt: -0.05 },
            { sz: 0.34, sy: -0.08, th: 0.55, ph: 0.34, sp: 1.18, tilt: 0.04 },
            { sz: 0.30, sy: 0.10, th: 0.7, ph: 0.62, sp: 0.88, tilt: 0.06 },
            { sz: 0.22, sy: 0.24, th: 0.45, ph: 0.82, sp: 1.10, tilt: -0.04 },
            { sz: 0.08, sy: 0.30, th: 0.6, ph: 0.18, sp: 0.94, tilt: 0.03 }
          ];
          [-1, 1].forEach((side) => {
            sideCfg.forEach((c, i) => {
              const m = new THREE.Mesh(streakGeo, windMat);
              m.scale.set(1, c.th, 1);
              m.position.set(0, modelSize.y * c.sy, side * c.sz);
              m.rotation.z = c.tilt * side;
              m.renderOrder = 3;
              wind.add(m);
              streaks.push({
                mesh: m,
                len: modelSize.x * (0.30 + 0.10 * ((i + (side > 0 ? 1 : 0)) % 2)),
                ph: c.ph + (side < 0 ? 0.13 : 0),
                sp: c.sp
              });
            });
          });
          carRoot.add(wind);
          const xFront = -modelSize.x * 0.50, xBack = modelSize.x * 0.62;
          const updateWind = (flowT, opacity) => {
            windMat.opacity = opacity;
            streaks.forEach((s) => {
              const ph = ((flowT * 1.15 * s.sp + s.ph) % 1 + 1) % 1;
              const ease = 1 - Math.pow(1 - ph, 1.6); // 掠过时略减速，贴车体感
              s.mesh.position.x = xFront + ease * (xBack - xFront);
              s.mesh.scale.x = s.len * (0.55 + 0.45 * Math.sin(Math.PI * ph));
            });
          };

          const dust = { lane, wind, streakGeo, windMat };
          // 轮组物理滚动：官方 FWAction 只转前轮且轮速过慢（全程仅 1rad），弃用剪辑，按位移/轮半径直接滚 FW/RW 组
          dust.wheels = [];
          if (carScene) carScene.traverse((o) => { if (o.name === 'FW' || o.name === 'RW') dust.wheels.push(o); });
          dust.wheelR = 0.3;
          if (dust.wheels.length) {
            const wb = new THREE.Box3().setFromObject(dust.wheels[0]);
            dust.wheelR = Math.min(0.42, Math.max(0.15, wb.getSize(new THREE.Vector3()).y / 2));
          }
          entranceDust = dust;
          const sweepDur = 2600;
          const tailDur = 1100;
          // t0 以首帧 rAF 时间戳为准（不用 performance.now()）：后台恢复后两者时基可能错位，
          // now - t0 为负时 el 长期 < sweepDur，就会永远卡在入场起点
          let t0 = -1;
          let lastYaw = 0;
          const lastPos = pathP(0).clone(); // 车速差分基准
          const tick = (now) => {
            if (t0 < 0) t0 = now;
            entranceLastTick = Date.now();
            const el = Math.max(0, now - t0);
            needsRender = true;
            if (el < sweepDur) {
              const t = el / sweepDur;
              // 贝塞尔轨迹：从右后远方冲过来，先直后弯顺滑转向，车头始终对准行驶方向，末端自然摆正
              const ez = 1 - Math.pow(1 - t, 3);
              const k = 1 - ez;
              // 轨迹参数缓动：起步快、进站减速滑停，避免匀速参数到点急停的顿挫
              const te = 1 - Math.pow(1 - t, 1.7);
              const pp = pathP(te);
              carRoot.position.set(pp.x, ENTRANCE_HOME.y, pp.z);
              // 轮组随车速物理滚动（转角=位移/轮半径），前后轮同转，停稳自然停
              if (dust.wheels.length) {
                const dth = pp.distanceTo(lastPos) / dust.wheelR;
                dust.wheels.forEach((g) => { g.rotation.z += dth; });
              }
              lastPos.copy(pp);
              // 车头对齐轨迹切线（pathYaw），末端切线趋于朝左自然回正
              const yaw = pathYaw(te);
              lastYaw = yaw;
              carRoot.rotation.set(0.10 * Math.sin(Math.PI * t), yaw, 0);
              // 车道钉死在地面不随车平移（车走车道），虚线只在车道淡入时显现
              laneMat.opacity = laneBase * Math.min(1, el / 220);
              // 风线只在车头斜着回正前贴车掠过，摆正前收干净
              const windFade = 1 - Math.min(1, Math.max(0, (t - 0.66) / 0.2));
              updateWind(el / 1000, 0.34 * Math.min(1, t * 2.4) * windFade);
              // 相机推进 + 高速段轻微震动
              camera.position.set(
                DEFAULT_POS.x + ENTRANCE_CAM.x * k,
                DEFAULT_POS.y + ENTRANCE_CAM.y * k,
                DEFAULT_POS.z + ENTRANCE_CAM.z * k
              );
              const sh = 0.026 * k * k;
              camera.position.x += (Math.random() - 0.5) * sh;
              camera.position.y += (Math.random() - 0.5) * sh;
              camera.lookAt(DEFAULT_TARGET);
            } else if (el < sweepDur + tailDur) {
              // 停稳：残余角小于 3° 肉眼不可辨，直接归零杜绝停稳瞬间微动；更大则平滑扳正
              const qt = (el - sweepDur) / tailDur;
              const tailYaw = Math.abs(lastYaw) < 3 * Math.PI / 180 ? 0 : lastYaw * Math.max(0, 1 - qt / 0.3);
              carRoot.position.set(ENTRANCE_HOME.x + MODEL_OFFSET_X, ENTRANCE_HOME.y, ENTRANCE_HOME.z);
              carRoot.rotation.set(0, tailYaw, 0);
              camera.position.copy(DEFAULT_POS);
              camera.lookAt(DEFAULT_TARGET);
              windMat.opacity = 0;
              laneMat.opacity = laneBase * Math.max(0, 1 - Math.max(0, (qt - 0.10) / 0.42));
            } else {
              finishEntrance(); // 正常收尾/后台恢复跳时：落位并提交一帧
              return;
            }
            entranceFrame = requestAnimationFrame(tick);
          };
          entranceFrame = requestAnimationFrame(tick);
          entranceLastTick = Date.now();
          // 看门狗：rAF 在后台被 WebKit 丢弃时 tick 永远不来，到点强制落位，不能死在入场起点
          if (entranceWatchdog) clearTimeout(entranceWatchdog);
          entranceWatchdog = setTimeout(() => {
            entranceWatchdog = null;
            if (entranceFrame) finishEntrance();
          }, sweepDur + tailDur + 800);
        }

        // 后台回前台兜底（Swift didBecomeActive → wake → jhResume）：
        // 强制重排并检查 rAF 是否复活；没复活就直接落位渲染一帧，同时把主渲染循环重挂
        window.jhResume = () => {
          resize();
          needsRender = true;
          if (Date.now() - loopLastAt > 400 && loopRafId) {
            cancelAnimationFrame(loopRafId);
            loopRafId = requestAnimationFrame(loop);
          }
          if (!entranceFrame) return;
          if (Date.now() - entranceLastTick > 350) finishEntrance();
        };

        // ---------- 原生兜底：宿主滚动视图抢到触摸（JS 收不到事件）时，原生 pan 转发位移驱动相机 ----------
        let orbitIdleTimer = { value: null };
        window.jhOrbitDelta = (dx, dy) => {
          if (!INTERACTIVE) return;
          cancelEntrance();
          const offset = camera.position.clone().sub(controls.target);
          const sph = new THREE.Spherical().setFromVector3(offset);
          sph.theta -= dx * 0.005;
          sph.phi = Math.min(Math.max(sph.phi - dy * 0.005, 84 * D2R), 94 * D2R);
          offset.setFromSpherical(sph);
          camera.position.copy(controls.target).add(offset);
          camera.lookAt(controls.target);
          needsRender = true;
          if (!window.__jhOrbitMoved) { window.__jhOrbitMoved = true; post({ rotated: true }); }
          if (orbitIdleTimer.value) clearTimeout(orbitIdleTimer.value);
          orbitIdleTimer.value = setTimeout(() => {
            window.__jhOrbitMoved = false;
            post({ rotated: false });
          }, 700);
        };

        // ---------- 相机复位（原生双击 / resetToken 触发） ----------
        let resetFrame = 0;
        window.jhResetOrbit = () => {
          if (resetFrame) cancelAnimationFrame(resetFrame);
          cancelEntrance(true);
          const startPos = camera.position.clone();
          const startTarget = controls.target.clone();
          const t0 = performance.now();
          const dur = 680;
          const tick = (now) => {
            const t = Math.min(1, (now - t0) / dur);
            const e = 1 - Math.pow(1 - t, 3);
            camera.position.lerpVectors(startPos, DEFAULT_POS, e);
            controls.target.lerpVectors(startTarget, DEFAULT_TARGET, e);
            needsRender = true;
            if (t < 1) { resetFrame = requestAnimationFrame(tick); return; }
            resetFrame = 0;
            camera.position.copy(DEFAULT_POS);
            controls.target.copy(DEFAULT_TARGET);
            post({ rotated: false });
          };
          resetFrame = requestAnimationFrame(tick);
        };
        loopRafId = requestAnimationFrame(loop);
        </script>
        </body>
        </html>
        """
    }

    /// 轨迹回放地图上的立体车模：后上方俯视、接地阴影，航向在 JS 里插值。
    static func mapHTML() -> String {
        let orbit = "188deg 68deg 4.4m"
        let target = "0m 0.28m 0.08m"
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
        <script type="module" src="model-viewer.min.js"></script>
        <style>
          html, body {
            margin: 0; padding: 0; width: 100%; height: 100%;
            background: transparent; overflow: hidden;
          }
          model-viewer {
            width: 100%; height: 100%;
            background: transparent;
            --progress-bar-height: 0px;
            --progress-bar-color: transparent;
          }
          model-viewer::part(default-progress-bar) { display: none; }
        </style>
        </head>
        <body>
        <model-viewer
          id="viewer"
          src="model.glb"
          loading="eager"
          camera-orbit="\(orbit)"
          camera-target="\(target)"
          field-of-view="28deg"
          shadow-intensity="1.55"
          shadow-softness="0.82"
          exposure="1.18"
          environment-image="neutral"
          orientation="0deg 0deg 0deg"
          reveal="auto"
          interaction-prompt="none"
          disable-pan
          disable-tap
          interpolation-decay="40"
          minimum-render-scale="0.65">
        </model-viewer>
        <script>
          const viewer = document.getElementById('viewer');
          let targetYaw = 0;
          let currentYaw = 0;
          let primed = false;
          let raf = 0;
          const wrap = (x) => { while (x < 0) x += 360; while (x >= 360) x -= 360; return x; };
          const shortest = (from, to) => {
            let d = to - from;
            while (d > 180) d -= 360;
            while (d < -180) d += 360;
            return d;
          };
          const apply = (deg) => {
            viewer.orientation = '0deg 0deg ' + wrap(deg).toFixed(2) + 'deg';
          };
          const tick = () => {
            raf = 0;
            const d = shortest(currentYaw, targetYaw);
            if (Math.abs(d) < 0.12) {
              currentYaw = targetYaw;
              apply(currentYaw);
              return;
            }
            currentYaw = wrap(currentYaw + d * (Math.abs(d) > 25 ? 0.7 : 0.55));
            apply(currentYaw);
            raf = requestAnimationFrame(tick);
          };
          viewer.addEventListener('load', () => {
            if (viewer.pause) viewer.pause();
            apply(currentYaw);
          });
          window.jhSetYaw = (deg) => {
            if (!viewer) return;
            let x = Number(deg);
            if (!isFinite(x)) return;
            x = wrap(x);
            targetYaw = x;
            if (!primed) {
              primed = true;
              currentYaw = x;
              apply(x);
              return;
            }
            if (!raf) raf = requestAnimationFrame(tick);
          };
        </script>
        </body>
        </html>
        """
    }
}

// MARK: - 本地资源服务

final class ModelSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "jhmodel"

    /// 全局共享单例：池化 WebView 的 scheme handler 无法在创建后更换，
    /// 之前每个 coordinator 一个实例，池复用/进程死亡后 force reload 时
    /// 新 coordinator 的 replace 写进自己的 scheme，视图仍向旧实例要数据 → 404 空白
    /// （"A→B→A 切车模型不加载"的根因）。token 化路径 + 共享单例彻底消除串台。
    static let shared = ModelSchemeHandler()
    /// 回放地图用另一份存储。原先和车辆页共用 shared，启动预热（每台车首页+看车+地图）
    /// 会把最早那份——当前车的首页模型——从仅保留 4 份的表里挤掉，GLTF 请求 404，
    /// 页面却已经有 URL，进车辆页直接复用，表现为杀进程再进 3D 没了、切车才出现。
    static let map = ModelSchemeHandler()

    private var files: [String: (data: Data, mime: String)] = [:]
    /// 保留最近 N 次加载的资源（每份 glb 6~8MB，不能无限堆）
    private var tokenOrder: [String] = []
    /// 还挂在 WebView 池里的 token 不能淘汰，否则页面还在、模型字节已经没了
    private var pinned: Set<String> = []
    private let maxTokens = 4
    private let lock = NSLock()

    func contains(token: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return files["/\(token)/model.glb"] != nil
    }

    func replace(
        token: String,
        retiring previous: String? = nil,
        glb: Data,
        script: Data,
        extra: [String: (data: Data, mime: String)] = [:],
        pinToken: Bool = true
    ) {
        lock.lock()
        if let previous, previous != token {
            pinned.remove(previous)
        }
        if pinToken {
            pinned.insert(token)
        } else {
            pinned.remove(token)
        }
        let prefix = "/\(token)"
        files["\(prefix)/model.glb"] = (glb, "model/gltf-binary")
        files["\(prefix)/model-viewer.min.js"] = (script, "text/javascript")
        files["\(prefix)/index.html"] = (Data(), "text/html")
        for (path, entry) in extra { files["\(prefix)\(path)"] = entry }
        tokenOrder.removeAll { $0 == token }
        tokenOrder.append(token)
        evictOverflowLocked()
        lock.unlock()
    }

    /// 先丢没人引用的旧 token。全都被页面钉住时停止，避免把屏幕上的车模字节删掉。
    private func evictOverflowLocked() {
        var skipped = 0
        while tokenOrder.count > maxTokens, skipped < tokenOrder.count, let old = tokenOrder.first {
            tokenOrder.removeFirst()
            if pinned.contains(old) {
                tokenOrder.append(old)
                skipped += 1
                continue
            }
            files = files.filter { !$0.key.hasPrefix("/\(old)/") }
            skipped = 0
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        lock.lock()
        let entry = files[url.path]
        lock.unlock()

        guard let entry else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let headers = [
            "Content-Type": entry.mime,
            "Content-Length": "\(entry.data.count)",
            "Access-Control-Allow-Origin": "*",
            // no-store：彻底禁止 WebKit 缓存自定义 scheme 响应（token 路径是双保险）
            "Cache-Control": "no-store"
        ]
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            urlSchemeTask.didFailWithError(URLError(.badServerResponse))
            return
        }

        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(entry.data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

// MARK: - GLB 下载缓存

extension ModelViewerWebView {
    /// 优先预热车辆主页。看车弹层和回放打开时从同一份磁盘缓存加载。
    static func warmVehicle(vin: String, glbFile: URL) {
        prewarm(reuseKey: "hero-\(vin)-flat2", glbFile: glbFile)
    }

    private static func prewarm(reuseKey key: String, glbFile: URL) {
        guard !key.isEmpty else { return }
        let tokenAlive = ModelViewerPool.token(for: key)
            .map { ModelSchemeHandler.shared.contains(token: $0) } ?? false
        if ModelViewerPool.view(for: key) != nil,
           ModelViewerPool.file(for: key) == glbFile,
           tokenAlive,
           !ModelViewerPool.isStale(key) {
            return // 已预热且文件没变，模型字节还在
        }
        let configuration = WKWebViewConfiguration()
        let coordinator = Coordinator()
        coordinator.reuseKey = key
        configuration.userContentController.add(coordinator, name: "orbit")
        configuration.setURLSchemeHandler(coordinator.scheme, forURLScheme: ModelSchemeHandler.scheme)
        let view = ModelWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        clearWebChrome(view)
        view.navigationDelegate = coordinator
        coordinator.load(into: view, glbFile: glbFile, interactive: true, autoRotate: false)
        ModelViewerPool.store(view, for: key, file: glbFile)
    }
}

enum GLBModelStore {
    /// 缓存名带 strip 版本号，节点清洗规则变更时自动换文件
    private static let stripTag = "s2"
    @MainActor private static var inFlight: [URL: Task<URL, Error>] = [:]

    static func cached(vin: String, remote: URL?) -> URL? {
        if let file = HeroAssetCache.glb(for: vin) { return file }
        if let remote, let file = existing(for: remote) {
            HeroAssetCache.rememberGLB(file, vin: vin)
            return HeroAssetCache.glb(for: vin) ?? file
        }
        return nil
    }

    static func existing(for remote: URL) -> URL? {
        for target in destinations(for: remote) {
            if let size = try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int,
               size > 1024 {
                return target
            }
        }
        return nil
    }

    private static func destination(for remote: URL) -> URL {
        destinations(for: remote)[0]
    }

    private static func destinations(for remote: URL) -> [URL] {
        let dir = ResourceCache.directory.appendingPathComponent("models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stable = ResourceCache.hash(ResourceCache.stableIdentity(remote))
        let full = ResourceCache.hash(remote.absoluteString)
        var urls = [dir.appendingPathComponent("\(stable)-\(stripTag).glb")]
        if stable != full {
            urls.append(dir.appendingPathComponent("\(full)-\(stripTag).glb"))
        }
        return urls
    }

    @MainActor
    static func localFile(for remote: URL, vin: String? = nil) async throws -> URL {
        if let vin, let cached = cached(vin: vin, remote: remote) {
            return cached
        }
        let file: URL
        if let hit = existing(for: remote) {
            file = hit
        } else {
            let target = destination(for: remote)
            if let download = inFlight[target] {
                file = try await download.value
            } else {
                let download = Task.detached(priority: .userInitiated) {
                    guard let source = await ResourceCache.file(for: remote, folder: "models") else {
                        throw URLError(.cannotOpenFile)
                    }
                    let raw = try Data(contentsOf: source)
                    try GLBNodeStripper.strip(raw).write(to: target, options: .atomic)
                    return target
                }
                inFlight[target] = download
                defer { inFlight[target] = nil }
                file = try await download.value
            }
        }
        guard let vin else { return file }
        HeroAssetCache.rememberGLB(file, vin: vin)
        return HeroAssetCache.glb(for: vin) ?? file
    }
}
