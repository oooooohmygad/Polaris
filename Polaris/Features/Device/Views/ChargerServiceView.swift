import SwiftUI

/// 蚂蚁充电机工程维护与扩展能力页：
/// 1. 工程参数写入（ChargerServiceProtocol：激活 / 校准 / 自定义 / 厂家）
/// 2. 盲充组别名编码与写入（ChargerAliasCodec：16 字节 gbk-char，最多 8 字）
/// 3. 蚂蚁云端 9 级授权（AntChargerCloudAuth / AntBMSAccountStore）
struct ChargerServiceView: View {
    @ObservedObject var store: ChargerStore
    @ObservedObject private var antAccount = AntBMSAccountStore.shared
    @Environment(\.dismiss) private var dismiss

    private let blocks: [ChargerSettingsBlock] = [
        .activation,
        .calibration,
        .custom,
        .factory
    ]

    // 盲充组别名
    @State private var aliasGroupIndex = 0
    @State private var aliasText = ""
    @State private var aliasStatus = ""

    // 云端 9 级授权
    @State private var smsMobile = ""
    @State private var smsCode = ""
    @State private var manualToken = ""
    @State private var uniqueCode = ""
    @State private var randomCode = ""
    @State private var pwdType = ""
    @State private var cloudStatus = ""
    @State private var cloudBusy = false

    // 工程参数编辑
    @State private var editingParam: ChargerServiceParameter?
    @State private var paramInput = ""

    /// 盲充组别名寄存器起始地址（4 组 × 16 字节）
    private static let aliasBaseRegisters: [UInt16] = [0x011C, 0x012C, 0x013C, 0x014C]

