import Combine
import Foundation
import Network
import UIKit
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var isLoggedIn: Bool
    /// 本地设备模式：未登录云端账号（或后续迁移至小牛平台期间）仍可完整使用蓝牙外设、仪表、投屏与续航自学习
    @Published private(set) var isLocalOnlyMode: Bool
    /// 当前选择的平台（极核 / 小牛预留 / 本地设备模式）
    @Published private(set) var activePlatform: VehiclePlatformKind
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
    /// 首次车辆列表拉取是否已结束：已登录冷启动首帧尚未进入 loadVehicles() 前，
    /// 用它拦截 emptyState，避免闪出「账号下还没有车辆」
    @Published private(set) var hasCompletedInitialVehicleLoad = false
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
            chargeRefresh.cancel()
            ChargeLiveActivityController.endAll()
            // 换车后旧电池数据必须清掉，否则详情页会显示上一台车的电压温度/充电态
            batteries = []
            batteriesVin = nil
            batteryError = nil
            tire = nil
            detailVehicle = nil
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    @Published var errorMessage: String?
    /// 最近一次车辆数据成功刷新的时间（轮询/下拉/回前台都会更新）
    @Published private(set) var lastUpdatedAt: Date?

    /// 开关机刚发出时云端锁态会滞后，这段时间内别用列表/详情把乐观状态盖回去
    private var lockHold: (vin: String, locked: Bool, until: Date)?
    /// 充电态防抖：下拉刷新/轮询瞬间云端偶尔回报"未充电"（数据断流/缓存刷新），
    /// 上一刻还在充电就按住旧状态 45 秒，避免主页"充电中"闪丢、过一会才回来
    private var chargeHold: (vin: String, until: Date)?

    private static let vinKey = "jihe.selected.vin"
    private static let localOnlyKey = "polaris.platform.localOnly"
    private static let activePlatformKey = "polaris.platform.active"

    /// 是否允许进入主界面（已登录云端，或主动进入本地设备模式）
    var canEnterMainApp: Bool {
        isLoggedIn || isLocalOnlyMode
    }

    private let client: ZeehoClient

    /// 网络可达性监听：国行 iOS「无线数据」权限弹窗期间请求必失败，
    /// 路径变为可用（权限放行/网络恢复）时补拉一次车辆列表，
    /// 否则首页会一直空着，只能退出重登才恢复
    private let pathMonitor = NWPathMonitor()
    private var didLoadOnPathReady = false

    init(client: ZeehoClient = .shared) {
        self.client = client
        let loggedIn = client.isLoggedIn
        self.isLoggedIn = loggedIn
        let savedLocalOnly = UserDefaults.standard.bool(forKey: Self.localOnlyKey)
        let initialLocalOnly = !loggedIn && savedLocalOnly
        self.isLocalOnlyMode = initialLocalOnly
        if let rawPlatform = UserDefaults.standard.string(forKey: Self.activePlatformKey),
           let parsed = VehiclePlatformKind(rawValue: rawPlatform) {
            self.activePlatform = loggedIn && parsed == .localOnly ? .zeeho : parsed
        } else {
            self.activePlatform = initialLocalOnly ? .localOnly : .zeeho
        }
        let saved = UserDefaults.standard.string(forKey: Self.vinKey)
        self.selectedVin = (saved?.isEmpty == false) ? saved : nil
        WidgetSnapshot.persistSelectedVin(self.selectedVin)
        startPathMonitor()
        Self.warmCachedHeroModels(preferring: self.selectedVin)
    }

    /// 启动/列表就绪后按磁盘车模预热 WKWebView：当前选中车立刻预热，其余车错峰串行，
    /// 避免并行预热抢占 CPU/GPU 拖慢当前车加载。
    static func warmCachedHeroModels(preferring vin: String?) {
        let pinned = HeroAssetCache.pinnedGLBs()
        let ordered = pinned.sorted { a, b in
            if let vin {
                if a.vin == vin { return true }
                if b.vin == vin { return false }
            }
            return a.vin < b.vin
        }
        let items = Array(ordered.prefix(3))
        Task { @MainActor in
            guard let first = items.first else { return }
            ModelViewerWebView.warmVehicle(vin: first.vin, glbFile: first.file)
            guard items.count > 1 else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            for item in items.dropFirst() {
                ModelViewerWebView.warmVehicle(vin: item.vin, glbFile: item.file)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// 列表就绪后后台串行预取 GLB（当前车优先），下载完预热 WebView。
    static func prefetchHeroModels(_ vehicles: [Vehicle], preferring preferredVin: String?) {
        let candidates = vehicles.prefix(3).sorted { a, b in
            if let preferredVin {
                if a.vinNo == preferredVin { return true }
                if b.vinNo == preferredVin { return false }
            }
            return a.vinNo < b.vinNo
        }
        let jobs: [(vin: String, url: URL)] = candidates.compactMap { vehicle in
            guard vehicle.isGLBModel, let url = vehicle.model3DURL, HeroAssetCache.glb(for: vehicle.vinNo) == nil else { return nil }
            return (vehicle.vinNo, url)
        }
        Task { @MainActor in
            for job in jobs {
                if let file = try? await GLBModelStore.localFile(for: job.url, vin: job.vin) {
                    ModelViewerWebView.warmVehicle(vin: job.vin, glbFile: file)
                }
            }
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
        // token 剩余不足 3 天先静默续期，别等首轮请求 401 才走被动刷新
        if client.refreshToken?.isEmpty == false {
            let remain = client.tokenExpiresAt - Date().timeIntervalSince1970
            if client.tokenExpiresAt <= 0 || remain < 3 * 86400 {
                Task { [client] in _ = await client.refreshAccessToken() }
            }
        }
        await loadVehicles()
        // 网络权限刚放行时首拉常常直接失败（国行「无线数据」弹窗期间）：
        // 车辆列表仍为空就小步重试几轮，等权限/网络真正就绪
        for _ in 0..<5 {
            guard isLoggedIn, vehicles.isEmpty, !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await loadVehicles()
            if !vehicles.isEmpty { return }
        }
    }

    func loadVehicles() async {
        guard isLoggedIn else { return }
        loading = true
        var finished = true
        defer {
            loading = false
            if finished { hasCompletedInitialVehicleLoad = true }
        }
        do {
            let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicle/list")
            let code = ZeehoClient.codeString(response["code"])
            if !code.isEmpty && code != "10000" {
                let err = ZeehoClient.errorText(response) ?? "车辆列表加载失败"
                errorMessage = err
                PolarisDiagnosticLog.log("CLOUD", "车辆列表加载失败（code=\(code)）：\(err)")
                return
            }
            vehicles = Vehicle.list(from: response)
            if selectedVin == nil { selectedVin = vehicles.first?.vinNo }
            if let current = selectedVehicle {
                VehiclePowerMonitor.shared.setCurrentVin(current.vinNo)
                PolarisDiagnosticLog.log("CLOUD", "车辆列表加载成功：\(vehicles.count) 台，当前=\(current.name) 电量=\(current.soc)%")
            }
            if (client.userId ?? "").isEmpty, let id = Self.userId(from: response["data"]) {
                client.userId = id
            }
            applyLockHold()
            errorMessage = nil
            didLoadOnPathReady = true
            prefetchModelsInBackground()
            Self.prefetchHeroModels(vehicles, preferring: selectedVin)
            Self.warmCachedHeroModels(preferring: selectedVin)
        } catch let error as ZeehoError {
            if case .unauthorized = error {
                isLoggedIn = false
            }
            errorMessage = error.localizedDescription
            PolarisDiagnosticLog.log("CLOUD", "车辆列表请求异常：\(error.localizedDescription)")
        } catch is CancellationError {
            // 页面刷新打断，忽略，不把未完成的首轮拉取标记为已结束
            finished = false
        } catch {
            errorMessage = error.localizedDescription
            PolarisDiagnosticLog.log("CLOUD", "车辆列表请求失败：\(error.localizedDescription)")
        }
    }

    private var prefetchTask: Task<Void, Never>?

    /// 联网时后台预取其他车辆的 3D 模型：切到没缓存过的车（尤其已在
    /// 仪表 Wi-Fi 等无互联网网络时）也有缓存可用，不用现场下载失败。
    func prefetchModelsInBackground() {
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            let vins = await MainActor.run { self.vehicles.map(\.vinNo) }
            for vin in vins {
                guard !Task.isCancelled else { return }
                await self.prefetchModelIfNeeded(vin: vin)
            }
        }
    }

    private func prefetchModelIfNeeded(vin: String) async {
        do {
            let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicleHomePage/\(vin)")
            let code = ZeehoClient.codeString(response["code"])
            guard code.isEmpty || code == "10000",
                  var json = Self.detailPayload(response) else { return }
            json["vinNo"] = vin
            if let nested = json["vehicleInfo"] as? [String: Any] {
                json.merge(nested) { current, _ in current }
            }
            guard let parsed = Vehicle(json: json),
                  let url = parsed.model3DURL, parsed.isGLBModel,
                  GLBModelStore.cached(vin: vin, remote: url) == nil else { return }
            _ = try await GLBModelStore.localFile(for: url, vin: vin)
        } catch is CancellationError {
        } catch {
            // 静默失败：联网后重新进入会再预取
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
        isLoggedIn = true
        isLocalOnlyMode = false
        activePlatform = .zeeho
        UserDefaults.standard.set(false, forKey: Self.localOnlyKey)
        UserDefaults.standard.set(VehiclePlatformKind.zeeho.rawValue, forKey: Self.activePlatformKey)
        await loadVehicles()
    }

    /// 进入纯本地设备模式（无需登录极核云端账号，蓝牙外设 / 仪表 / 投屏 / 续航自学习全部可用）。
    func enterLocalOnlyMode() {
        isLocalOnlyMode = true
        activePlatform = .localOnly
        hasCompletedInitialVehicleLoad = true
        UserDefaults.standard.set(true, forKey: Self.localOnlyKey)
        UserDefaults.standard.set(VehiclePlatformKind.localOnly.rawValue, forKey: Self.activePlatformKey)
    }

    /// 退出本地设备模式，返回登录页以接入云端账号。
    func exitLocalOnlyMode() {
        isLocalOnlyMode = false
        UserDefaults.standard.set(false, forKey: Self.localOnlyKey)
        if activePlatform == .localOnly {
            activePlatform = .zeeho
            UserDefaults.standard.set(VehiclePlatformKind.zeeho.rawValue, forKey: Self.activePlatformKey)
        }
    }

    /// 切换记录的目标平台（小牛 NIU 现阶段为预留占位，不发起伪造网络请求）。
    func selectPlatform(_ kind: VehiclePlatformKind) {
        activePlatform = kind
        UserDefaults.standard.set(kind.rawValue, forKey: Self.activePlatformKey)
    }

    func logout() {
        chargeRefresh.cancel()
        ChargeLiveActivityController.endAll()
        client.clearSession()
        prefetchTask?.cancel()
        prefetchTask = nil
        vehicles = []
        batteries = []
        selectedVin = nil
        errorMessage = nil
        batteryError = nil
        hasCompletedInitialVehicleLoad = false
        VehiclePowerMonitor.shared.clear()
        isLocalOnlyMode = false
        UserDefaults.standard.set(false, forKey: Self.localOnlyKey)
        isLoggedIn = false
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

        client.token = trimmed
        do {
            let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicle/list")
            let code = ZeehoClient.codeString(response["code"])
            guard code.isEmpty || code == "10000" else {
                client.clearSession()
                throw ZeehoError.server(
                    code: code,
                    message: ZeehoClient.errorText(response) ?? "Token 无效或已过期"
                )
            }
            vehicles = Vehicle.list(from: response)
            if selectedVin == nil { selectedVin = vehicles.first?.vinNo }
            if let current = selectedVehicle {
                VehiclePowerMonitor.shared.setCurrentVin(current.vinNo)
            }
            if (client.userId ?? "").isEmpty, let id = Self.userId(from: response["data"]) {
                client.userId = id
            }
            errorMessage = nil
            hasCompletedInitialVehicleLoad = true
            isLoggedIn = true
            isLocalOnlyMode = false
            activePlatform = .zeeho
            UserDefaults.standard.set(false, forKey: Self.localOnlyKey)
            UserDefaults.standard.set(VehiclePlatformKind.zeeho.rawValue, forKey: Self.activePlatformKey)
            prefetchModelsInBackground()
            Self.prefetchHeroModels(vehicles, preferring: selectedVin)
            Self.warmCachedHeroModels(preferring: selectedVin)
        } catch {
            client.clearSession()
            throw error
        }
    }

    func refreshAll() async {
        await loadVehicles()
        if let vin = selectedVehicle?.vinNo {
            if let current = selectedVehicle {
                VehiclePowerMonitor.shared.setCurrentVin(current.vinNo)
            }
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

    /// 车辆首页接口：胎压、电压、温度、3D 模型这类细节只有这里带
    func loadDetail(vin: String) async {
        detailLoading = true
        defer { detailLoading = false }
        do {
            let response = try await client.get("/v1.0/app/cfmotoserverapp/vehicleHomePage/\(vin)")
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
            if let current = selectedVehicle {
                VehiclePowerMonitor.shared.sync(vin: current.vinNo, isLocked: current.isLocked)
            }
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

    private let chargeRefresh = PolarisChargeRefreshCoordinator()
    /// 最近一次真正把「云端实时电池读数」提交给界面/灵动岛的时间。
    /// ChargeRefreshModifier 用它判断本轮是否拿到新鲜数据：只有新鲜数据才续
    /// 灵动岛 staleDate，否则让 staleDate 自然过期翻「待刷新」——过去无条件续命，
    /// 把「云端断流/只回 chargeState 无 soc」导致的 soc 冻结掩盖成「一直在充电中」。
    private(set) var lastChargeCommittedAt: Date?

    func loadBattery(vin: String, quiet: Bool = false) async {
        guard isLoggedIn, WidgetSnapshot.sameVin(selectedVehicle?.vinNo, vin) else { return }
        if !quiet { batteryLoading = true }
        defer { if !quiet { batteryLoading = false } }
        await chargeRefresh.refresh(vin: vin) { [weak self] in
            await self?.fetchBattery(vin: vin)
        }
    }

    private func fetchBattery(vin: String) async {
        batteryError = nil

        do {
            // V2 给充电骨架（功率/充满文案），batteryInfo 覆盖 soc/电压/电流
            async let v2Task = client.get("/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)", fresh: true)
            async let infoTask = client.get("/v1.0/app/cfmotoserverapp/batteryInfo/\(vin)", fresh: true)
            let v2Res = PolarisChargeBatteryFusion.acceptedPayload(try? await v2Task)
            let infoRes = PolarisChargeBatteryFusion.acceptedPayload(try? await infoTask)
            // 同一份 V2 还带坐垫锁状态，别浪费一次请求
            let seat = Vehicle.parseSeat(from: v2Res)

            let observed = PolarisChargeBatteryFusion.observed(live: BatteryInfo.parse(infoRes),
                                                             skeleton: BatteryInfo.parse(v2Res))
            var items = observed.map { [$0] } ?? []

            if let id = items.first?.detailId, !id.isEmpty, !id.hasPrefix("battery-") {
                let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
                if let detail = try? await client.get("/v1.0/app/cfmotoserverapp/batteryInfo/detail/\(encoded)"),
                   let extra = BatteryInfo.parse(PolarisChargeBatteryFusion.acceptedPayload(detail)).first,
                   let base = items.first {
                    // Detail enriches missing fields; it must not overwrite the live endpoint's SOC/status.
                    items = [extra.merged(with: base)]
                }
            }

            guard !Task.isCancelled, isLoggedIn, WidgetSnapshot.sameVin(selectedVehicle?.vinNo, vin) else { return }
            let freshBattery = items.first
            // A failed poll must not replace a known charging reading or renew its activity timestamp.
            if freshBattery == nil, liveBatteryOfSelected != nil {
                batteryError = "云端暂未返回电池数据"
                PolarisDiagnosticLog.log("CHARGE", "云端暂未返回电池数据（v2/batteryInfo 均为空，保持上次充电读数）")
                return
            }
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
            if freshBattery != nil {
                lastChargeCommittedAt = Date()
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
                // Only committed, non-held cloud observations can refresh Live Activity freshness.
                if let freshBattery, freshBattery == battery,
                   let sample = PolarisChargeBatteryFusion.activitySample(observed) {
                    ChargeLiveActivityController.sync(vehicle: patched, battery: sample)
                }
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
        chargeRefresh.cancel()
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

    func toggleLock(_ vehicle: Vehicle) async throws {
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
        if selectedVin == nil || WidgetSnapshot.sameVin(selectedVin, vin) {
            VehiclePowerMonitor.shared.sync(vin: vin, isLocked: locked)
        }
    }

    func findVehicle(_ vehicle: Vehicle) async throws {
        let res = try await client.put(
            "/v1.0/app/cfmotoserverapp/vehicleInfo/control/\(vehicle.vinNo)"
        )
        try ZeehoClient.requireOK(res, fallback: "寻车失败")
    }

    /// 高声寻车：鸣笛 + 闪灯
    func loudFindVehicle(_ vehicle: Vehicle) async throws {
        let res = try await client.post(
            "/v1.0/app/cfmotoserverapp/vehicleInfo/controlV2",
            body: ["param": "4", "vin": vehicle.vinNo]
        )
        try ZeehoClient.requireOK(res, fallback: "寻车失败")
    }

    /// 轻量刷新坐垫状态：只拉 vehicleHomePageV2 解析 seat。
    /// IoT 指令执行 + 云端上报有数秒延迟，开坐垫后应由调用方短轮询此方法确认。
    func refreshSeat(vin: String) async {
        let v2Res = try? await client.get("/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)")
        guard let seat = v2Res.flatMap({ Vehicle.parseSeat(from: $0) }) else { return }
        if detailVehicle?.vinNo == vin {
            detailVehicle = detailVehicle?.withSeat(seat)
        }
        if let index = vehicles.firstIndex(where: { $0.vinNo == vin }) {
            vehicles[index] = vehicles[index].withSeat(seat)
        }
    }

    func openCushion(_ vehicle: Vehicle) async throws {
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
        if let info = map["userInfo"] as? [String: Any] {
            return userId(from: info)
        }
        return nil
    }
}
