import Foundation

/// Coordinates the existing host device stores without creating new stores, timers or BLE connections.
/// The view continues to own the instances and decide when lifecycle events occur.
@MainActor
struct PolarisDeviceConnectionLifecycle {
    let ble: DeviceBLEManager
    let bmsStore: BMSStore
    let headlightStore: MotorStore
    let chargerStore: ChargerStore
    let benfuChargerStore: BenfuChargerStore
    let dianjingStore: DianjingStore
    let lampStore: LampStore
    let blueBabeStore: BlueBabeMeterStore
    let zxStore: ZxMeterStore
    let dlStore: DLMeterStore
    let luXingStore: LuXingMeterStore
    let suniuStore: SuniuMeterStore
    let waterCoolerStore: WaterCoolerStore
    let dashcamStore: DashcamStore

    func reconnectSavedDevices() {
        ble.autoConnectSavedDevice()
    }

    /// Leave the device tab without stopping connected device polling.
    func leaveDeviceTab() {
        ble.stopScan()
        dashcamStore.stopLive()
    }

    /// 已连接的每一类各自跑自己的 Store（多类可同时轮询）。
    func syncListPolling() {
        let kinds = Set(ble.connectedDevices.keys)
        if kinds.isEmpty {
            pauseStores()
            return
        }

        if kinds.contains(.bms) {
            bmsStore.attach(ble)
            bmsStore.startPolling()
        } else {
            bmsStore.stopPolling()
            bmsStore.deactivate()
        }

        if kinds.contains(.shilanLight) {
            headlightStore.attach(ble, handlerKey: "headlight")
            if !headlightStore.paramsLoaded { headlightStore.loadParams() }
        } else {
            headlightStore.deactivate()
        }

        if kinds.contains(.charger) {
            chargerStore.attach(ble)
            chargerStore.startPolling()
        } else {
            chargerStore.deactivate()
        }

        if kinds.contains(.chargerBenfu) {
            benfuChargerStore.attach(ble)
            benfuChargerStore.startPolling()
        } else {
            benfuChargerStore.deactivate()
        }

        if kinds.contains(.dianjingMeter) {
            dianjingStore.attach(ble)
            dianjingStore.startPolling()
        } else {
            dianjingStore.deactivate()
        }

        if kinds.contains(.lamp) {
            lampStore.attach(ble)
        } else {
            lampStore.deactivate()
        }

        if kinds.contains(.meterBlueBabe) {
            blueBabeStore.attach(ble)
            blueBabeStore.startPolling()
        } else {
            blueBabeStore.deactivate()
        }

        if kinds.contains(.meterZX) {
            zxStore.attach(ble)
            zxStore.startPolling()
        } else {
            zxStore.deactivate()
        }

        if kinds.contains(.meterDL) {
            dlStore.attach(ble)
            dlStore.startPolling()
        } else {
            dlStore.deactivate()
        }

        if kinds.contains(.meterLuXing) {
            luXingStore.attach(ble)
            luXingStore.startPolling()
        } else {
            luXingStore.deactivate()
        }

        if kinds.contains(.meterSuniu) {
            suniuStore.attach(ble)
            suniuStore.startPolling()
        } else {
            suniuStore.deactivate()
        }

        if kinds.contains(.waterCooler) {
            waterCoolerStore.attach(ble)
        } else {
            waterCoolerStore.deactivate()
        }
    }

    /// 停掉全部 Store 的轮询与回调（连接状态不动）；回到设备页由 syncListPolling 恢复
    private func pauseStores() {
        bmsStore.stopPolling()
        headlightStore.deactivate()
        chargerStore.deactivate()
        benfuChargerStore.deactivate()
        dianjingStore.deactivate()
        lampStore.deactivate()
        blueBabeStore.stopPolling()
        zxStore.stopPolling()
        dlStore.stopPolling()
        luXingStore.stopPolling()
        suniuStore.stopPolling()
        waterCoolerStore.deactivate()
    }

    /// 清除全部蓝牙缓存并断开：BLE 记忆/扫描/日志 + 各设备 Store 缓存
    func clearAllBleCaches(forgetNativeDevices: () -> Void) {
        forgetNativeDevices()
        ble.disconnectAndClearAll()
        bmsStore.clearCache()
        headlightStore.clearCache()
        chargerStore.clearCache()
        benfuChargerStore.clearCache()
        dianjingStore.clearCache()
        lampStore.clearCache()
        blueBabeStore.clearCache()
        zxStore.clearCache()
        dlStore.clearCache()
        luXingStore.clearCache()
        suniuStore.clearCache()
        waterCoolerStore.clearCache()
        syncListPolling()
    }
}
