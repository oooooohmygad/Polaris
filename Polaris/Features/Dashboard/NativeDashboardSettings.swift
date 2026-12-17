#if canImport(NinebotDashCore)
import SwiftUI
import NinebotDashCore

/// Settings migration stage: original section names and conditional functions are retained.
/// Do not expose fake switches for controllers that have not been integrated.
@MainActor
struct NativeDashboardSettings: View {
    @ObservedObject var store: NativeThemeStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("polaris.preview.targetIP") private var savedIP = ""
    @AppStorage("polaris.preview.targetFps") private var savedFPS = 0
    @AppStorage("polaris.preview.powerSaving") private var powerSaving = true
    @AppStorage("polaris.preview.imuFusion") private var imuFusion = false
    @AppStorage("polaris.preview.speedResponse") private var speedResponse = 1.4
    @AppStorage("polaris.preview.nitroEnabled") private var nitroEnabled = false
    @AppStorage("polaris.preview.nitroColor") private var nitroColor = NitroColorPreset.purple.rawValue
    @AppStorage("polaris.preview.nitroMode") private var nitroMode = NitroTriggerMode.auto.rawValue
    @AppStorage("polaris.preview.nitroDelay") private var nitroDelay = 2.0
    @AppStorage("polaris.preview.nitroCooldown") private var nitroCooldown = true
    @AppStorage("polaris.preview.nitroSensitivity") private var nitroSensitivity = NitroSensitivity.standard.rawValue

