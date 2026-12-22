import SwiftUI

/// 记录仪设置页（参考官方布局）。
/// Qz：setting=enter → getparamitems（选项）+ getparamvalue（当前下标，info 是数组）
/// → setparamvalue?param=&value=下标，离开时 setting=exit 并恢复直播。
/// Ly：CGI 写入（2008 水印/2003 循环时长/2002 分辨率/2011 碰撞感应），无统一回读，本地记忆展示。
/// 格式化/恢复出厂带二次确认。
@MainActor
final class DashcamSettingsStore: ObservableObject {
    struct ParamRow: Identifiable {
        let key: String
        let label: String
        var value: String
        /// 与下标对齐的可选项；空表示自由文本
        var options: [String] = []
        var id: String { key }
        /// 只有已知布尔键才渲染成开关，避免 rec_resolution 这类 0/1 数值误判
        var isBool: Bool { Self.boolKeys.contains(key) && (value == "0" || value == "1") }
        static let boolKeys: Set<String> = [
            "watermark", "audio", "mic", "wdr", "logo",
            "osd", "video_mirror", "rotate", "back_mirror"
        ]
        /// 右侧展示：选项下标翻成文案，开关不走这里
        var shown: String {
            if let index = Int(value), options.indices.contains(index) { return options[index] }
            return value
        }
    }

    @Published private(set) var rows: [ParamRow] = []
    @Published private(set) var loading = false
    @Published private(set) var message = ""

    /// 外部视图设置成功后的提示（message 对外只读，统一走这里）
    func setMessage(_ text: String) { message = text }

    /// Ly 方案本地记忆的设置值（key → 显示值）
    @Published private(set) var lyValues: [String: String] = [:]

    private let store = DashcamStore.shared
    private static let lyDefaultsKey = "dashcam.ly.settings"

    /// 已知参数的中文显示名（其余键原样显示）
    static let knownLabels: [(key: String, label: String)] = [
        ("watermark", "视频水印"),
        ("osd", "视频水印"),
        ("record_time", "循环录像时间"),
        ("cycletime", "循环录像时间"),
        ("loop_time", "循环录像时间"),
        ("rec_time", "循环录像时间"),
        ("rec_duration", "循环录像时间"),
        ("rec_split_duration", "循环录像时间"),
        ("quality", "录像质量"),
        ("resolution", "录像质量"),
        ("video_resolution", "录像质量"),
        ("rec_resolution", "录像质量"),
        ("gsensor", "碰撞感应"),
        ("g_sensor", "碰撞感应"),
        ("gsensor_level", "碰撞感应"),
        ("gsr_sensitivity", "碰撞感应"),
        ("audio", "录音"),
        ("mic", "录音"),
        ("wdr", "宽动态 WDR"),
        ("video_mirror", "镜头旋转"),
        ("rotate", "前镜头旋转"),
        ("back_mirror", "后镜头镜像"),
        ("switchcam", "前后摄像头"),
        ("language", "语言"),
        ("time_zone", "时区"),
        ("wifi_passwd", "WiFi 密码"),
        ("ssid", "设备名称"),
    ]

    /// 官方菜单顺序：镜头开关在前，录像时长 / 画质 / 碰撞感应在后
    private static let qzOrder = [
        "video_mirror", "rotate", "back_mirror", "osd", "mic",
        "rec_split_duration", "rec_resolution", "gsr_sensitivity"
    ]

    init() {
        lyValues = UserDefaults.standard.dictionary(forKey: Self.lyDefaultsKey) as? [String: String] ?? [:]
    }

    var isQz: Bool { store.scheme == "Qz" }

    func load() async {
        loading = true
        message = ""
        defer { loading = false }
        if isQz {
            await loadQz()
        } else {
            // Ly：无回读，展示本地记忆 + 常用预设
            var result: [ParamRow] = []
            for preset in Self.lyPresets {
                let value = lyValues[preset.key] ?? preset.defaultValue
                result.append(ParamRow(key: preset.key, label: preset.label, value: value, options: preset.options))
            }
            rows = result
        }
    }

