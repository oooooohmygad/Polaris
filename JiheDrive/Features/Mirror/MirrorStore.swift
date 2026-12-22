import Foundation
import CoreLocation
import NetworkExtension
import Security
import SystemConfiguration.CaptiveNetwork

/// 投屏页状态：Wi-Fi 自动检测（SSID）、按 SSID 记住密码、一键加入仪表热点、
/// 仪表地址设置与投屏状态回显。
final class MirrorStore: NSObject, ObservableObject, CLLocationManagerDelegate {

    @Published var currentSSID: String?
    /// 可手填的 Wi-Fi 名称：定位读不到 SSID 时也能发起 CarPlay 会话。
    @Published var wifiSSID: String = ""
    @Published var locationDenied = false
    @Published var dashboardIP: String
    /// 手动模式优先探测输入地址。自动模式根据当前 Wi-Fi 选择候选。
    @Published var dashboardIPPinned: Bool
    @Published var wifiPassword: String = ""
    @Published var rememberedPassword = false
    @Published var hotspotStatus: String?
    @Published var identityReady = false
    @Published var identityHint: String?
    /// 整屏镜像裁剪：crop = 居中裁横幅（默认，导航信息区），fit = 完整画面加黑边
    @Published var cropMode: String
    /// 是否把 CarPlay 画面转投极核仪表；默认关——先把本机 CarPlay 唤起，再开仪表投屏。
    @Published var castToZeeho: Bool
    /// App 在前台时：检测到已连上「已保存的 Wi-Fi」则自动启动 CarPlay/投屏。
    @Published var autoStartOnWiFi: Bool

    private let locationManager = CLLocationManager()
    private static let wifiService = "com.qianxu.jihedrive.wifi"
    /// 用户在这张网上手动停过：离开该网络前不再自动启动。
    private var userStoppedSSID: String?
    /// 失败重试冷却，避免检测抖动连打启动。
    private var autoStartBlockedUntil: Date?
    private var autoStartAttempts = 0

    override init() {
        let savedIP = UserDefaults.standard.string(forKey: "mirror.dashboard.ip")
        dashboardIP = savedIP?.isEmpty == false ? savedIP! : "192.168.0.1"
        dashboardIPPinned = UserDefaults.standard.bool(forKey: "mirror.dash.ip.pinned")
        let group = UserDefaults(suiteName: MirrorLogStore.appGroupID)
        cropMode = group?.string(forKey: "mirror.crop") == "fit" ? "fit" : "crop"
        // 默认关仪表投屏：避免仪表 IP/热点预检干扰本机 CarPlay 唤起
        castToZeeho = UserDefaults.standard.object(forKey: "mirror.cast.zeeho") as? Bool ?? false
        autoStartOnWiFi = UserDefaults.standard.bool(forKey: "mirror.autoStart.wifi")
        let presetSSID = UserDefaults.standard.string(forKey: "cp.wifi.ssid") ?? ""
        let presetPassword = UserDefaults.standard.string(forKey: "cp.wifi.password") ?? ""
        wifiSSID = presetSSID
        wifiPassword = presetPassword
        super.init()
        locationManager.delegate = self
        recheckIdentity()
        detectSSID()
    }

    // MARK: - 自动投屏（连上已存 Wi-Fi 自动启动）

    func commitAutoStartOnWiFi() {
        UserDefaults.standard.set(autoStartOnWiFi, forKey: "mirror.autoStart.wifi")
        userStoppedSSID = nil
        autoStartAttempts = 0
        autoStartBlockedUntil = nil
    }

    /// 用户点了停止：当前网络上不再自动拉起，直到离开这张网或重新打开开关。
    func noteUserStoppedMirror() {
        let ssid = currentSSID ?? resolvedSSID
        userStoppedSSID = ssid.isEmpty ? nil : ssid
        autoStartBlockedUntil = nil
    }

    /// 已经出画：清掉失败计数，方便下次掉线后还能再自动拉起。
    func noteAutoStartSucceeded() {
        autoStartAttempts = 0
        autoStartBlockedUntil = nil
    }

    /// 当前是否已连上已保存的目标 Wi-Fi（手填/预设 SSID，或钥匙串里记过密码的网，含家里路由器）。
    var isOnSavedWiFi: Bool {
        guard let live = currentSSID, !live.isEmpty else { return false }
        let target = resolvedSSID
        if !target.isEmpty, live.caseInsensitiveCompare(target) == .orderedSame { return true }
        return Self.savedPassword(for: live) != nil
    }

    /// 启动前对齐「手机正在连的那张网」：家里 Wi-Fi 和仪表热点都能开本机 CarPlay。
    /// 预设还停在仪表热点、人已经切回家时，不把错误的 SSID/密码发给 iOS。
    func adoptLiveNetwork() {
        if let live = Self.currentSSIDSnapshot(), !live.isEmpty {
            currentSSID = live
            if wifiSSID.caseInsensitiveCompare(live) != .orderedSame {
                wifiSSID = live
                wifiPassword = Self.savedPassword(for: live) ?? ""
            } else if wifiPassword.isEmpty, let remembered = Self.savedPassword(for: live) {
                wifiPassword = remembered
            }
            rememberedPassword = !wifiPassword.isEmpty
        }
    }