    var body: some View {
        NavigationStack {
            List {
                aliasSection
                cloudAuthSection
                ForEach(blocks, id: \.key) { block in
                    Section(block.title) {
                        ForEach(ChargerRealtimeTable.serviceParameters(block)) { param in
                            Button {
                                editingParam = param
                                paramInput = ""
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(param.def.name)
                                            .scaledFont(14, weight: .medium)
                                            .foregroundStyle(Theme.label)
                                        Text("寄存器 0x\(String(format: "%04X", param.def.offset)) · 需 \(param.level) 级权限")
                                            .scaledFont(11, design: .monospaced)
                                            .foregroundStyle(Theme.tertiary)
                                    }
                                    Spacer()
                                    if !param.def.unit.isEmpty {
                                        Text(param.def.unit)
                                            .scaledFont(12)
                                            .foregroundStyle(Theme.secondary)
                                    }
                                    Image(systemName: "chevron.right")
                                        .scaledFont(11, weight: .semibold)
                                        .foregroundStyle(Theme.tertiary)
                                }
                                .frame(minHeight: 44)
                            }
                            .disabled(!store.isChargerConnected)
                        }
                    }
                }
            }
            .navigationTitle("工程维护与云授权")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $editingParam) { param in
                parameterEditor(param)
            }
        }
    }

    // MARK: - 盲充组别名（ChargerAliasCodec）

    private var aliasSection: some View {
        Section {
            Picker("盲充组", selection: $aliasGroupIndex) {
                Text("盲充 1").tag(0)
                Text("盲充 2").tag(1)
                Text("盲充 3").tag(2)
                Text("单体组").tag(3)
            }
            .pickerStyle(.segmented)

            TextField("输入最多 8 个中文或英文字符", text: $aliasText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            let canEncode = !aliasText.isEmpty && ChargerAliasCodec.canEncode(aliasText)
            if let encoded = ChargerAliasCodec.encode(aliasText), !aliasText.isEmpty {
                let preview = ChargerAliasCodec.decode(encoded) ?? aliasText
                Text("gbk-char 编码（\(encoded.count)B）：\(preview)")
                    .scaledFont(11, design: .monospaced)
                    .foregroundStyle(Theme.secondary)
            }

            Button {
                guard let raw = ChargerAliasCodec.encode(aliasText), !raw.isEmpty else {
                    aliasStatus = "包含不支持的字符或为空"
                    return
                }
                var padded = Array(raw.prefix(16))
                if padded.count < 16 {
                    padded.append(contentsOf: repeatElement(UInt8(0), count: 16 - padded.count))
                }
                let reg = Self.aliasBaseRegisters[aliasGroupIndex]
                Task {
                    await store.writeRawParameter(register: reg, bytes: padded, name: "盲充组别名")
                    aliasStatus = "已发送写入帧（0x\(String(format: "%04X", reg))）"
                }
            } label: {
                Label("写入分组别名", systemImage: "square.and.pencil")
                    .scaledFont(14, weight: .semibold)
            }
            .disabled(!canEncode || !store.isChargerConnected)

            if !aliasStatus.isEmpty {
                Text(aliasStatus)
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
            }
        } header: {
            Text("盲充组别名")
        } footer: {
            Text("使用蚂蚁官方 6498 字 gbk-char 码表编码，固定 16 字节写入。")
        }
    }

    // MARK: - 云端 9 级授权（AntChargerCloudAuth）

    private var cloudAuthSection: some View {
        Section {
            if let account = antAccount.account, antAccount.isLoggedIn {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已登录蚂蚁账号")
                            .scaledFont(14, weight: .semibold)
                            .foregroundStyle(Theme.label)
                        if !account.userId.isEmpty {
                            Text("UID：\(account.userId)")
                                .scaledFont(11, design: .monospaced)
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    Spacer()
                    Button("退出", role: .destructive) {
                        antAccount.logout()
                    }
                    .scaledFont(13, weight: .semibold)
                }

                TextField("设备唯一码（uniCode，16 位 ASCII）", text: $uniqueCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("随机码（randomCode，可选）", text: $randomCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("加密方式（pwdType，可选）", text: $pwdType)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()

                Button {
                    Task { await fetchAndApplyAuth9(account: account) }
                } label: {
                    if cloudBusy {
                        ProgressView()
                    } else {
                        Label("拉取并写入 9 级授权码", systemImage: "key.fill")
                            .scaledFont(14, weight: .semibold)
                    }
                }
                .disabled(cloudBusy || uniqueCode.trimmingCharacters(in: .whitespaces).isEmpty || !store.isChargerConnected)
            } else {
                TextField("手机号", text: $smsMobile)
                    .keyboardType(.phonePad)
                HStack {
                    TextField("短信验证码", text: $smsCode)
                        .keyboardType(.numberPad)
                    Button("发验证码") {
                        Task { await sendSms() }
                    }
                    .disabled(cloudBusy || smsMobile.count < 11)
                }
                Button("短信登录") {
                    Task { await loginSms() }
                }
                .disabled(cloudBusy || smsMobile.count < 11 || smsCode.isEmpty)

                SecureField("或直接粘贴 accessToken", text: $manualToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存 Token") {
                    antAccount.save(token: manualToken.trimmingCharacters(in: .whitespaces))
                    manualToken = ""
                    cloudStatus = "已保存 Token"
                }
                .disabled(manualToken.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if !cloudStatus.isEmpty {
                Text(cloudStatus)
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
            }
        } header: {
            Text("蚂蚁云端 9 级授权")
        } footer: {
            Text("请求 api.antbms.com 获取 12 字节授权码并写入当前充电机（func 0x23 / 0x0176）。发码若被滑块拦截可手动粘贴 Token。")
        }
    }

    // MARK: - 工程参数编辑器

    private func parameterEditor(_ param: ChargerServiceParameter) -> some View {
        NavigationStack {
            Form {
                Section {
                    if !param.options.isEmpty {
                        Picker("取值", selection: $paramInput) {
                            ForEach(Array(param.options.enumerated()), id: \.offset) { index, label in
                                Text(label).tag(String(index))
                            }
                        }
                    } else {
                        TextField("输入数值\(param.def.unit.isEmpty ? "" : "（\(param.def.unit)）")", text: $paramInput)
                            .keyboardType(.decimalPad)
                    }
                } header: {
                    Text(param.def.name)
                } footer: {
                    Text("当前权限 \(store.currentAuth) 级，此项建议 \(param.level) 级及以上权限。写入前请核对数值范围。")
                }
            }
            .navigationTitle("写入参数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingParam = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("写入") {
                        let value = Double(paramInput.trimmingCharacters(in: .whitespaces))
                        guard let value else { return }
                        editingParam = nil
                        Task { await store.writeParameter(param.def, value: value, name: param.def.name) }
                    }
                    .disabled(Double(paramInput.trimmingCharacters(in: .whitespaces)) == nil || !store.isChargerConnected)
                }
            }
            .onAppear {
                if !param.options.isEmpty, paramInput.isEmpty {
                    paramInput = "0"
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Actions

    private func sendSms() async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            try await AntChargerCloudAuth.sendSmsCode(mobile: smsMobile.trimmingCharacters(in: .whitespaces))
            cloudStatus = "验证码已发送"
        } catch {
            cloudStatus = error.localizedDescription
        }
    }

    private func loginSms() async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            let account = try await AntChargerCloudAuth.smsLogin(
                mobile: smsMobile.trimmingCharacters(in: .whitespaces),
                code: smsCode.trimmingCharacters(in: .whitespaces)
            )
            antAccount.save(userId: account.userId, token: account.accessToken)
            cloudStatus = "登录成功"
        } catch {
            cloudStatus = error.localizedDescription
        }
    }

    private func fetchAndApplyAuth9(account: AntBMSAccount) async {
        cloudBusy = true
        defer { cloudBusy = false }
        do {
            let bytes = try await AntChargerCloudAuth.fetchAuth9Code(
                uniqueCode: uniqueCode.trimmingCharacters(in: .whitespaces),
                randomCode: randomCode.trimmingCharacters(in: .whitespaces),
                pwdType: pwdType.trimmingCharacters(in: .whitespaces),
                account: account
            )
            await store.writeAuthCodeBytes(bytes, level: 9)
            cloudStatus = "已获取并下发 9 级授权码"
        } catch {
            cloudStatus = error.localizedDescription
        }
    }
}