    /// Qz 的 info 是数组 [{name, value}]，选项在 getparamitems 的 items 里，value 是下标
    private func loadQz() async {
        var (itemsOK, itemsText) = await store.rawPost("/app/getparamitems?param=all", timeout: 20)
        if !itemsOK {
            (itemsOK, itemsText) = await store.rawGet("/app/getparamitems?param=all", timeout: 20)
        }
        let optionMap = Self.optionMap(from: itemsOK ? itemsText : "")
        let (ok, text) = await store.rawGet("/app/getparamvalue?param=all", timeout: 20)
        guard ok, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            message = ok ? "参数接口返回格式异常" : "参数读取失败：\(text)"
            return
        }
        if let list = Self.dictionaries(in: object["info"]) {
            rows = Self.rows(from: list, options: optionMap)
            if rows.isEmpty { message = "设备没有返回可设置项" }
            return
        }
        // 旧固件偶发把 info 做成字典，保留这条兜底
        if let info = object["info"] as? [String: Any] {
            rows = Self.rows(from: info)
            return
        }
        message = "参数接口返回格式异常"
    }

    func set(key: String, value: String) async -> Bool {
        if isQz {
            let encoded = Self.queryEncode(value)
            let (ok, text) = await store.rawPost("/app/setparamvalue?param=\(key)&value=\(encoded)", timeout: 20)
            guard DashcamStore.jsonAccepted(httpOK: ok, text: text) else {
                message = "设置失败：\(text.isEmpty ? "无响应" : text)"
                return false
            }
            if let index = rows.firstIndex(where: { $0.key == key }) {
                rows[index].value = value
            }
            return true
        }
        // Ly：按 key 映射 CGI 命令
        guard let preset = Self.lyPresets.first(where: { $0.key == key }) else { return false }
        guard let par = UInt8(value.trimmingCharacters(in: .whitespaces)) else {
            message = "参数需为数字（\(preset.hint)）"
            return false
        }
        let (res, _) = await store.send(preset.cmd, par: Int(par))
        guard res.ok else {
            message = "设置失败（\(res.status)）"
            return false
        }
        lyValues[key] = value
        UserDefaults.standard.set(lyValues, forKey: Self.lyDefaultsKey)
        if let index = rows.firstIndex(where: { $0.key == key }) {
            rows[index].value = value
        }
        return true
    }

    func setWiFiPassword(_ password: String) async -> Bool {
        if isQz {
            guard password.count >= 8 else {
                message = "WiFi 密码至少 8 位"
                return false
            }
            let encoded = Self.queryEncode(password)
            let (ok, text) = await store.rawPost("/app/setwifi?wifipwd=\(encoded)", timeout: 20)
            let accepted = DashcamStore.jsonAccepted(httpOK: ok, text: text)
            if !accepted { message = "WiFi 密码修改失败：\(text.isEmpty ? "无响应" : text)" }
            return accepted
        }
        let (res, _) = await store.send(3004, str: password)
        if !res.ok { message = "WiFi 密码修改失败（\(res.status)）" }
        return res.ok
    }

    // MARK: Ly 预设（par 值按 Novatek 通用惯例，个别固件档位可能不同）

    struct LyPreset {
        let key: String, label: String, cmd: Int, defaultValue: String, hint: String
        /// 与 par 下标对齐；空则仍用手输数字
        var options: [String] = []
    }

    static let lyPresets: [LyPreset] = [
        LyPreset(key: "watermark", label: "视频水印", cmd: 2008, defaultValue: "1", hint: "0=关 1=开"),
        LyPreset(key: "record_time", label: "循环录像时间", cmd: 2003, defaultValue: "0", hint: "0=1分钟 1=2分钟 2=3分钟 3=5分钟", options: ["1分钟", "2分钟", "3分钟", "5分钟"]),
        LyPreset(key: "quality", label: "录像质量", cmd: 2002, defaultValue: "0", hint: "数值见固件档位，一般 0 为最高"),
        LyPreset(key: "gsensor", label: "碰撞感应", cmd: 2011, defaultValue: "2", hint: "0=关 1=低 2=中 3=高", options: ["关", "低", "中", "高"]),
    ]

    // MARK: Qz JSON

    private static func rows(from list: [[String: Any]], options: [String: [String]]) -> [ParamRow] {
        var indexed: [(Int, ParamRow)] = []
        for (index, item) in list.enumerated() {
            // 官方设置页只展示这几项；其余是内部参数（rec、encodec 等），不往列表里堆
            guard let name = string(item["name"]), qzOrder.contains(name) else { continue }
            let value = intString(item["value"]) ?? string(item["value"]) ?? ""
            indexed.append((index, ParamRow(
                key: name,
                label: label(for: name),
                value: value,
                options: options[name] ?? []
            )))
        }
        indexed.sort { lhs, rhs in
            let left = qzOrder.firstIndex(of: lhs.1.key) ?? (100 + lhs.0)
            let right = qzOrder.firstIndex(of: rhs.1.key) ?? (100 + rhs.0)
            return left < right
        }
        return indexed.map(\.1)
    }

    /// 字典形态的旧响应（键值平铺）
    private static func rows(from object: [String: Any]) -> [ParamRow] {
        var source = object
        source.removeValue(forKey: "result")
        var result: [ParamRow] = []
        for (key, label) in knownLabels {
            if let value = source[key] {
                result.append(ParamRow(key: key, label: label, value: intString(value) ?? "\(value)"))
            }
        }
        for key in source.keys.sorted() where !knownLabels.contains(where: { $0.key == key }) {
            let value = source[key]
            result.append(ParamRow(key: key, label: key, value: intString(value) ?? "\(value ?? "")"))
        }
        return result
    }

    private static func optionMap(from text: String) -> [String: [String]] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = dictionaries(in: object["info"]) else { return [:] }
        var map: [String: [String]] = [:]
        for item in list {
            guard let name = string(item["name"]) else { continue }
            map[name] = stringList(item["items"]).map { optionTitle($0, key: name) }
        }
        return map
    }

    private static func label(for key: String) -> String {
        knownLabels.first(where: { $0.key == key })?.label ?? key
    }

    /// 碰撞感应档位固件给英文，其余选项原样显示（时长、分辨率已是 "1 MIN" / "1080P"）
    private static func optionTitle(_ raw: String, key: String) -> String {
        guard key == "gsr_sensitivity" || key == "gsensor" else { return raw }
        switch raw.lowercased() {
        case "off": return "关"
        case "low": return "低"
        case "middle", "mid", "med": return "中"
        case "high": return "高"
        default: return raw
        }
    }

    private static func dictionaries(in value: Any?) -> [[String: Any]]? {
        guard let list = value as? [Any] else { return nil }
        let dicts: [[String: Any]] = list.compactMap { item in
            if let dict = item as? [String: Any] { return dict }
            guard let dict = item as? NSDictionary else { return nil }
            var mapped: [String: Any] = [:]
            for (key, val) in dict {
                if let key = key as? String { mapped[key] = val }
            }
            return mapped.isEmpty ? nil : mapped
        }
        return dicts.isEmpty ? nil : dicts
    }

    private static func stringList(_ value: Any?) -> [String] {
        guard let list = value as? [Any] else { return [] }
        return list.compactMap { item in
            if let text = item as? String { return text }
            if let number = item as? NSNumber { return number.stringValue }
            return nil
        }
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func intString(_ value: Any?) -> String? {
        if let number = value as? Int { return "\(number)" }
        if let number = value as? NSNumber { return "\(number.intValue)" }
        if let text = value as? String, Int(text) != nil { return text }
        return nil
    }

    private static func queryEncode(_ raw: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }
}