    /// 已连上保存的 Wi-Fi、没在投屏、也没被用户在这张网上手动停掉。
    /// 启动失败最多再试 3 次，之后冷却两分钟；SSID 短暂读空不会清掉「手动停止」。
    func shouldAutoStartCarPlay(isRunning: Bool) -> Bool {
        guard autoStartOnWiFi, !isRunning else { return false }
        guard isOnSavedWiFi, let live = currentSSID else {
            if let live = currentSSID, let stopped = userStoppedSSID,
               live.caseInsensitiveCompare(stopped) != .orderedSame {
                userStoppedSSID = nil
                autoStartAttempts = 0
                autoStartBlockedUntil = nil
            }
            return false
        }
        if let stopped = userStoppedSSID, stopped.caseInsensitiveCompare(live) == .orderedSame {
            return false
        }
        if let until = autoStartBlockedUntil, Date() < until { return false }
        if autoStartAttempts >= 3 { autoStartAttempts = 0 }
        return true
    }

    func markAutoStartAttempt() {
        autoStartAttempts += 1
        let cool: TimeInterval = autoStartAttempts >= 3 ? 120 : 12
        autoStartBlockedUntil = Date().addingTimeInterval(cool)
    }

    // MARK: - SSID 检测（需要定位权限，iOS 13+ 系统要求）

    func detectSSID() {
        let status = locationManager.authorizationStatus
        switch status {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            locationDenied = true
        case .authorizedAlways, .authorizedWhenInUse:
            locationDenied = false
            refreshSSID()
        @unknown default:
            break
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { self.detectSSID() }
    }

    /// 同步读取当前 SSID（预检用；需要定位权限已授权）。
    static func currentSSIDSnapshot() -> String? {
        guard let interfaces = CNCopySupportedInterfaces() as? [String] else { return nil }
        for interface in interfaces {
            if let info = CNCopyCurrentNetworkInfo(interface as CFString) as? [String: Any],
               let name = info[kCNNetworkInfoKeySSID as String] as? String, !name.isEmpty {
                return name
            }
        }
        return nil
    }

    private func refreshSSID() {
        let ssid = Self.currentSSIDSnapshot()
        DispatchQueue.main.async {
            self.currentSSID = ssid
            if let ssid {
                // 检测成功时回填可编辑字段；已有手填内容不覆盖
                if self.wifiSSID.isEmpty { self.wifiSSID = ssid }
                let remembered = Self.savedPassword(for: ssid)
                self.rememberedPassword = remembered != nil
                if let remembered, self.wifiPassword.isEmpty {
                    self.wifiPassword = remembered
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 忽略单次定位失败
    }

    // MARK: - 密码按 SSID 记忆（Keychain）

    static func savedPassword(for ssid: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: wifiService,
            kSecAttrAccount as String: "ssid-\(ssid)",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8), !password.isEmpty else { return nil }
        return password
    }

    static func savePassword(_ password: String, for ssid: String) {
        let update: [String: Any] = [kSecValueData as String: Data(password.utf8)]
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: wifiService,
            kSecAttrAccount as String: "ssid-\(ssid)",
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = Data(password.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecAttrAccessGroup as String] = "com.qianxu.jihedrive"
            _ = SecItemAdd(add as CFDictionary, nil)
        }
    }

    /// 保存 Wi-Fi 预设（StartSession 必需）。优先用手填 SSID，其次用系统检测到的。
    @discardableResult
    func commitWiFi() -> Bool {
        let ssid = resolvedSSID
        guard !ssid.isEmpty else { return false }
        wifiSSID = ssid
        Self.savePassword(wifiPassword, for: ssid)
        rememberedPassword = !wifiPassword.isEmpty
        CPWiFiDefaults.save(ssid: ssid, password: wifiPassword, channel: 0)
        return true
    }

    /// 实际用于会话的 SSID：手填 > 系统检测。
    var resolvedSSID: String {
        let typed = wifiSSID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return currentSSID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: - 一键加入仪表热点

    /// 用 NEHotspotConfiguration 配置并加入仪表热点；配置成功后系统会自动重连，
    /// 密码同时按 SSID 记住——之后「自动获取 WiFi 名称和密码」无需重复输入。
    func joinDashboardHotspot(ssid: String?, password: String) {
        let targetSSID = (ssid?.isEmpty == false ? ssid : currentSSID) ?? ""
        guard !targetSSID.isEmpty else {
            hotspotStatus = "请先输入或检测到仪表热点名称"
            return
        }
        hotspotStatus = "正在加入 \(targetSSID)…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Self.applyDashboardHotspot(ssid: targetSSID, password: password)
                self.hotspotStatus = "已配置 \(targetSSID)，系统将自动重连"
                Self.savePassword(password, for: targetSSID)
                CPWiFiDefaults.save(ssid: targetSSID, password: password, channel: 36)
                self.detectSSID()
            } catch {
                self.hotspotStatus = "加入失败：\(error.localizedDescription)"
            }
        }
    }

    private static func applyDashboardHotspot(ssid: String, password: String) async throws {
        let configuration = password.isEmpty
            ? NEHotspotConfiguration(ssid: ssid)
            : NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        do {
            try await NEHotspotConfigurationManager.shared.apply(configuration)
        } catch let error as NSError where error.domain == NEHotspotConfigurationErrorDomain
            && error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
            // 已经关联时仍需等 Wi-Fi 地址就绪。
        }
    }

