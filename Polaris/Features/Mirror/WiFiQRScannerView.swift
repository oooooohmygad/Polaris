import AVFoundation
import SwiftUI
import UIKit

/// Wi-Fi 二维码扫描：后置 2× 焦距取景，识别到结果立刻回调并关闭。
/// 支持标准 WIFI:S:…;T:…;P:…;; 以及「SSID\n密码」「SSID:密码」。
struct WiFiQRScannerView: View {
    var onResult: (_ ssid: String, _ password: String) -> Void
    var onCancel: () -> Void

    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            QRScannerRepresentable(
                onCode: handleCode,
                onError: { errorMessage = $0 }
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Color.white.opacity(0.18)))
                    }
                    .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                    .accessibilityLabel("关闭扫码")
                    Spacer(minLength: 0)
                    Text("2×")
                        .scaledFont(13, weight: .bold, design: .rounded)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)

                Spacer(minLength: 12)

                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.9), lineWidth: 2)
                    ScanCornerFrame(size: 240)
                }
                .frame(width: 240, height: 240)

                VStack(spacing: 8) {
                    Text("扫描 Wi-Fi 二维码")
                        .scaledFont(18, weight: .bold)
                        .foregroundStyle(.white)
                    Text("2× 焦距 · 识别成功后自动填入并关闭")
                        .scaledFont(13)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                    if let errorMessage {
                        Text(errorMessage)
                            .scaledFont(12, weight: .semibold)
                            // 相机取景始终是黑底，用深色档的 warning 才能保证 ≥4.5:1。
                            .foregroundStyle(AppleProColors.rgb(AppleProPalette.warningDark))
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 36)

                Spacer(minLength: 0)
            }
        }
    }

    private func handleCode(_ raw: String) {
        guard let parsed = WiFiQRPayload.parse(raw) else {
            errorMessage = "无法识别，请使用 Wi-Fi 二维码"
            return
        }
        onResult(parsed.ssid, parsed.password)
    }
}

private struct ScanCornerFrame: View {
    let size: CGFloat
    private let arm: CGFloat = 28
    private let thickness: CGFloat = 4

    var body: some View {
        ZStack {
            corner(at: .topLeading)
            corner(at: .topTrailing)
            corner(at: .bottomLeading)
            corner(at: .bottomTrailing)
        }
        .frame(width: size, height: size)
        .foregroundStyle(Theme.brand)
    }

    private func corner(at alignment: Alignment) -> some View {
        let top = alignment == .topLeading || alignment == .topTrailing
        let leading = alignment == .topLeading || alignment == .bottomLeading
        return Path { path in
            let x0: CGFloat = leading ? 0 : size
            let y0: CGFloat = top ? 0 : size
            let dx: CGFloat = leading ? arm : -arm
            let dy: CGFloat = top ? arm : -arm
            path.move(to: CGPoint(x: x0, y: y0 + dy))
            path.addLine(to: CGPoint(x: x0, y: y0))
            path.addLine(to: CGPoint(x: x0 + dx, y: y0))
        }
        .stroke(style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round))
    }
}

enum WiFiQRPayload {
    struct Result {
        let ssid: String
        let password: String
    }

