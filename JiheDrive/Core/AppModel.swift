import Combine
import Foundation
import Network
import UIKit
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var isLoggedIn: Bool
    @Published private(set) var vehicles: [Vehicle] = []
    @Published private(set) var batteries: [BatteryInfo] = []
    /// batteries 属于哪台车。充电态是**按车**的，切车瞬间/加载空窗期不能把上一台车的
    /// 电池套到当前车上（否则会出现"所有车都在充电"）。视图与灵动岛都必须先校验这个。
    @Published private(set) var batteriesVin: String?

    /// 当前 batteries 是否确实属于选中车辆
    var batteriesBelongToSelected: Bool {
        guard let batteriesVin, let vin = selectedVehicle?.vinNo else { return false }
        return WidgetSnapshot.sameVin(batteriesVin, vin)
    }

    /// 只属于当前车的电池（充电态展示、灵动岛、充电 UI 的唯一入口）
    var liveBatteryOfSelected: BatteryInfo? {
        guard batteriesBelongToSelected else { return nil }
        return batteries.first { !$0.id.hasPrefix("vehicle-") }
    }
    @Published private(set) var batteryLoading = false
    @Published var batteryError: String?
    @Published private(set) var tire: TireReading?
    @Published private(set) var loading = false
    /// 车辆首页详情（vehicleHomePage）在拉取中：首页各卡片骨架屏用这个兜底，
    /// 切车 / 首次进入时详情没回来前不闪空数据
    @Published private(set) var detailLoading = false
    @Published private(set) var detailVehicle: Vehicle?
    @Published private(set) var bluetoothMetadataVIN: String?
    @Published var selectedVin: String? {
        didSet {
            UserDefaults.standard.set(selectedVin, forKey: Self.vinKey)
            WidgetSnapshot.persistSelectedVin(selectedVin)
            guard oldValue != selectedVin else { return }
            seedWidgetSnap(for: selectedVin)
            // 换车后旧电池数据必须清掉，否则详情页会显示上一台车的电压温度/充电态
            batteries = []
            batteriesVin = nil
            batteryError = nil
            tire = nil
            detailVehicle = nil
            bluetoothMetadataVIN = nil
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    @Published var errorMessage: String?
    /// 车辆列表是否已经有过一次明确结果。冷启动缓存为空时先保持骨架，
    /// 不能把「请求被取消、列表还没回来」画成账号下没有车。
    @Published private(set) var didResolveVehicleList = false
    /// 每次退出或换账号登录加一。旧账号还在飞的列表/详情/电池响应带旧号，不能再写回界面。
    @Published private(set) var sessionGeneration = 0
    /// 最近一次车辆数据成功刷新的时间（轮询/下拉/回前台都会更新）
    @Published private(set) var lastUpdatedAt: Date?

    /// 开关机刚发出时云端锁态会滞后，这段时间内别用列表/详情把乐观状态盖回去
    private var lockHold: (vin: String, locked: Bool, until: Date)?
    /// 充电态防抖：下拉刷新/轮询瞬间云端偶尔回报"未充电"（数据断流/缓存刷新），
    /// 上一刻还在充电就按住旧状态 45 秒，避免主页"充电中"闪丢、过一会才回来
    private var chargeHold: (vin: String, until: Date)?

    /// 智能服务已到期的车辆（V2 `serviceRechargeStatus == "1"` 或 `isRefresh == false`）：
    /// 云端只吐冻结快照、远程指令发不到车，不能覆盖真实读数也不能点指令。
    /// 不能只靠在线状态判定——到期车 rideState/onlineStatus 仍"在线"，只有 gsmRxLevValue"离线"。
    @Published private(set) var noServiceVins: Set<String> = []

    /// 这台车是否智能服务已到期（指令/设置应禁用）
    func lacksSmartService(_ vin: String?) -> Bool {
        guard let vin, !vin.isEmpty else { return false }
        return noServiceVins.contains(vin)
    }

    /// 当前选中车是否智能服务已到期
    var selectedLacksSmartService: Bool {
        lacksSmartService(selectedVehicle?.vinNo)
    }

    /// 从 V2 响应更新服务状态。`serviceRechargeStatus == "1"`（到期）或
    /// `isRefresh == false`（服务端明确不刷新）任一命中即视为无智能服务。
    private func updateServiceState(vin: String, v2: [String: Any]?) {
        guard let v2 else { return }
        let data = (v2["data"] as? [String: Any]) ?? v2
        let status = "\(data["serviceRechargeStatus"] ?? "")".trimmingCharacters(in: .whitespaces)
        let isRefresh = "\(data["isRefresh"] ?? "")".trimmingCharacters(in: .whitespaces).lowercased()
        let expired = status == "1" || isRefresh == "false"
        if expired {
            noServiceVins.insert(vin)
        } else if status == "0" || isRefresh == "true" {
            // 明确恢复正常才移除；字段缺失时保持原判，避免状态来回抖
            noServiceVins.remove(vin)
        }
    }

    /// 无智能服务时的统一错误，供指令方法与设置页复用
    static let noSmartServiceMessage = "该车智能服务已到期，远程指令与设置暂不可用"

    private static let vinKey = "jihe.selected.vin"
    private static let vehicleCacheKey = "jihe.vehicle.list.cache"

    private static func cachedVehicles() -> [Vehicle] {
        guard let data = UserDefaults.standard.data(forKey: vehicleCacheKey),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        return Vehicle.list(from: object)
    }

    private static func storeVehicleCache(_ response: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(response),
              let data = try? JSONSerialization.data(withJSONObject: response) else { return }
        UserDefaults.standard.set(data, forKey: vehicleCacheKey)
        // 登录后马上划掉后台时，默认写盘可能还没落下去，下次进来列表就是空的
        UserDefaults.standard.synchronize()
    }

    private let client: ZeehoClient

    /// 网络可达性监听：国行 iOS「无线数据」权限弹窗期间请求必失败，
    /// 路径变为可用（权限放行/网络恢复）时补拉一次车辆列表，
    /// 否则首页会一直空着，只能退出重登才恢复
    private let pathMonitor = NWPathMonitor()
    private var didLoadOnPathReady = false

    init(client: ZeehoClient = .shared) {
        self.client = client
        self.isLoggedIn = client.isLoggedIn
        let saved = UserDefaults.standard.string(forKey: Self.vinKey)
        self.selectedVin = (saved?.isEmpty == false) ? saved : nil
        if self.isLoggedIn {
            self.vehicles = Self.cachedVehicles()
            self.didResolveVehicleList = !self.vehicles.isEmpty
        }
        WidgetSnapshot.persistSelectedVin(self.selectedVin)
        startPathMonitor()
        Self.warmCachedHeroModels(preferring: self.selectedVin)
    }

    /// 启动就按磁盘车模预热 WKWebView，进车辆页不必再解析一遍 GLB。
    static func warmCachedHeroModels(preferring vin: String?) {
        let pinned = HeroAssetCache.pinnedGLBs()
        let ordered = pinned.sorted { a, b in
            if let vin {
                if a.vin == vin { return true }
                if b.vin == vin { return false }
            }
            return a.vin < b.vin
        }
        // 启动时只预热当前车辆的主页，弹层和回放在打开时加载。
        if let item = ordered.first {
            ModelViewerWebView.warmVehicle(vin: item.vin, glbFile: item.file)
        }
    }

    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                // 只在"还没成功拉到过车辆列表"时补拉，避免正常轮询外多打接口
                if self.isLoggedIn, self.vehicles.isEmpty, !self.loading, !self.didLoadOnPathReady {
                    self.didLoadOnPathReady = true
                    await self.loadVehicles()
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "jihe.pathmonitor"))
    }

    var selectedVehicle: Vehicle? {
        let base: Vehicle?
        if let selectedVin, let hit = vehicles.first(where: { WidgetSnapshot.sameVin($0.vinNo, selectedVin) }) {
            base = hit
        } else {
            base = vehicles.first
        }
        guard let base else { return nil }
        guard let detail = detailVehicle, detail.vinNo == base.vinNo else { return base }
        return base.merged(with: detail)
    }

    func bootstrap() async {
        guard isLoggedIn else { return }
        // 只有明确快过期才先续期，并且等它结束再拉列表。
        // 过期时间没记下来（<=0）不能当成已过期：手机号登录每次清后台都会打进
        // 尚未验证成功的刷新接口，和车辆列表抢 token，列表就被清掉。
        let expiresAt = client.tokenExpiresAt
        if client.refreshToken?.isEmpty == false, expiresAt > 0 {
            let remain = expiresAt - Date().timeIntervalSince1970
            if remain < 3 * 86400 {
                _ = await client.refreshAccessToken()
            }
        }
        await loadVehiclesKeepingAlive()
        // 网络权限刚放行时首拉常常直接失败（国行「无线数据」弹窗期间）：
        // 车辆列表仍为空就小步重试几轮，等权限/网络真正就绪。
        // 调用方（SwiftUI .task）被取消时也要把请求留下，iOS 27.3 冷启动会取消这个 task。
        for _ in 0..<5 {
            guard isLoggedIn, vehicles.isEmpty else { return }
            if Task.isCancelled {
                startVehicleLoad()
                return
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard isLoggedIn, vehicles.isEmpty else { return }
            if Task.isCancelled {
                startVehicleLoad()
                return
            }
            await loadVehiclesKeepingAlive()
        }
    }

    /// 冷启动拉列表用的任务。不跟页面 task 一起取消，避免划掉后台再进时请求被系统掐掉后页面停在空列表。
    private var vehicleLoadTask: Task<Void, Never>?
    private var vehicleLoadInFlight = false
    private var vehicleLoadCancelRetries = 0

    private func startVehicleLoad() {
        guard !vehicleLoadInFlight else { return }
        vehicleLoadInFlight = true
        vehicleLoadTask = Task { [weak self] in
            await self?.loadVehicles()
            self?.vehicleLoadInFlight = false
        }
    }

    private func loadVehiclesKeepingAlive() async {
        if !vehicleLoadInFlight {
            vehicleLoadInFlight = true
            vehicleLoadTask = Task { [weak self] in
                await self?.loadVehicles()
                self?.vehicleLoadInFlight = false
            }
        }
        guard let task = vehicleLoadTask else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            // 页面 task 取消不能把这次列表请求一起取消
        }
    }

    func loadVehicles() async {
        guard isLoggedIn else { return }
        let generation = sessionGeneration
        loading = true
        defer { loading = false }
        do {
            let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicle/list")
            guard generation == sessionGeneration, isLoggedIn else { return }
            let code = ZeehoClient.codeString(response["code"])
            if !code.isEmpty && code != "10000" {
                errorMessage = ZeehoClient.errorText(response) ?? "车辆列表加载失败"
                didResolveVehicleList = true
                return
            }
            let list = Vehicle.list(from: response)
            vehicles = list
            didResolveVehicleList = true
            vehicleLoadCancelRetries = 0
            if list.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.vehicleCacheKey)
                UserDefaults.standard.synchronize()
            } else {
                Self.storeVehicleCache(response)
            }
            if selectedVin == nil { selectedVin = vehicles.first?.vinNo }
            if (client.userId ?? "").isEmpty, let id = Self.userId(from: response["data"]) {
                client.userId = id
            }
            applyLockHold()
            errorMessage = nil
            didLoadOnPathReady = true
            if let vin = selectedVin, let file = HeroAssetCache.glb(for: vin) {
                ModelViewerWebView.warmVehicle(vin: vin, glbFile: file)
            }
        } catch let error as ZeehoError {
            if case .unauthorized = error {
                isLoggedIn = false
                vehicles = []
                UserDefaults.standard.removeObject(forKey: Self.vehicleCacheKey)
            }
            errorMessage = error.localizedDescription
            if case .unauthorized = error {
            } else {
                didResolveVehicleList = true
            }
        } catch is CancellationError {
            // iOS 27.3 冷启动会取消第一次列表请求。有缓存就保持原列表；
            // 没有缓存就脱离页面 task 再拉，不要把这次取消画成「账号下还没有车辆」。
            guard isLoggedIn, vehicles.isEmpty else { return }
            if vehicleLoadCancelRetries < 4 {
                vehicleLoadCancelRetries += 1
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    await self?.loadVehicles()
                }
            } else {
                didResolveVehicleList = true
                errorMessage = "车辆列表加载被中断，请重新加载"
            }
        } catch {
            errorMessage = error.localizedDescription
            didResolveVehicleList = true
        }
    }

    func requestCode(phone: String) async throws {
        let response = try await client.requestAuthCode(phone: phone)
        let code = ZeehoClient.codeString(response["code"])
        guard code == "10000" else {
            throw ZeehoError.server(
                code: code,
                message: ZeehoClient.errorText(response) ?? "验证码发送失败"
            )
        }
    }

    func login(phone: String, code: String) async throws {
        let response = try await client.login(phone: phone, code: code)
        let status = ZeehoClient.codeString(response["code"])
        guard status == "10000" else {
            throw ZeehoError.server(
                code: status,
                message: ZeehoClient.errorText(response) ?? "登录失败"
            )
        }
        guard let token = Self.accessToken(response["data"]) else {
            throw ZeehoError.decoding("登录成功但未返回 token")
        }
        client.token = token
        // 落 refresh_token 与过期时刻：实测 loginByPhone 返回 expires_in=863999（约 10 天），
        // token 过期后靠 refresh_token 自动续期，不再踢回登录页
        let sessionInfo = Self.sessionTokenInfo(from: response["data"])
        client.refreshToken = sessionInfo.refresh
        if let expiresIn = sessionInfo.expiresIn {
            client.tokenExpiresAt = Date().timeIntervalSince1970 + expiresIn
        }
        if let id = Self.userId(from: response["data"]) {
            client.userId = id
        }
        sessionGeneration += 1
        isLoggedIn = true
        resetAccountScopedState()
        await loadVehicles()
        await refreshMinePage()
    }

    /// 「我的」资料在登录时拉好。签到不强制重跑，避免和车辆页抢请求把账号打成 430。
    private func refreshMinePage() async {
        await UserProfileStore.shared.refresh()
    }

    func logout() {
        sessionGeneration += 1
        vehicleLoadTask?.cancel()
        vehicleLoadTask = nil
        vehicleLoadInFlight = false
        client.clearSession()
        URLCache.shared.removeAllCachedResponses()
        UserDefaults.standard.removeObject(forKey: Self.vehicleCacheKey)
        UserDefaults.standard.synchronize()
        SigninDayCache.clear()
        SigninStore.shared.reset()
        UserProfileStore.shared.clear()
        vehicles = []
        batteries = []
        batteriesVin = nil
        detailVehicle = nil
        tire = nil
        noServiceVins = []
        chargeHold = nil
        lockHold = nil
        selectedVin = nil
        errorMessage = nil
        batteryError = nil
        didResolveVehicleList = false
        vehicleLoadCancelRetries = 0
        isLoggedIn = false
        var signedOut = WidgetSnap()
        signedOut.loggedIn = false
        WidgetSnapshot.write(signedOut)
    }

    /// 换账号后不能沿用上一名用户的详情、电池和签到。列表接口对所有账号都是同一个地址，缓存也会串号。
    private func resetAccountScopedState() {
        URLCache.shared.removeAllCachedResponses()
        SigninDayCache.clear()
        detailVehicle = nil
        tire = nil
        batteries = []
        batteriesVin = nil
        noServiceVins = []
        chargeHold = nil
        lockHold = nil
        selectedVin = nil
    }

    /// 直接粘贴 token 登录：先用车辆列表验证一次，无效就不落库
    func loginWithToken(_ raw: String) async throws {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "bearer ", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else {
            throw ZeehoError.decoding("Token 不完整，检查是否复制全了")
        }

        sessionGeneration += 1
        let generation = sessionGeneration
        client.token = trimmed
        resetAccountScopedState()
        do {
            let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicle/list")
            guard generation == sessionGeneration else {
                client.clearSession()
                throw CancellationError()
            }
            let code = ZeehoClient.codeString(response["code"])
            guard code.isEmpty || code == "10000" else {
                client.clearSession()
                throw ZeehoError.server(
                    code: code,
                    message: ZeehoClient.errorText(response) ?? "Token 无效或已过期"
                )
            }
            vehicles = Vehicle.list(from: response)
            didResolveVehicleList = true
            if vehicles.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.vehicleCacheKey)
                UserDefaults.standard.synchronize()
            } else {
                Self.storeVehicleCache(response)
            }
            selectedVin = vehicles.first?.vinNo
            if (client.userId ?? "").isEmpty, let id = Self.userId(from: response["data"]) {
                client.userId = id
            }
            errorMessage = nil
            isLoggedIn = true
            await refreshMinePage()
            if let vin = selectedVin, let file = HeroAssetCache.glb(for: vin) {
                ModelViewerWebView.warmVehicle(vin: vin, glbFile: file)
            }
        } catch {
            client.clearSession()
            throw error
        }
    }

    func refreshAll() async {
        await loadVehicles()
        if let vin = selectedVehicle?.vinNo {
            async let battery: Void = loadBattery(vin: vin)
            async let detail: Void = loadDetail(vin: vin)
            async let tire: Void = loadTire(vin: vin)
            _ = await (battery, detail, tire)
        }
        WidgetSnapshot.publish(from: self, ride: nil)
        lastUpdatedAt = Date()
    }

    /// 前台轻量轮询：车辆首页 + 电池，不刷胎压/列表
    func refreshQuiet() async {
        guard isLoggedIn, let vin = selectedVehicle?.vinNo else { return }
        async let battery: Void = loadBattery(vin: vin, quiet: true)
        async let detail: Void = loadDetail(vin: vin)
        async let tire: Void = loadTire(vin: vin)
        _ = await (battery, detail, tire)
        WidgetSnapshot.publish(from: self, ride: nil)
        WidgetCenter.shared.reloadAllTimelines()
        lastUpdatedAt = Date()
    }

    /// 下拉刷新等 View 侧路径手动标记更新时间
    func markUpdated() {
        lastUpdatedAt = Date()
    }

    /// 胎压传感器接口，独立于车辆详情，失败不影响主流程
    func loadTire(vin: String) async {
        let reading = await TireService.fetch(vin: vin)
        guard selectedVin == nil || WidgetSnapshot.sameVin(selectedVin, vin) else { return }
        // 接口失败时保留旧读数，避免下拉刷新把胎压刷没
        if let reading {
            tire = reading
            WidgetSnapshot.publish(from: self)
        }
    }

    /// 电池/详情的最后成功触达时间：首页触发点极多，靠它挡掉几秒内的重复请求（2026-12-09 抓包实锤）
    private var batteryLoadedAt: [String: Date] = [:]
    private var detailLoadedAt: [String: Date] = [:]
    /// 在途任务表：同 vin 的并发调用合流成一次网络请求
    private var batteryInFlight: [String: Task<Void, Never>] = [:]
    private var detailInFlight: [String: Task<Void, Never>] = [:]

    /// 车辆首页接口：胎压、电压、温度、3D 模型这类细节只有这里带。
    /// 2026-12-09 起统一走 V2：HAR 实锤 V1/V2 字段集完全一致，且 V2 还多带
    /// 坐垫锁状态与智能服务状态，一条请求把详情页和电池通道的数据全给齐。
    func loadDetail(vin: String) async {
        // 新鲜度守卫（10 秒）：首页/下拉/回前台都会触发，抓包实锤同一次冷启动打了 5 次
        if let last = detailLoadedAt[vin], Date().timeIntervalSince(last) < 10 {
            return
        }
        // 在途合流：并发触发的后到者共享同一份结果（守卫挡不住「同时发起」）
        if let running = detailInFlight[vin] {
            await running.value
            return
        }
        let task = Task { [weak self] in _ = await self?.performLoadDetail(vin: vin) }
        detailInFlight[vin] = task
        await task.value
        detailInFlight[vin] = nil
    }

    private func performLoadDetail(vin: String) async {
        let generation = sessionGeneration
        detailLoading = true
        defer {
            detailLoading = false
            detailLoadedAt[vin] = Date()
        }
        do {
            let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)")
            guard generation == sessionGeneration, isLoggedIn else { return }
            let code = ZeehoClient.codeString(response["code"])
            if !code.isEmpty && code != "10000" { return }
            guard var json = Self.detailPayload(response) else { return }
            json["vinNo"] = vin
            if let nested = json["vehicleInfo"] as? [String: Any] {
                json.merge(nested) { current, _ in current }
            }
            guard let parsed = Vehicle(json: json) else { return }
            guard selectedVin == nil || WidgetSnapshot.sameVin(selectedVin, vin) else { return }
            detailVehicle = parsed
            updateCarKeyInfo(json, vin: vin)
            applyLockHold()
            WidgetSnapshot.publish(from: self)
        } catch is CancellationError {
            // 切车打断，忽略
        } catch let error as URLError where error.code == .cancelled {
            // 同上
        } catch {
            // 细节接口失败不影响主流程，页面回落到列表字段
        }
    }

    private func updateCarKeyInfo(_ json: [String: Any], vin: String) {
        guard WidgetSnapshot.sameVin(selectedVehicle?.vinNo, vin) else { return }
        let store = CarKeyStore.shared
        store.selectVehicle(vin: vin)
        store.updateVehicleInfo(json, vin: vin)
        if let address = json["bluetoothAddress"] as? String, !address.isEmpty,
           bluetoothMetadataVIN != vin {
            bluetoothMetadataVIN = vin
        }
    }

    private static func detailPayload(_ response: [String: Any]) -> [String: Any]? {
        let raw = response["data"] ?? response
        if let dict = raw as? [String: Any] { return dict }
        if let first = (raw as? [[String: Any]])?.first { return first }
        return nil
    }

    // MARK: - 电池

    /// 充电灵动岛节拍（进程级）：不挂在页面视图上——系统 TabView 切走车辆页会取消页面的
    /// .task（b361 教训：统一节拍循环随 tab 切换死亡，灵动岛停更），放 AppModel 保证
    /// App 活着就跑。充电期间 10s 一拍：拉电池 → 喂灵动岛；不充电自动退出。
    private var chargeIslandTask: Task<Void, Never>?
    /// 充电期间的后台续命：锁屏/切后台后让节拍继续跑，把灵动岛多喂几分钟。
    /// 前台充电不消耗配额；后台配额约 1~3 分钟，耗尽由 expiration handler 收尾。
    private var chargeIslandBgTask: UIBackgroundTaskIdentifier = .invalid

    private func beginChargeBgKeepAlive() {
        guard chargeIslandBgTask == .invalid else { return }
        chargeIslandBgTask = UIApplication.shared.beginBackgroundTask(withName: "charge-island-keepalive") {
            // 系统后台配额耗尽：先合规 end 再停节拍，不让系统直接挂起进程
            DispatchQueue.main.async { self.endChargeBgKeepAlive() }
            Task { @MainActor in self.chargeIslandTask?.cancel() }
        }
    }

    private func endChargeBgKeepAlive() {
        guard chargeIslandBgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(chargeIslandBgTask)
        chargeIslandBgTask = .invalid
    }

    /// 灵动岛同步统一入口：先同步一帧，再确保充电节拍活着/停止。
    func chargeIslandHeartbeat(vehicle: Vehicle, battery: BatteryInfo?) {
        ChargeLiveActivityController.sync(vehicle: vehicle, battery: battery)
        let charging = battery?.isLiveCharging == true
        if charging, chargeIslandTask == nil {
            beginChargeBgKeepAlive()
            chargeIslandTask = Task {
                // 云端偶发一帧"未充电"（断流/缓存刷新）不立刻散伙：连续 3 拍（约 30s）
                // 都判非充电才退出，避免灵动岛被单帧误判 end 掉后长时间无人拉起
                var chargeMiss = 0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    guard !Task.isCancelled else { break }
                    if liveBatteryOfSelected?.isLiveCharging != true {
                        chargeMiss += 1
                        if chargeMiss >= 3 { break }
                        continue
                    }
                    chargeMiss = 0
                    guard let vin = selectedVehicle?.vinNo else { continue }
                    await loadBattery(vin: vin, quiet: true)
                    if let vehicle = selectedVehicle {
                        ChargeLiveActivityController.sync(vehicle: vehicle, battery: liveBatteryOfSelected)
                    }
                }
                chargeIslandTask = nil
                endChargeBgKeepAlive()
            }
        }
        if !charging, let task = chargeIslandTask {
            task.cancel()
            chargeIslandTask = nil
            endChargeBgKeepAlive()
        }
    }

    func loadBattery(vin: String, quiet: Bool = false) async {
        // 新鲜度守卫：首页触发点极多（bootstrap/统一节拍/回前台/切 tab），抓包实锤一次
        // 冷启动 5 秒内打了 5 次 V2 + 4 次 batteryInfo。quiet 路径 8 秒内拉过直接复用。
        if quiet, let last = batteryLoadedAt[vin], Date().timeIntervalSince(last) < 8 {
            return
        }
        // 在途合流：两个触发点同时发起时（抓包实锤同 16ms 内并发两条），后到的共享同一份结果
        if let running = batteryInFlight[vin] {
            await running.value
            return
        }
        let task = Task { [weak self] in _ = await self?.performLoadBattery(vin: vin, quiet: quiet) }
        batteryInFlight[vin] = task
        await task.value
        batteryInFlight[vin] = nil
    }

    private func performLoadBattery(vin: String, quiet: Bool) async {
        let generation = sessionGeneration
        if !quiet { batteryLoading = true }
        batteryError = nil
        defer {
            if !quiet { batteryLoading = false }
            batteryLoadedAt[vin] = Date()
        }

        do {
            // 智能服务已到期的车不调 batteryInfo / detail：这类车云端不再刷新数据，
            // batteryInfo 只会吐最后一次存档的冻结快照（实测某车 refreshTime 停在 8 个月前，
            // SOC 100% 而 V2 是 86%），两路数据源轮流上屏就是"电量老变"的根因。
            // 到期车只认 V2 骨架 + 车辆列表读数兜底，省一次请求也避免旧值盖新值。
            let offline: Bool
            if let v = detailVehicle, WidgetSnapshot.sameVin(v.vinNo, vin) {
                offline = v.knownOffline
            } else if let v = vehicles.first(where: { WidgetSnapshot.sameVin($0.vinNo, vin) }) {
                offline = v.knownOffline
            } else {
                offline = false
            }
            let skipBatteryInfo = offline || lacksSmartService(vin)
            // V2 给充电骨架（功率/充满文案），batteryInfo 覆盖 soc/电压/电流
            async let v2Task = client.get("/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)")
            var infoRes: [String: Any]?
            if !skipBatteryInfo {
                async let infoTask = client.get("/v1.0/app/cfmotoserverapp/batteryInfo/\(vin)")
                infoRes = try? await infoTask
            }
            let v2Res = try? await v2Task
            guard generation == sessionGeneration, isLoggedIn else { return }
            if let v2Res, ZeehoClient.codeString(v2Res["code"]) == "10000",
               var json = Self.detailPayload(v2Res) {
                if let nested = json["vehicleInfo"] as? [String: Any] {
                    json.merge(nested) { current, _ in current }
                }
                updateCarKeyInfo(json, vin: vin)
            }
            // V2 同时带服务状态与坐垫锁状态，一次请求全用上
            updateServiceState(vin: vin, v2: v2Res)
            let seat = v2Res.flatMap { Vehicle.parseSeat(from: $0) }

            // 到期车再保险一层：即使本次仍发了 batteryInfo，也不许它的 SOC 覆盖 V2
            let noService = lacksSmartService(vin)
            var items = noService ? [] : BatteryInfo.parse(infoRes ?? [:])
            let skeleton = BatteryInfo.parse(v2Res ?? [:])
            if let live = items.first, let frame = skeleton.first {
                items = [frame.merged(with: live)]
            } else if items.isEmpty {
                items = skeleton
            }

            if !skipBatteryInfo, let id = items.first?.detailId, !id.isEmpty, !id.hasPrefix("battery-") {
                let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
                if let detail = try? await client.get("/v1.0/app/cfmotoserverapp/batteryInfo/detail/\(encoded)"),
                   let extra = BatteryInfo.parse(detail).first,
                   let base = items.first {
                    items = [base.merged(with: extra)]
                }
            }

            guard selectedVin == nil || WidgetSnapshot.sameVin(selectedVin, vin) else { return }
            items = chargeHeldItems(vin: vin, fresh: items)
            if let seat {
                if detailVehicle?.vinNo == vin {
                    detailVehicle = detailVehicle?.withSeat(seat)
                }
                if let index = vehicles.firstIndex(where: { WidgetSnapshot.sameVin($0.vinNo, vin) }) {
                    vehicles[index] = vehicles[index].withSeat(seat)
                }
            }
            if items.isEmpty, let vehicle = selectedVehicle, WidgetSnapshot.sameVin(vehicle.vinNo, vin) {
                items = [BatteryInfo.fallback(from: vehicle)]
            }
            batteries = items
            batteriesVin = vin
            if let battery = items.first, let current = selectedVehicle, WidgetSnapshot.sameVin(current.vinNo, vin) {
                let patched = current.withBattery(battery)
                if detailVehicle?.vinNo == vin {
                    detailVehicle = (detailVehicle ?? current).withBattery(battery)
                } else {
                    detailVehicle = patched
                }
                if let index = vehicles.firstIndex(where: { WidgetSnapshot.sameVin($0.vinNo, vin) }) {
                    vehicles[index] = vehicles[index].withBattery(battery)
                }
                WidgetSnapshot.publish(from: self)
            }
            if items.isEmpty {
                batteryError = "云端暂未返回电池数据"
                // 没有电池数据也要把刚到的坐垫状态推给小组件
                if seat != nil { WidgetSnapshot.publish(from: self) }
            }
        } catch let error as ZeehoError {
            batteryError = error.localizedDescription
        } catch is CancellationError {
            // 切车时上一个请求被取消，不是错误
        } catch let error as URLError where error.code == .cancelled {
            // 同上
        } catch {
            batteryError = error.localizedDescription
        }
    }

    func clearBattery() {
        batteries = []
        batteriesVin = nil
        batteryError = nil
        chargeHold = nil
    }

    /// 充电态防抖：新读数不是充电中、但上一份是，且没拔出电池——
    /// 45 秒宽限期内沿用上一份充电中数据，不让"充电中"在下拉刷新时闪丢。
    /// 新读数确实是充电中，或电池已拔出，立即清除防抖。
    private func chargeHeldItems(vin: String, fresh items: [BatteryInfo]) -> [BatteryInfo] {
        guard let current = items.first else { return items }
        if current.isLiveCharging || current.isPulledOut {
            chargeHold = nil
            return items
        }
        let previous = batteriesVin == vin ? batteries.first : nil
        guard let previous, previous.isLiveCharging, !previous.isPulledOut else { return items }
        // 只在第一次读到"充电中→未充电"跳变时装一次宽限期，过期后不重 arms，
        // 否则真实停充会被无限按住
        if chargeHold?.vin != vin {
            chargeHold = (vin, Date().addingTimeInterval(45))
        }
        guard let until = chargeHold?.until, until > Date() else {
            chargeHold = nil
            return items
        }
        return [previous]
    }

    // MARK: - Commands

    /// 智能服务到期的车云端下发不到车端，指令一律拦在本地，不让用户白等一场失败
    private func requireSmartService(_ vin: String) throws {
        if lacksSmartService(vin) {
            throw ZeehoError.server(code: "NO_SMART_SERVICE", message: Self.noSmartServiceMessage)
        }
    }

    func toggleLock(_ vehicle: Vehicle) async throws {
        try requireSmartService(vehicle.vinNo)
        let unlocking = vehicle.isLocked
        let res = try await client.post(
            "/v1.0/app/cfmotoserverapp/vehicleSet/network/unlock",
            body: ["vinNo": vehicle.vinNo, "lockFlag": unlocking ? 1 : 0]
        )
        try ZeehoClient.requireOK(res, fallback: unlocking ? "开机失败" : "关机失败")
        applyOptimisticLock(vin: vehicle.vinNo, locked: !unlocking)
        let vin = vehicle.vinNo
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard selectedVin == nil || WidgetSnapshot.sameVin(selectedVin, vin) else { return }
            await loadDetail(vin: vin)
        }
    }

    private func applyOptimisticLock(vin: String, locked: Bool) {
        lockHold = (vin, locked, Date().addingTimeInterval(12))
        applyLock(vin: vin, locked: locked)
    }

    private func applyLockHold() {
        guard let hold = lockHold else { return }
        if hold.until < Date() {
            lockHold = nil
            return
        }
        applyLock(vin: hold.vin, locked: hold.locked)
    }

    private func applyLock(vin: String, locked: Bool) {
        if let index = vehicles.firstIndex(where: { WidgetSnapshot.sameVin($0.vinNo, vin) }) {
            vehicles[index] = vehicles[index].withLocked(locked)
        }
        if let detail = detailVehicle, WidgetSnapshot.sameVin(detail.vinNo, vin) {
            detailVehicle = detail.withLocked(locked)
        }
    }

    func findVehicle(_ vehicle: Vehicle) async throws {
        try requireSmartService(vehicle.vinNo)
        let res = try await client.put(
            "/v1.0/app/cfmotoserverapp/vehicleInfo/control/\(vehicle.vinNo)"
        )
        try ZeehoClient.requireOK(res, fallback: "寻车失败")
    }

    /// 高声寻车：鸣笛 + 闪灯
    func loudFindVehicle(_ vehicle: Vehicle) async throws {
        try requireSmartService(vehicle.vinNo)
        let res = try await client.post(
            "/v1.0/app/cfmotoserverapp/vehicleInfo/controlV2",
            body: ["param": "4", "vin": vehicle.vinNo]
        )
        try ZeehoClient.requireOK(res, fallback: "寻车失败")
    }

    /// 轻量刷新坐垫状态：只拉 vehicleHomePageV2 解析 seat。
    /// IoT 指令执行 + 云端上报有数秒延迟，开坐垫后应由调用方短轮询此方法确认。
    /// 顺带更新智能服务状态——这份额外拿到的 V2 不能白拿。
    func refreshSeat(vin: String) async {
        let v2Res = try? await client.get("/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)")
        updateServiceState(vin: vin, v2: v2Res)
        guard let seat = v2Res.flatMap({ Vehicle.parseSeat(from: $0) }) else { return }
        if detailVehicle?.vinNo == vin {
            detailVehicle = detailVehicle?.withSeat(seat)
        }
        if let index = vehicles.firstIndex(where: { $0.vinNo == vin }) {
            vehicles[index] = vehicles[index].withSeat(seat)
        }
    }

    func openCushion(_ vehicle: Vehicle) async throws {
        try requireSmartService(vehicle.vinNo)
        let res = try await client.put(
            "/v1.0/app/cfmotoserverapp/vehicleSet/propertyTwo/one",
            body: [
                "commond": "28",
                "commondParam": "1",
                "vcu": vehicle.vinNo,
                "version": "v2",
            ]
        )
        try ZeehoClient.requireOK(res, fallback: "坐垫解锁失败")
    }

    private func seedWidgetSnap(for vin: String?) {
        guard let vin, let vehicle = vehicles.first(where: { WidgetSnapshot.sameVin($0.vinNo, vin) }) else { return }
        let previous = WidgetSnapshot.readVin(vin)
        let account = WidgetSnapshot.read()
        var snap = WidgetSnap()
        snap.loggedIn = true
        if let account {
            snap.pointsTotal = account.pointsTotal
            snap.pointsToday = account.pointsToday
            snap.signedToday = account.signedToday
            snap.communityDone = account.communityDone
            snap.continueDays = account.continueDays
            snap.totalSignCount = account.totalSignCount
            snap.todaySignScore = account.todaySignScore
            snap.lotteryLeft = account.lotteryLeft
            snap.lotteryText = account.lotteryText
            snap.lotteryClaimed = account.lotteryClaimed
            snap.lotteryScore = account.lotteryScore
        }
        if let previous {
            snap.todayKm = previous.todayKm
            snap.todayMin = previous.todayMin
            snap.lastKm = previous.lastKm
            snap.lastMin = previous.lastMin
            snap.accel = previous.accel
            snap.brake = previous.brake
            snap.maxSpeed = previous.maxSpeed
            snap.tireText = previous.tireText
            snap.tireBound = previous.tireBound
        }
        snap.vin = vehicle.vinNo
        snap.name = vehicle.name
        snap.soc = vehicle.socKnown ? vehicle.soc : (previous?.soc ?? 0)
        snap.socKnown = vehicle.socKnown
        snap.rangeKm = vehicle.rangeKm > 0 ? vehicle.rangeKm : (previous?.rangeKm ?? 0)
        snap.charging = vehicle.isCharging
        snap.locked = vehicle.isLocked
        snap.online = vehicle.isOnline
        if let seat = vehicle.seat {
            snap.seatClosed = seat.isClosed ? 1 : 0
            snap.seatAt = seat.sampledAt?.timeIntervalSince1970 ?? 0
        } else if let previous, previous.seatClosed == 0 || previous.seatClosed == 1 {
            snap.seatClosed = previous.seatClosed
            snap.seatAt = previous.seatAt
        }
        snap.imageURL = vehicle.imageURL?.absoluteString ?? previous?.imageURL ?? ""
        snap.imageData = nil
        persistVehicleImage(vehicle)
        snap.updatedAt = Date().timeIntervalSince1970
        WidgetSnapshot.write(snap)
    }

    private func persistVehicleImage(_ vehicle: Vehicle) {
        guard let url = vehicle.imageURL else { return }
        if let image = ResourceCache.cachedImage(url),
           let data = image.pngData() {
            WidgetSnapshot.saveImage(data, vin: vehicle.vinNo)
            return
        }
        if let file = ResourceCache.existingFile(for: url, folder: "images"),
           let data = try? Data(contentsOf: file), !data.isEmpty {
            WidgetSnapshot.saveImage(data, vin: vehicle.vinNo)
        }
    }

    // MARK: - Response helpers

    private static func accessToken(_ data: Any?) -> String? {
        guard let map = data as? [String: Any] else { return nil }
        if let info = map["tokenInfo"] as? [String: Any] {
            for key in ["access_token", "accessToken", "token"] {
                if let value = info[key] as? String, !value.isEmpty { return value }
            }
        }
        for key in ["token", "access_token", "accessToken"] {
            if let value = map[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    /// 登录响应里的 refresh_token / expires_in（tokenInfo 内层或 data 顶层）
    private static func sessionTokenInfo(from data: Any?) -> (refresh: String?, expiresIn: TimeInterval?) {
        guard let map = data as? [String: Any] else { return (nil, nil) }
        let info = (map["tokenInfo"] as? [String: Any]) ?? map
        var refresh: String? = nil
        for key in ["refresh_token", "refreshToken"] {
            if let value = info[key] as? String, !value.isEmpty {
                refresh = value
                break
            }
        }
        var expiresIn: TimeInterval? = nil
        let raw = info["expires_in"] ?? info["expiresIn"]
        if let number = raw as? NSNumber {
            expiresIn = number.doubleValue
        } else if let text = raw as? String, let parsed = Double(text) {
            expiresIn = parsed
        }
        return (refresh, expiresIn)
    }

    static func userId(from data: Any?) -> String? {
        guard let map = data as? [String: Any] else { return nil }
        for key in ["userId", "uid", "id", "user_id"] {
            if let value = map[key] {
                let text = "\(value)"
                if !text.isEmpty { return text }
            }
        }
        if let info = map["tokenInfo"] as? [String: Any] {
            for key in ["userId", "uid", "id", "user_id"] {
                if let value = info[key] {
                    let text = "\(value)"
                    if !text.isEmpty, text != "<null>" { return text }
                }
            }
        }
        if let info = map["userInfo"] as? [String: Any] {
            return userId(from: info)
        }
        return nil
    }
}