/// 设置页（布局参考官方：名称/密码卡、参数卡、存储与版本卡、格式化/恢复出厂）
struct DashcamSettingsView: View {
    @StateObject private var settings = DashcamSettingsStore()
    @State private var editingRow: DashcamSettingsStore.ParamRow?
    @State private var editorText = ""
    @State private var showFormatConfirm = false
    @State private var showResetConfirm = false
    @State private var showPasswordEditor = false
    @State private var passwordText = ""
    @State private var busy = false

    private let accent = Color(hex: 0x8B5CF6)
    private var store: DashcamStore { DashcamStore.shared }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                nameCard
                if settings.loading && settings.rows.isEmpty {
                    ProgressView("正在读取设置…")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                } else if !settings.rows.isEmpty {
                    paramCard
                }
                infoCard
                if !settings.message.isEmpty {
                    Text(settings.message)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                formatButton
                resetButton
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .background(Theme.groupedBackground)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if store.scheme == "Qz" { await store.beginQzSettings() }
            await settings.load()
        }
        .onDisappear {
            // 原来挂在详情页 sheet 的 onDismiss 上；改成推送页面后由本页自己收尾：
            // setting=exit 并恢复直播（endQzSettings 内部会 startLive）
            guard store.scheme == "Qz" else { return }
            Task { await store.endQzSettings() }
        }
        .sheet(item: $editingRow) { row in
            if row.options.isEmpty {
                paramEditor(row: row)
            } else {
                optionPicker(row: row)
            }
        }
        .confirmationDialog("格式化 SD 卡？", isPresented: $showFormatConfirm, titleVisibility: .visible) {
            Button("格式化", role: .destructive) {
                Task {
                    busy = true
                    _ = await store.formatSDCard()
                    busy = false
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("卡上所有录像和照片将被清除，操作不可恢复")
        }
        .confirmationDialog("恢复出厂设置？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复出厂", role: .destructive) {
                Task {
                    busy = true
                    _ = await store.factoryReset()
                    busy = false
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有设置将重置，设备会重启，WiFi 配置可能改变导致断连")
        }
        .alert("修改 WiFi 密码", isPresented: $showPasswordEditor) {
            TextField("新密码", text: $passwordText)
            Button("保存") {
                let value = passwordText.trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty else { return }
                Task {
                    busy = true
                    let ok = await settings.setWiFiPassword(value)
                    busy = false
                    if ok { settings.setMessage("WiFi 密码已修改，之后重连热点用新密码") }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(settings.isQz ? "至少 8 位。改完后重连热点要用新密码" : "改完后重连热点要用新密码")
        }
    }

    // MARK: - 卡片

    private var nameCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("设备名称 / 密码")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.label)
                HStack {
                    Text(store.ssid ?? store.host)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Spacer()
                }
                Divider()
                Button {
                    passwordText = ""
                    showPasswordEditor = true
                } label: {
                    HStack {
                        Text("WiFi 密码")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.label)
                        Spacer()
                        Text("修改")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                .disabled(busy || !store.isConnected)
            }
        }
    }

    private var paramCard: some View {
        AppleCard(padding: 6) {
            VStack(spacing: 0) {
                ForEach(settings.rows) { row in
                    rowView(row: row)
                    if row.key != settings.rows.last?.key {
                        Divider().padding(.leading, 14)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(row: DashcamSettingsStore.ParamRow) -> some View {
        if row.isBool {
            HStack {
                Text(row.label)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.label)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { row.value == "1" },
                    set: { newValue in
                        Task {
                            busy = true
                            let ok = await settings.set(key: row.key, value: newValue ? "1" : "0")
                            busy = false
                            if ok { settings.setMessage("\(row.label) 已设置") }
                        }
                    }))
                    .labelsHidden()
                    .tint(accent)
                    .disabled(busy)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        } else {
            Button {
                editorText = row.value
                editingRow = row
            } label: {
                HStack {
                    Text(row.label)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.label)
                    Spacer()
                    Text(row.shown)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
        }
    }

    private var infoCard: some View {
        AppleCard(padding: 6) {
            VStack(spacing: 0) {
                infoRow(label: "存储空间", value: store.sdFreeText ?? "--")
                Divider().padding(.leading, 14)
                infoRow(label: "设备版本信息", value: store.firmware ?? "--")
                Divider().padding(.leading, 14)
                infoRow(label: "电量", value: store.battery.map { "\($0)%" } ?? "--")
            }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 14))
                .foregroundStyle(Theme.label)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var formatButton: some View {
        Button {
            showFormatConfirm = true
        } label: {
            Text("SD 卡格式化")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Theme.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(busy || !store.isConnected)
    }

    private var resetButton: some View {
        Button {
            showResetConfirm = true
        } label: {
            Text("恢复出厂设置")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.label)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(busy || !store.isConnected)
    }

    // MARK: - 参数编辑

    private func optionPicker(row: DashcamSettingsStore.ParamRow) -> some View {
        NavigationStack {
            List {
                ForEach(Array(row.options.enumerated()), id: \.offset) { index, title in
                    Button {
                        Task {
                            busy = true
                            let ok = await settings.set(key: row.key, value: "\(index)")
                            busy = false
                            if ok {
                                settings.setMessage("\(row.label) 已设置为 \(title)")
                                editingRow = nil
                            }
                        }
                    } label: {
                        HStack {
                            Text(title)
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.label)
                            Spacer()
                            if row.value == "\(index)" {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(accent)
                            }
                        }
                    }
                    .disabled(busy)
                }
            }
            .navigationTitle(row.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { editingRow = nil }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func paramEditor(row: DashcamSettingsStore.ParamRow) -> some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(row.label)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.label)
                TextField("参数值", text: $editorText)
                    .font(.system(size: 15, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !settings.isQz {
                    let preset = DashcamSettingsStore.lyPresets.first(where: { $0.key == row.key })
                    if let hint = preset?.hint {
                        Text("取值参考：\(hint)")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                Text("键名：\(row.key)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.tertiary)
                Button {
                    let value = editorText.trimmingCharacters(in: .whitespaces)
                    guard !value.isEmpty else { return }
                    Task {
                        busy = true
                        let ok = await settings.set(key: row.key, value: value)
                        busy = false
                        if ok {
                            settings.setMessage("\(row.label) 已设置为 \(value)")
                            editingRow = nil
                        }
                    }
                } label: {
                    Text(busy ? "保存中…" : "保存")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .disabled(busy)
                Spacer()
            }
            .padding(16)
            .background(Theme.groupedBackground)
            .navigationTitle("编辑参数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { editingRow = nil }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