    static func parse(_ raw: String) -> Result? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 1) 极核仪表格式：URL 查询参数
        // https://zhbackend.zeehoev.com/app_download/?modelid=...&ssid=ZEEHO-xxx&pwd=xxx&auth=wpa2-psk&mac=...
        if text.contains("://"), let components = URLComponents(string: text),
           let items = components.queryItems {
            let value: (String) -> String? = { key in
                items.first(where: { $0.name.lowercased() == key })?.value
            }
            let ssid = value("ssid") ?? value("name")
            if let ssid, !ssid.isEmpty {
                let password = value("pwd") ?? value("password") ?? value("pass") ?? ""
                return Result(ssid: ssid, password: password)
            }
        }

        // 2) JSON：常见键名（ssid/wifiName + password/pwd）
        if let data = text.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let ssid = ["ssid", "SSID", "wifi_ssid", "wifiName", "wifi_name"]
                .compactMap { object[$0] as? String }.first
            if let ssid, !ssid.isEmpty {
                let password = ["password", "pwd", "wifi_password", "wifiPassword", "pass"]
                    .compactMap { object[$0] as? String }.first ?? ""
                return Result(ssid: ssid, password: password)
            }
        }

        if text.uppercased().hasPrefix("WIFI:") {
            return parseWIFI(text)
        }

        let lines = text
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.count >= 2 {
            return Result(ssid: lines[0], password: lines[1])
        }
        if let colon = text.firstIndex(of: ":") {
            let ssid = String(text[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let password = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !ssid.isEmpty { return Result(ssid: ssid, password: password) }
        }
        // 仅 SSID、无密码
        if !text.contains(";") && text.count <= 32 {
            return Result(ssid: text, password: "")
        }
        return nil
    }

    private static func parseWIFI(_ text: String) -> Result? {
        // WIFI:S:ssid;T:WPA;P:pass;;  —— 字段顺序不固定，值内可转义 \; \: \\
        var body = text
        if let range = body.range(of: "WIFI:", options: [.caseInsensitive, .anchored]) {
            body = String(body[range.upperBound...])
        }
        var fields: [String: String] = [:]
        var key = ""
        var value = ""
        var readingKey = true
        var escaped = false
        func commit() {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if !k.isEmpty { fields[k] = value }
            key = ""
            value = ""
            readingKey = true
        }
        for ch in body {
            if escaped {
                if readingKey { key.append(ch) } else { value.append(ch) }
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == ";" {
                commit()
                continue
            }
            if readingKey, ch == ":" {
                readingKey = false
                continue
            }
            if readingKey { key.append(ch) } else { value.append(ch) }
        }
        commit()
        let ssid = fields["S"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !ssid.isEmpty else { return nil }
        let password = fields["P"] ?? ""
        return Result(ssid: ssid, password: password)
    }
}

// MARK: - AVFoundation 扫码

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onError: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        let controller = QRScannerController()
        controller.onCode = onCode
        controller.onError = onError
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerController, context: Context) {
        uiViewController.onCode = onCode
        uiViewController.onError = onError
    }
}

private final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private weak var camera: AVCaptureDevice?
    private var didEmit = false
    private var configured = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        didEmit = false
        start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stop()
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            setupSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.setupSession(); self?.start() }
                    else { self?.onError?("未获得相机权限") }
                }
            }
        default:
            onError?("请在系统设置中允许相机权限")
        }
    }

    private func setupSession() {
        session.beginConfiguration()
        session.sessionPreset = .high
        defer { session.commitConfiguration() }

        guard let device = Self.preferredBackCamera(),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            onError?("无法打开相机")
            return
        }
        session.addInput(input)
        camera = device
        Self.applyTwoXZoom(device)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            onError?("无法启动扫码")
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        let types: [AVMetadataObject.ObjectType] = [.qr]
        output.metadataObjectTypes = types.filter { output.availableMetadataObjectTypes.contains($0) }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        preview = layer
    }

    /// 优先复合镜头（双广角/三摄），便于 2× 切到光学焦段；否则退回广角。
    private static func preferredBackCamera() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInWideAngleCamera,
        ]
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .back
        )
        return session.devices.first
    }

    /// 固定 2× 焦距（设备支持范围内钳制）。
    private static func applyTwoXZoom(_ device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            let target: CGFloat = 2.0
            let lo = device.minAvailableVideoZoomFactor
            let hi = device.maxAvailableVideoZoomFactor
            device.videoZoomFactor = max(lo, min(target, hi))
            device.unlockForConfiguration()
        } catch {
            // 缩放失败不阻断扫码
        }
    }

    private func start() {
        guard !session.isRunning, !session.inputs.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
            // 会话启动后再锁一次，避免部分机型启动后 zoom 被重置
            if let device = self?.camera {
                Self.applyTwoXZoom(device)
            }
        }
    }

    private func stop() {
        guard session.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.stopRunning()
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !didEmit,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue,
              !value.isEmpty else { return }
        didEmit = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onCode?(value)
        stop()
    }
}
