import SwiftUI

/// 调试和维护入口与日常启停分开，进入后由用户选择要读取或修改的项目。
struct ChargerServiceView: View {
    @ObservedObject var store: ChargerStore
    let onUnlock: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var operation: String?
    @State private var result: String?
    @State private var failed = false
    @State private var edit: Edit?
    @State private var input = ""
    @State private var repeatedPassword = ""
    @State private var confirmation: MaintenanceAction?

    private var ready: Bool { store.connected && operation == nil && store.pendingCommandName == nil }

    var body: some View {
        NavigationStack {
            List {
                Section("设备诊断") {
                    NavigationLink("设备信息") { deviceInformation }
                    NavigationLink("保护与运行计数") { protectionCounts }
                    NavigationLink("全部实时读数") { ChargerLiveDataView(store: store) }
                }
                Section("参数维护") {
                    ForEach(ChargerSettingsBlock.service, id: \.key) { block in
                        NavigationLink(block.title) { parameterPage(block) }
                    }
                    NavigationLink("按仪表读数校准") { calibrationCommands }
                    Button("保存应用参数") { startControl(.saveApplication) }
                        .disabled(!ready)
                }
                Section("蓝牙和备份") {
                    NavigationLink("蓝牙参数") { bluetoothPage }
                    NavigationLink("备份与恢复") { backupPage }
                    NavigationLink("设备密码") { passwordPage }
                }
            }
            .navigationTitle("设备维护")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.disabled(operation != nil)
                }
            }
            .safeAreaInset(edge: .bottom) { feedback }
        }
        .interactiveDismissDisabled(operation != nil)
        .sheet(item: $edit) { item in
            NavigationStack {
                Form {
                    Section {
                        if case .parameter(let parameter) = item, !parameter.options.isEmpty {
                            Picker("选项", selection: $input) {
                                ForEach(Array(parameter.options.enumerated()), id: \.offset) { index, label in
                                    Text(label).tag(String(index))
                                }
                            }
                        } else if case .password = item {
                            SecureField("新密码", text: $input)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("再次输入新密码", text: $repeatedPassword)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            TextField(item.placeholder, text: $input)
                                .keyboardType(item.keyboard)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                    if case .measurement = item {
                        Text("填入外接仪表的实际读数，并核对要校准的测量通道。")
                    }
                    if let result, failed {
                        Text(result).foregroundStyle(.red)
                    }
                }
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { edit = nil }.disabled(operation != nil)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(operation == nil ? "写入" : "处理中…") { submit(item) }
                            .disabled(!ready || input.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .interactiveDismissDisabled(operation != nil)
            .onDisappear {
                if case .password = item {
                    input = ""
                    repeatedPassword = ""
                }
            }
        }
        .confirmationDialog(
            confirmation?.title ?? "确认操作",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible,
            presenting: confirmation
        ) { action in
            Button(action.title, role: .destructive) { perform(action) }
        } message: { action in
            Text(action.effect)
        }
    }

    @ViewBuilder
    private var feedback: some View {
        if let operation {
            ProgressView(operation)
                .frame(maxWidth: .infinity)
                .padding()
                .background(.regularMaterial)
        } else if let result {
            HStack {
                Label(result, systemImage: failed ? "exclamationmark.circle" : "checkmark.circle")
                    .foregroundStyle(failed ? Color.red : Color.primary)
                Spacer()
                Button("关闭") { self.result = nil }
                    .frame(minWidth: 44, minHeight: 44)
            }
            .font(.subheadline)
            .padding(.horizontal, 16)
            .background(.regularMaterial)
        }
    }

    private var deviceInformation: some View {
        List {
            Section("设备信息") {
                Button("读取设备信息") { read(.factory) }.disabled(!ready)
                ForEach(store.factoryInformation.keys.sorted(), id: \.self) { key in
                    LabeledContent(key, value: store.factoryInformation[key] ?? "—")
                }
            }
            Section("蓝牙版本") {
                if let bluetooth = store.bluetoothSettings?.firmware {
                    LabeledContent("蓝牙固件", value: bluetooth)
                }
                Button("读取蓝牙版本") { readBluetooth() }.disabled(!ready)
            }
        }
        .navigationTitle("设备信息")
    }

    private var protectionCounts: some View {
        List {
            Button("读取保护次数") { readProtectionCounts() }.disabled(!ready)
            Section("保护计数") {
                ForEach(Self.protectionLabels, id: \.key) { counter in
                    LabeledContent(counter.title, value: store.protectCounts[counter.key].map {
                        $0.formatted(.number.precision(.fractionLength(0)))
                    } ?? "—")
                }
            }
            Section("维护") {
                ForEach(Self.counterActions) { action in controlRow(action) }
            }
        }
        .navigationTitle("保护与运行计数")
    }

    private func parameterPage(_ block: ChargerSettingsBlock) -> some View {
        List {
            Section {
                Button("读取\(block.title)") { read(block) }.disabled(!ready)
                ForEach(ChargerRealtimeTable.serviceParameters(block)) { parameter in
                    let value = store.serviceSettings[parameter.id]
                    Button {
                        openEditor(.parameter(parameter), level: parameter.level)
                    } label: {
                        LabeledContent {
                            HStack {
                                Text(displayValue(value, for: parameter))
                                if store.currentAuth < parameter.level {
                                    Image(systemName: "lock")
                                        .accessibilityLabel("需 \(parameter.level) 级权限")
                                }
                            }
                            .foregroundStyle(.secondary)
                        } label: {
                            Text(parameter.def.name)
                        }
                    }
                    .disabled(!ready || value == nil || parameter.id == "antCommunicationAddress")
                }
            }
            Section {
                Button("保存应用参数") { startControl(.saveApplication) }.disabled(!ready)
            }
        }
        .navigationTitle(block.title)
    }

    private var calibrationCommands: some View {
        List {
            Section("测量通道") {
                ForEach(Self.measurementActions) { action in
                    Button(action.title) { openEditor(.measurement(action), level: action.requiredLevel) }
                        .disabled(!ready)
                }
            }
            Section {
                Button("保存应用参数") { startControl(.saveApplication) }.disabled(!ready)
            }
        }
        .navigationTitle("按仪表读数校准")
    }

    private var bluetoothPage: some View {
        List {
            Section("模块参数") {
                Button("读取蓝牙参数") { readBluetooth() }.disabled(!ready)
                if let values = store.bluetoothSettings {
                    LabeledContent("硬件版本", value: values.hardware ?? "—")
                    LabeledContent("软件版本", value: values.firmware ?? "—")
                    LabeledContent("蓝牙地址", value: values.mac ?? "—")
                    Button {
                        openEditor(.bluetoothPeer, level: 5)
                    } label: {
                        LabeledContent("已绑定保护板", value: values.pairedBMS ?? "未绑定")
                    }
                    .disabled(!ready)
                    Button {
                        openEditor(.bluetoothName, level: 5)
                    } label: {
                        LabeledContent("蓝牙名称", value: values.name ?? "—")
                    }
                    .disabled(!ready)
                    Button {
                        openEditor(.pairingCode, level: 1)
                    } label: {
                        LabeledContent("充电器配对码", value: String(values.pairingCode))
                    }
                    .disabled(!ready)
                }
            }
            Section("模块维护") {
                Button("重置蓝牙连接") { confirmation = .resetLink }.disabled(!ready)
                Button("重启蓝牙模块") { confirmation = .restartBluetooth }.disabled(!ready)
            }
        }
        .navigationTitle("蓝牙参数")
    }

    private var passwordPage: some View {
        List {
            Section {
                ForEach(1...5, id: \.self) { level in
                    Button("修改 \(level) 级密码") { openEditor(.password(level), level: 5) }
                        .disabled(!ready || !store.isDirectBluetooth)
                }
            } footer: {
                Text("使用蓝牙直连。1～4 级密码为 8 字节，5 级密码为 12 字节。")
            }
        }
        .navigationTitle("设备密码")
    }

    private var backupPage: some View {
        List {
            Section("用户参数") {
                ForEach(Self.presetActions) { action in controlRow(action) }
            }
            Section("厂家参数") {
                controlRow(.backupManufacturerParameters)
                controlRow(.restoreManufacturerParameters)
                controlRow(.restoreFactorySettings)
            }
            Section("设备记录") {
                controlRow(.saveData)
                controlRow(.clearSystemLog)
            }
        }
        .navigationTitle("备份与恢复")
    }

    private func controlRow(_ action: ChargerControlAction) -> some View {
        Button { startControl(action) } label: {
            HStack {
                Text(action.title)
                if store.currentAuth < action.requiredLevel {
                    Spacer()
                    Label("\(action.requiredLevel) 级", systemImage: "lock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(!ready)
    }

    private func read(_ block: ChargerSettingsBlock) {
        run("读取\(block.title)") { await store.readServiceBlock(block) }
    }

    private func readBluetooth() {
        run("读取蓝牙参数") { await store.refreshBluetoothSettings() }
    }

    private func readProtectionCounts() {
        run("读取保护次数") { await store.refreshProtectionCounts() }
    }

    private func startControl(_ action: ChargerControlAction) {
        guard ready else { return }
        guard store.currentAuth >= action.requiredLevel else {
            onUnlock(action.requiredLevel)
            return
        }
        if action.destructive {
            confirmation = .control(action)
        } else {
            perform(.control(action))
        }
    }

    private func perform(_ action: MaintenanceAction) {
        run(action.title) {
            switch action {
            case .control(let control):
                guard await store.performControl(control) else { return false }
                switch control {
                case .clearProtectionTimes:
                    return await store.refreshProtectionCounts()
                case .restoreUserParameters1, .restoreUserParameters2, .restoreManufacturerParameters, .restoreFactorySettings:
                    await store.readSettings()
                default:
                    break
                }
                return true
            case .resetLink:
                return await store.resetBluetoothLink()
            case .restartBluetooth:
                return await store.restartBluetooth()
            }
        }
    }

    private func openEditor(_ item: Edit, level: Int) {
        guard ready else { return }
        guard store.currentAuth >= level else {
            onUnlock(level)
            return
        }
        result = nil
        switch item {
        case .parameter(let parameter):
            if let value = store.serviceSettings[parameter.id] {
                if parameter.options.isEmpty {
                    input = String(value)
                } else {
                    let selected = parameter.options.indices.contains(Int(value)) ? Int(value) : 0
                    input = String(selected)
                }
            } else {
                input = ""
            }
        case .bluetoothName:
            input = store.bluetoothSettings?.name ?? ""
        case .pairingCode:
            input = store.bluetoothSettings.map { String($0.pairingCode) } ?? ""
        case .bluetoothPeer:
            input = store.bluetoothSettings?.pairedBMS ?? ""
        case .measurement:
            input = ""
        case .password:
            input = ""
            repeatedPassword = ""
        }
        edit = item
    }

    private func submit(_ item: Edit) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        switch item {
        case .parameter(let parameter):
            guard let number = parseNumber(value) else { showInvalidValue(); return }
            run(item.title, dismissEditor: true) {
                await store.writeParameter(parameter.def, value: number, name: parameter.def.name)
            }
        case .measurement(let action):
            guard let scale = action.valueScale, let number = parseNumber(value),
                  let raw = UInt16(exactly: (number * scale).rounded()), raw > 0 else {
                showInvalidValue()
                return
            }
            run(action.title, dismissEditor: true) { await store.performControl(action, rawValue: UInt64(raw)) }
        case .bluetoothName:
            run(item.title, dismissEditor: true) { await store.setBluetoothName(value) }
        case .bluetoothPeer:
            run(item.title, dismissEditor: true) { await store.setBluetoothPeer(value) }
        case .pairingCode:
            guard let code = UInt16(value) else { showInvalidValue(); return }
            run(item.title, dismissEditor: true) { await store.setBluetoothPairingCode(code) }
        case .password(let level):
            guard input == repeatedPassword else {
                failed = true
                result = "两次输入的密码不一致"
                return
            }
            let password = input
            run(item.title, dismissEditor: true) { await store.changePassword(level: level, newPassword: password) }
        }
    }

    private func run(_ name: String, dismissEditor: Bool = false, work: @escaping () async -> Bool) {
        guard ready else { return }
        operation = name
        result = nil
        Task { @MainActor in
            let success = await work()
            operation = nil
            failed = !success
            result = store.controlToast ?? (success ? "\(name)已完成" : "\(name)未获设备确认")
            if success, dismissEditor { edit = nil }
        }
    }

    private func showInvalidValue() {
        failed = true
        result = "数值格式或范围有误"
    }

    private func parseNumber(_ value: String) -> Double? {
        guard let number = Double(value.replacingOccurrences(of: ",", with: ".")), number.isFinite else { return nil }
        return number
    }

    private func formatted(_ value: Double?, unit: String) -> String {
        guard let value else { return "—" }
        let number = value.formatted(.number.precision(.fractionLength(0...4)))
        return unit.isEmpty ? number : "\(number) \(unit)"
    }

    private func displayValue(_ value: Double?, for parameter: ChargerServiceParameter) -> String {
        if let value, !parameter.options.isEmpty {
            let index = Int(value)
            if parameter.options.indices.contains(index) { return parameter.options[index] }
            if parameter.id == "reserved31", index == 65535 { return "关闭" }
        }
        return formatted(value, unit: parameter.def.unit)
    }

    private enum Edit: Identifiable {
        case parameter(ChargerServiceParameter)
        case measurement(ChargerControlAction)
        case bluetoothName
        case pairingCode
        case bluetoothPeer
        case password(Int)

        var id: String {
            switch self {
            case .parameter(let parameter): return parameter.id
            case .measurement(let action): return action.id
            case .bluetoothName: return "bleName"
            case .pairingCode: return "blePairingCode"
            case .bluetoothPeer: return "blePeer"
            case .password(let level): return "password-\(level)"
            }
        }

        var title: String {
            switch self {
            case .parameter(let parameter): return parameter.def.name
            case .measurement(let action): return action.title
            case .bluetoothName: return "蓝牙名称"
            case .pairingCode: return "充电器配对码"
            case .bluetoothPeer: return "保护板蓝牙地址"
            case .password(let level): return "修改 \(level) 级密码"
            }
        }

        var placeholder: String {
            switch self {
            case .parameter(let parameter):
                return parameter.def.unit.isEmpty ? "输入数值" : "输入数值（\(parameter.def.unit)）"
            case .measurement(let action): return action.valueScale == 100 ? "仪表读数（A）" : "仪表读数（V）"
            case .bluetoothName: return "输入蓝牙名称"
            case .pairingCode: return "输入配对码"
            case .bluetoothPeer: return "如 AA:BB:CC:DD:EE:FF"
            case .password: return "新密码"
            }
        }

        var keyboard: UIKeyboardType {
            switch self {
            case .parameter(let parameter): return parameter.def.signed ? .numbersAndPunctuation : .decimalPad
            case .measurement: return .decimalPad
            case .bluetoothName: return .default
            case .bluetoothPeer, .password: return .asciiCapable
            case .pairingCode: return .numberPad
            }
        }
    }

    private enum MaintenanceAction {
        case control(ChargerControlAction)
        case restartBluetooth
        case resetLink

        var title: String {
            switch self {
            case .control(let action): return action.title
            case .restartBluetooth: return "重启蓝牙模块"
            case .resetLink: return "重置蓝牙连接"
            }
        }

        var effect: String {
            switch self {
            case .restartBluetooth, .resetLink: return "当前蓝牙连接可能中断。完成后可从设备页重新连接。"
            case .control(.saveUserParameters1), .control(.saveUserParameters2), .control(.backupManufacturerParameters):
                return "当前参数将覆盖所选备份。"
            case .control(.restoreUserParameters1), .control(.restoreUserParameters2),
                 .control(.restoreManufacturerParameters), .control(.restoreFactorySettings):
                return "充电机当前的工作参数将被替换。"
            default: return "设备内对应的累计记录将被清除。"
            }
        }
    }

    private static let presetActions: [ChargerControlAction] = [.saveUserParameters1, .restoreUserParameters1, .saveUserParameters2, .restoreUserParameters2]
    private static let counterActions: [ChargerControlAction] = [
        .clearAccumulatedRunningTime, .clearAccumulatedChargingTime, .clearAccumulatedChargingCapacity, .clearProtectionTimes,
    ]
    private static let measurementActions: [ChargerControlAction] = [
        .inputVoltageCalibration, .inputCurrentCalibration, .pfcVoltageCalibration, .pfcCurrentCalibration,
        .outputVoltageCalibration, .outputCurrentCalibration, .portVoltageCalibration,
    ]
    private static let protectionLabels: [(key: String, title: String)] = [
        ("powerOnTimes", "上电次数"), ("loadMutationTimes", "负载突变"), ("chargingTimes", "充电次数"),
        ("overTemperatureProtectionTimes", "过温保护"), ("resonantChamberOvercurrentTimes", "谐振腔过流"),
        ("internalCommunicationErrorTimes", "内部通信错误"), ("shortCircuitProtectionTimes", "短路保护"),
        ("manualRestartTimes", "手动重启"), ("watchdogResetTimes", "看门狗复位"), ("abnormalRestartTimes", "异常重启"),
    ]
}
