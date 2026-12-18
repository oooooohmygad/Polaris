import SwiftUI

/// Foreground + charging-only background refresh rooted above all four tabs, independent of VehicleView.
/// - 非充电时：退后台立即停止，零后台耗电；
/// - 充电中（未满 100%）：保持轮询并配合充电专用后台保活持续刷新锁屏/灵动岛，充满 100% 或拔枪后自动停止。
@MainActor
struct PolarisChargeRefreshModifier: ViewModifier {
    @ObservedObject var model: AppModel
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
        let key = Key(
            shouldRun: isForeground || keepBackgroundCharging,
            loggedIn: model.isLoggedIn,
            vin: vin
        )
        return content
            .onChange(of: scenePhase) { _, phase in
                if phase != .active, keepBackgroundCharging {
                    PolarisChargeBackgroundKeepAlive.shared.renewBackgroundTaskIfNeeded()
                    PolarisChargeLiveActivityController.extendStaleForBackground()
                }
            }
            .onChange(of: model.isLoggedIn) { _, loggedIn in
                if !loggedIn {
                    keepBackgroundCharging = false
                    PolarisChargeBackgroundKeepAlive.shared.setChargingActive(false)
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
                    if needsBackground || isForeground {
                        PolarisChargeLiveActivityController.refreshStale()
                    }

                    // 后台/锁屏且不再需要继续充电刷新：立即退出循环，避免空跑
                    if scenePhase != .active && !needsBackground {
                        return
                    }

                    let delay: UInt64 = (scenePhase == .active)
                        ? PolarisChargeRefreshCoordinator.interval(charging: charging)
                        : PolarisChargeRefreshCoordinator.backgroundChargingInterval
                    do { try await Task.sleep(nanoseconds: delay) }
                    catch { return }
                }
            }
    }
}
