import SwiftUI

/// Foreground + charging-only background refresh rooted above all four tabs, independent of VehicleView.
/// - 非充电时：退后台立即停止，零后台耗电；
/// - 充电中（未满 100%）：保持轮询并配合充电专用后台保活持续刷新锁屏/灵动岛，充满 100% 或拔枪后自动停止。
@MainActor
struct PolarisChargeRefreshModifier: ViewModifier {
    @ObservedObject var model: AppModel
    @ObservedObject private var keepAlive = PolarisChargeBackgroundKeepAlive.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var keepBackgroundCharging = false

    private struct Key: Equatable {
        var shouldRun: Bool
        var loggedIn: Bool
        var vin: String?
    }

    func body(content: Content) -> some View {
        let vin = model.selectedVehicle?.vinNo
        let isForeground = (scenePhase == .active)
        let backgroundActive = keepBackgroundCharging || keepAlive.isActive
        let key = Key(
            shouldRun: isForeground || backgroundActive,
            loggedIn: model.isLoggedIn,
            vin: vin
        )
        return content
            .onAppear {
                wireBackgroundFallbackTimer()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active, (keepBackgroundCharging || keepAlive.isActive) {
                    PolarisChargeBackgroundKeepAlive.shared.activateForBackgroundTransition()
                    PolarisChargeLiveActivityController.extendStaleForBackground()
                }
            }
            .onChange(of: model.isLoggedIn) { _, loggedIn in
                if !loggedIn {
                    keepBackgroundCharging = false
                    PolarisChargeBackgroundKeepAlive.shared.onBackgroundTick = nil
                    PolarisChargeBackgroundKeepAlive.shared.setChargingActive(false)
                } else {
                    wireBackgroundFallbackTimer()
                }
            }
            .task(id: key) {
                guard key.shouldRun, key.loggedIn, let vin = key.vin else {
                    if !key.loggedIn || key.vin == nil {
                        keepBackgroundCharging = false
                        PolarisChargeBackgroundKeepAlive.shared.setChargingActive(false)
                    }
                    return
                }
                while !Task.isCancelled {
                    guard model.isLoggedIn, WidgetSnapshot.sameVin(model.selectedVehicle?.vinNo, vin) else {
                        keepBackgroundCharging = false
                        PolarisChargeBackgroundKeepAlive.shared.setChargingActive(false)
                        return
                    }
                    await model.loadBattery(vin: vin, quiet: true)
                    guard !Task.isCancelled else { return }

                    let live = model.liveBatteryOfSelected
                    let charging = live?.isLiveCharging == true
                    let soc = live?.level ?? 0
                    let needsBackground = charging && soc < 100 && PolarisChargeBackgroundKeepAlive.enabled
                    if keepBackgroundCharging != needsBackground {
                        keepBackgroundCharging = needsBackground
                    }
                    PolarisChargeBackgroundKeepAlive.shared.setChargingActive(needsBackground)
                    // 只有本轮确实提交了新的云端电池读数才续 staleDate；
                    // 否则让 sync 写入的 3/5 分钟宽限自然过期翻「待刷新」。
                    if (needsBackground || isForeground),
                       Date().timeIntervalSince(model.lastChargeCommittedAt ?? .distantPast) < 45 {
                        PolarisChargeLiveActivityController.refreshStale()
                    }

                    // 后台/锁屏且不再需要继续充电刷新：立即退出循环，避免空跑
                    let isCurrentlyActive = (UIApplication.shared.applicationState == .active)
                    if !isCurrentlyActive && !needsBackground {
                        return
                    }

                    let delay: UInt64 = isCurrentlyActive
                        ? PolarisChargeRefreshCoordinator.interval(charging: charging)
                        : PolarisChargeRefreshCoordinator.backgroundChargingInterval
                    do { try await Task.sleep(nanoseconds: delay) }
                    catch { return }
                }
            }
    }

    /// 独立 `DispatchSourceTimer` 心跳兜底：锁屏后 SwiftUI `.task` 暂停，由 `PolarisChargeBackgroundKeepAlive`
    /// 每 20 秒驱动一次拉电并同步灵动岛（100% 或拔枪后自动停止释放）。
    private func wireBackgroundFallbackTimer() {
        PolarisChargeBackgroundKeepAlive.shared.onBackgroundTick = { [weak model] in
            guard let model, model.isLoggedIn, let vin = model.selectedVehicle?.vinNo else { return }
            let now = Date()
            if let committed = model.lastChargeCommittedAt, now.timeIntervalSince(committed) < 15 {
                return
            }
            Task { @MainActor in
                await model.loadBattery(vin: vin, quiet: true)
                let live = model.liveBatteryOfSelected
                let charging = live?.isLiveCharging == true
                let soc = live?.level ?? 0
                let needsBackground = charging && soc < 100 && PolarisChargeBackgroundKeepAlive.enabled
                PolarisChargeBackgroundKeepAlive.shared.setChargingActive(needsBackground)
                if needsBackground, Date().timeIntervalSince(model.lastChargeCommittedAt ?? .distantPast) < 45 {
                    PolarisChargeLiveActivityController.refreshStale()
                }
            }
        }
    }
}