    // MARK: - 仪表地址

    // MARK: 按 VIN 记忆上次成功地址
    // 投屏探测命中后由上层回调写入；下次启动第一个候选就是它，换车互不干扰。

    static func rememberedDashHost(for vin: String?) -> String? {
        guard let vin, !vin.isEmpty else { return nil }
        let host = UserDefaults.standard.string(forKey: "mirror.dash.host.\(vin)") ?? ""
        return host.isEmpty ? nil : host
    }

    static func rememberDashHost(_ host: String, vin: String?, ssid: String?) {
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard CPMirrorDiagnostics.ipv4Number(trimmed) != nil else { return }
        if let ssid, !ssid.isEmpty {
            UserDefaults.standard.set(trimmed, forKey: dashHostKey(vin: vin, ssid: ssid))
        }
        if let vin, !vin.isEmpty {
            UserDefaults.standard.set(trimmed, forKey: "mirror.dash.host.\(vin)")
        }
    }

    private static func dashHostKey(vin: String?, ssid: String) -> String {
        "mirror.dash.host.wifi.\(vin ?? "")#\(ssid.lowercased())"
    }

    /// 地址候选按当前 Wi-Fi 子网过滤。只有仪表握手成功的地址才进入记忆。
    func dashHostCandidates(vin: String?) -> [String] {
        guard let wifi = CPMirrorDiagnostics.wifiIPv4Configuration() else { return [] }
        let ssid = Self.currentSSIDSnapshot()
        var out: [String] = []
        func add(_ host: String?) {
            let trimmed = (host ?? "").trimmingCharacters(in: .whitespaces)
            guard !out.contains(trimmed), wifi.canReach(trimmed) else { return }
            out.append(trimmed)
        }
        if dashboardIPPinned { add(dashboardIP) }
        if let ssid, !ssid.isEmpty {
            add(UserDefaults.standard.string(forKey: Self.dashHostKey(vin: vin, ssid: ssid)))
        }
        add(CPMirrorDiagnostics.liveDashboardHost())
        add(Self.rememberedDashHost(for: vin))
        add(wifi.firstUsableHost)
        for host in ZeehoMirrorLink.knownGateways.sorted() { add(host) }
        return out
    }

    /// 换车型时：当前地址仍是某车型的出厂网关，才改成新车型的网关。手填地址不动。
    func applyKnownGateway(_ ip: String) {
        guard !dashboardIPPinned else { return }
        let current = dashboardIP.trimmingCharacters(in: .whitespaces)
        guard current.isEmpty || ZeehoMirrorLink.knownGateways.contains(current) else { return }
        guard current != ip else { return }
        dashboardIP = ip
        commitDashboardIP()
    }

    func commitDashboardIP() {
        let trimmed = dashboardIP.trimmingCharacters(in: .whitespaces)
        guard CPMirrorDiagnostics.ipv4Number(trimmed) != nil else { return }
        UserDefaults.standard.set(trimmed, forKey: "mirror.dashboard.ip")
        let group = UserDefaults(suiteName: MirrorLogStore.appGroupID)
        group?.set(trimmed, forKey: "mirror.dashboard.ip")
        group?.set(cropMode, forKey: "mirror.crop")
        group?.synchronize()
    }

    func setDashboardIPAutomatic(_ automatic: Bool) {
        dashboardIPPinned = !automatic
        UserDefaults.standard.set(!automatic, forKey: "mirror.dash.ip.pinned")
    }

    func commitCropMode() {
        let group = UserDefaults(suiteName: MirrorLogStore.appGroupID)
        group?.set(cropMode, forKey: "mirror.crop")
    }

    func commitCastToZeeho() {
        UserDefaults.standard.set(castToZeeho, forKey: "mirror.cast.zeeho")
    }

    /// 重新检查身份（进入页面时调用；IdentityImport/ 里有三件套会在这里真正导入）。
    func recheckIdentity() {
        do {
            _ = try CPAccessoryIdentity.load()
            identityReady = true
            identityHint = nil
        } catch {
            identityReady = false
            identityHint = error.localizedDescription
        }
    }
}