    private var fps: Int {
        store.model.availableFpsOptions.contains(savedFPS) ? savedFPS :
            NativeProjectionConfiguration.defaultFPS(for: store.model)
    }
    private var projectionConfig: NativeProjectionConfiguration? {
        try? NativeProjectionConfiguration(model: store.model, address: savedIP, fps: fps)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: BentoTokens.spacing) {
                    group("功能") {
                        DashboardNavigationReferenceRow()
                        DashboardRowDivider()
                        DashboardBatteryReferenceRow()
                        DashboardRowDivider()
                        if store.model.brand != .zeeho {
                            pending("九号车辆蓝牙", "待接入车辆 BLE 配对及凭证", "antenna.radiowaves.left.and.right")
                            pending("连接车辆蓝牙时打开 App", "待接入快捷指令配置", "bolt.circle.fill")
                        }
                        DashboardSuniuReferenceRow()
                    }
                    group("仪表与投屏") {
                        DashboardReferenceRow(title: "仪表尺寸", subtitle: store.model.resolutionText + " · " + store.model.pickerSubtitle, symbol: "display", accent: .lavender) {
                        // 与 CarPlay「输出设置 → 车型」共用同一目录（含自动适配、
                        // 台铃与全部摩托车车机）：条目、分组、顺序完全一致。
                        Picker("仪表尺寸", selection: Binding(
                            get: { store.selectedDisplayID },
                            set: { store.selectDisplayID($0) }
                        )) {
                            ForEach(InstrumentDisplayCatalog.grouped, id: \.group) { group in
                                Section(group.group) {
                                    ForEach(group.entries) { entry in
                                        Text(entry.title).tag(entry.id)
                                    }
                                }
                            }
                        }
                        .pickerStyle(.menu).labelsHidden()
                        }
                        Divider()
                        HStack {
                            Text("仪表地址")
                            Spacer()
                            TextField(store.model.brand == .zeeho ? "自动查找" : store.model.defaultIP, text: $savedIP)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.decimalPad)
                                .font(.body.monospacedDigit())
                                .accessibilityLabel("仪表地址")
                        }
                        Text(projectionConfig.map { "当前配置：\($0.addressLabel) · 下次台架配置" } ?? "仪表地址无效，请输入有效 IPv4 地址")
                            .font(.caption).foregroundStyle(projectionConfig == nil ? AppleProColors.danger : BentoTokens.secondary)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("画面帧率")
                            Picker("画面帧率", selection: Binding(get: { fps }, set: { savedFPS = $0 })) {
                                ForEach(store.model.availableFpsOptions, id: \.self) { value in
                                    Text("\(value)").tag(value)
                                }
                            }.pickerStyle(.segmented)
                            Text("台架目标帧率；有效上限 \(min(fps, store.model.maxFps)) FPS，原生预览速率独立。")
                                .font(.caption).foregroundStyle(BentoTokens.secondary)
                        }
                        Divider()
                        unavailableSwitch("锁屏后台保活", "待接入后台投屏会话", "lock.iphone", .lavender)
                        #if POLARIS_NATIVE_TRANSPORT && DEBUG
                        if store.model == .fiveInch {
                            settingSwitch("省电模式", "5 寸 UDP 视频需求门控；下次台架投屏生效", "leaf.fill", .lime, $powerSaving)
                        } else {
                            unavailableSwitch("省电模式", "该型号完整省电策略待接入", "leaf.fill", .lime)
                        }
                        #else
                        unavailableSwitch("省电模式", "待接入心跳、编码及 BLE 降频", "leaf.fill", .lime)
                        #endif
                        if store.model.brand != .zeeho {
                            pending("连上仪表 Wi-Fi 自动投屏", "需有效车辆蓝牙凭证；待接入检测", "play.circle.fill")
                        }
                        Divider()
                        unavailableSwitch("防官方投屏抢屏", "待接入投屏保活策略", "shield.lefthalf.filled", .amber)
                    }
                    group("测速与表盘") {
                        if store.model.brand != .zeeho {
                            pending("优先使用车辆蓝牙数据", "待接入车辆 BLE 遥测", "antenna.radiowaves.left.and.right")
                        }
                        unavailableSwitch("下雨天气提醒", "待接入高德天气与定位", "cloud.rain", .lavender)
                        Divider()
                        settingSwitch("氮气加速特效", "当前仅手机模拟主题预览生效", "bolt.horizontal.fill", .pink, $nitroEnabled)
                        if nitroEnabled {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("氮气特效配色").font(.subheadline.weight(.semibold))
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                                    ForEach(NitroColorPreset.allCases) { preset in
                                        let rgb = preset.swatchRGB
                                        Button { nitroColor = preset.rawValue } label: {
                                            HStack(spacing: 4) {
                                                Circle().fill(DomainColor.color(red: rgb.r / 255, green: rgb.g / 255, blue: rgb.b / 255))
                                                    .frame(width: 9, height: 9)
                                                Text(preset.shortLabel).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                                            }.frame(maxWidth: .infinity, minHeight: 44)
                                                .background(BentoTokens.elevated, in: RoundedRectangle(cornerRadius: 8))
                                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(nitroColor == preset.rawValue ? BentoAccent.lavender.fill : Color.clear, lineWidth: 1.5))
                                        }.buttonStyle(.plain)
                                            .accessibilityAddTraits(nitroColor == preset.rawValue ? .isSelected : [])
                                    }
                                }
                            }
                            Picker("氮气触发方式", selection: $nitroMode) {
                                ForEach(NitroTriggerMode.allCases) { value in Text(value.shortLabel).tag(value.rawValue) }
                            }.pickerStyle(.segmented)
                            if nitroMode == NitroTriggerMode.factoryOnly.rawValue {
                                Text("原厂模式等待真实车辆 BLE 数据；模拟预览不会伪造原厂触发。")
                                    .font(.caption).foregroundStyle(BentoTokens.secondary)
                            } else {
                                Toggle("算法氮气蓄力冷却", isOn: $nitroCooldown)
                                Picker("算法触发灵敏度", selection: $nitroSensitivity) {
                                    ForEach(NitroSensitivity.allCases) { value in Text(value.shortLabel).tag(value.rawValue) }
                                }.pickerStyle(.segmented)
                            }
                            VStack(alignment: .leading) {
                                Text("爆闪延迟：\(nitroDelay, specifier: "%.1f") 秒")
                                Slider(value: $nitroDelay, in: NitroBoostConfig.minStrobeDelaySec...NitroBoostConfig.maxStrobeDelaySec, step: 0.1)
                            }
                            Text("仅作用于手机模拟主题预览；真实 GPS 和车机投屏不启用此特效，不控制车辆动力。")
                                .font(.caption).foregroundStyle(BentoTokens.secondary)
                        }
                        Divider()
                        settingSwitch("车速灵敏度优化", "融合手机惯导；下次测速会话生效", "gyroscope", .lavender, $imuFusion)
                        if imuFusion {
                            Picker("加速跟手度", selection: $speedResponse) {
                                ForEach(DashboardSpeedResponse.allCases, id: \.rawValue) { response in
                                    Text(response.label).tag(response.rawValue)
                                }
                            }.pickerStyle(.segmented)
                        }
                        Text("下次手机测速或真实数据台架会话生效；无新鲜 GPS 时不使用惯导推算。")
                            .font(.caption).foregroundStyle(BentoTokens.secondary)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("速度表满刻度（km/h）")
                            Picker("速度表满刻度", selection: Binding(get: { store.maxScaleKmh }, set: store.setMaxScale)) {
                                ForEach(NativeThemeStore.scaleOptions, id: \.self) { value in
                                    Text("\(Int(value))").tag(value)
                                }
                            }.pickerStyle(.segmented)
                            Text("立即应用于原生预览与缩略图").font(.caption).foregroundStyle(BentoTokens.secondary)
                        }
                    }
                    group("网页预览服务") {
                        unavailableSwitch("网页预览", "待接入局域网服务及日志导出，默认关闭", "globe", .lavender)
                    }
                }.padding(BentoTokens.pageInset)
            }
            .background(BentoTokens.canvas)
            .foregroundStyle(BentoTokens.text)
            .tint(AppleProColors.action)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func settingSwitch(_ title: String, _ detail: String, _ icon: String,
                               _ accent: BentoAccent, _ value: Binding<Bool>) -> some View {
        DashboardReferenceRow(title: title, subtitle: detail, symbol: icon, accent: accent) {
            Toggle(title, isOn: value).labelsHidden().tint(AppleProColors.action)
        }
    }

    private func unavailableSwitch(_ title: String, _ detail: String, _ icon: String,
                                   _ accent: BentoAccent) -> some View {
        DashboardReferenceRow(title: title, subtitle: detail, symbol: icon, accent: accent) {
            Toggle(title, isOn: .constant(false)).labelsHidden().disabled(true)
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AppleProSectionLabel(title: title)
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(BentoTokens.cardInset)
                .appleProCardSurface(radius: BentoTokens.cardRadius)
        }
    }

    private func pending(_ title: String, _ detail: String, _ icon: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            BentoIconBadge(symbol: icon, accent: .lavender)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(BentoTokens.secondary)
            }
            Spacer(minLength: 4)
            Text("待接入").font(.caption2).foregroundStyle(BentoTokens.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
