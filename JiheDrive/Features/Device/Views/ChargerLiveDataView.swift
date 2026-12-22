import SwiftUI

struct ChargerLiveDataView: View {
    @ObservedObject var store: ChargerStore

    private var snapshot: ChargerRealtime? { store.connected && store.lastRealtimeAt != nil ? store.realtime : nil }

    var body: some View {
        List {
            Section {
                Button {
                    Task { await store.refreshRealtime() }
                } label: {
                    Label("读取实时数据", systemImage: "arrow.clockwise")
                }
                .disabled(!store.connected || store.pendingCommandName != nil)

                if !store.connected {
                    Text("连接充电机后可读取数据。").foregroundStyle(.secondary)
                } else if store.realtimeStale {
                    Label("实时数据未更新，当前显示上次读数", systemImage: "clock")
                        .foregroundStyle(.orange)
                } else if let last = store.lastRealtimeAt {
                    LabeledContent("最近回包", value: last.formatted(date: .omitted, time: .standard))
                }
                if store.connected, let name = store.pendingCommandName {
                    ProgressView(name)
                } else if let message = store.controlToast, message.contains("读取实时数据") {
                    Text(message).foregroundStyle(.secondary)
                }
                if snapshot != nil {
                    ShareLink(item: snapshotExport, subject: Text("蚂蚁充电机实时数据")) {
                        Label("导出当前读数", systemImage: "square.and.arrow.up")
                    }
                }
            }

            if let snapshot {
                Section("运行状态") {
                    LabeledContent("工作状态", value: snapshot.workingStatusText)
                    LabeledContent("工作模式", value: modeText(snapshot.chargingMode))
                    if snapshot.chargingMode != 1 {
                        LabeledContent("充电阶段", value: snapshot.stageText)
                    }
                    LabeledContent("电源开关", value: snapshot.powerOutputEnabled ? "开启" : "关闭")
                    LabeledContent("充电开关", value: snapshot.chargingEnabled ? "开启" : "关闭")
                    LabeledContent("保护板通讯", value: snapshot.hasBMSData ? "已连接" : "—")
                    LabeledContent("当前权限", value: "\(snapshot.currentAuth) 级")
                }
                ForEach(groups(snapshot)) { group in
                    Section(group.name) {
                        ForEach(definitions(group)) { row in
                            LabeledContent(row.def.name, value: valueText(row.def, snapshot))
                        }
                    }
                }
                Section("保护与设备提示") {
                    if snapshot.protectionNames.isEmpty && snapshot.promptNames.isEmpty {
                        Text("暂无保护或提示").foregroundStyle(.secondary)
                    }
                    ForEach(Array(snapshot.protectionNames.enumerated()), id: \.offset) { _, name in
                        Label(name, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    ForEach(Array(snapshot.promptNames.enumerated()), id: \.offset) { _, name in
                        Label(name, systemImage: "info.circle")
                    }
                }
                Section("设备运行标志") {
                    ForEach(Array(snapshot.liveStateNames.enumerated()), id: \.offset) { _, name in
                        Text(name)
                    }
                    LabeledContent("保护标志原值", value: hexMask(snapshot.protectFlags))
                    LabeledContent("提示标志原值", value: hexMask(snapshot.promptFlags))
                    LabeledContent("推送标志原值", value: hexMask(snapshot.pushFlags))
                }
            } else if store.connected {
                Text("等待充电机回包").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("实时数据")
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct Group: Identifiable {
        let name: String
        let offsets: [Int]
        var id: String { name }
    }

    private struct Reading: Identifiable {
        let def: ChargerRegDef
        var id: String { def.key }
    }

    private func groups(_ snapshot: ChargerRealtime) -> [Group] {
        var sections: [Group] = [
            Group(name: "交流输入与母线", offsets: [0x1C, 0x1E, 0x20, 0x22, 0x24, 0x26, 0x2E, 0x6C]),
            Group(name: "输出与控制", offsets: [0x28, 0x30, 0x32, 0x34, 0x36, 0x38, 0x82, 0x8C, 0x8E, 0x90, 0x92, 0x93]),
            Group(name: "温度与散热", offsets: [0x40, 0x42, 0x44, 0x46, 0x48, 0x4A, 0x68, 0x6A]),
            Group(name: "工作与充电统计", offsets: [0x50, 0x54, 0x58, 0x5C, 0x60, 0x64]),
        ]
        if snapshot.hasBMSData {
            sections.insert(Group(name: "电池与 BMS 请求", offsets: [
                0x6E, 0x70, 0x72, 0x74, 0x76, 0x78, 0x7A, 0x7C, 0x7E, 0x80, 0x84, 0x86, 0x88, 0x8A,
            ]), at: 2)
        }
        return sections
    }

    private func definitions(_ group: Group) -> [Reading] {
        group.offsets.compactMap { offset in
            ChargerRealtimeTable.realtime.first { $0.offset == offset }.map { Reading(def: $0) }
        }
    }

    private func valueText(_ def: ChargerRegDef, _ snapshot: ChargerRealtime) -> String {
        guard let value = snapshot.value(def.key) else { return "—" }
        if def.unit == "℃", value <= -40 { return "—" }
        if def.unit == "S" {
            let total = Int(value)
            return "\(total / 3600) 小时 \((total / 60) % 60) 分 \(total % 60) 秒"
        }
        let digits = def.range >= 1000 ? 3 : (def.range >= 100 ? 2 : (def.range >= 10 ? 1 : 0))
        let number = value.formatted(.number.precision(.fractionLength(0...digits)))
        return def.unit.isEmpty ? number : "\(number) \(def.unit)"
    }

    private func modeText(_ mode: Int) -> String {
        switch mode {
        case 1: return "电源模式"
        case 2...4: return store.aliasNames[mode - 1] ?? "盲充组 \(mode - 1)"
        case 5: return "蓝牙单体"
        case 6: return "CAN 通讯"
        case 7: return "蓝牙通讯"
        case 8: return "485 通讯"
        default: return "模式 \(mode)"
        }
    }

    private func hexMask(_ mask: UInt64) -> String {
        String(format: "0x%016llX", mask)
    }

    private var snapshotExport: String {
        guard let snapshot else { return "" }
        let updated = store.lastRealtimeAt?.formatted(.iso8601) ?? "—"
        var lines = [
            "最近回包\t\(updated)",
            "工作状态\t\(snapshot.workingStatusText)",
            "工作模式\t\(modeText(snapshot.chargingMode))",
            "充电阶段\t\(snapshot.stageText)",
            "保护\t\(snapshot.protectionNames.joined(separator: "、"))",
            "设备提示\t\(snapshot.promptNames.joined(separator: "、"))",
            "运行标志\t\(snapshot.liveStateNames.joined(separator: "、"))",
        ]
        for group in groups(snapshot) {
            lines.append(contentsOf: definitions(group).map { "\($0.def.name)\t\(valueText($0.def, snapshot))" })
        }
        return lines.joined(separator: "\n")
    }
}
