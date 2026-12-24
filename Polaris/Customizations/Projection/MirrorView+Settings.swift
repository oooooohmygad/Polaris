import SwiftUI

/// MirrorView 的设置/日志弹层拆分：CarPlay 设置（Wi-Fi 预设·画面参数·输出·叠画）、
/// 运行日志、扫码回填。仅本文件使用，成员保持 private；共享状态在主文件声明
/// （internal），见 MirrorView.swift 顶部注释。
extension MirrorView {


    private var qrScanSheet: some View {
        // 2× 焦距扫码：识别到 Wi-Fi 立即回调（内部自动关相机），这里回填并关闭
        WiFiQRScannerView(
            onResult: { ssid, password in
                store.wifiSSID = ssid
                store.wifiPassword = password
                store.commitWiFi()
                wifiSaved = true
                controller.appendLog("已从二维码回填 Wi-Fi「\(ssid)」")
                showQRScan = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    wifiSaved = false
                }
            },
            onCancel: { showQRScan = false }
        )
    }


    // MARK: - 运行日志弹窗（完整列表 + 导出 / 清空 / 复制）

    var logsSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    // 调试模式开关：默认关（不写盘、零磁盘 I/O）；排障导出前打开。
                    // 全局开关在「我的」右上角瓢虫图标，这里做同步入口
                    Toggle("调试模式（写日志文件）", isOn: Binding(
                        get: { debugMode.isEnabled },
                        set: { debugMode.isEnabled = $0 }
                    ))
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .tint(Theme.brand)
                    .onChange(of: debugMode.isEnabled) { _, on in
                        MirrorLogStore.append(on ? "调试模式已开启，日志开始落盘"
                                                : "调试模式已关闭，日志停止落盘")
                    }
                    Text("关闭时不写日志文件，页面仍显示内存里的最近 200 条；需要导出排查问题时先打开。")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 16) {
                        Button {
                            if let url = MirrorLogStore.exportFile() {
                                SystemSheetPresenter.share([url])
                            }
                        } label: {
                            Label("导出", systemImage: "square.and.arrow.up")
                                .scaledFont(13, weight: .semibold)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        Button {
                            UIPasteboard.general.string = controller.logs.joined(separator: "\n")
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                                .scaledFont(13, weight: .semibold)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        Button {
                            controller.clearLogs()
                            MirrorLogStore.clearAll()
                        } label: {
                            Label("清空", systemImage: "trash")
                                .scaledFont(13, weight: .semibold)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        Spacer()
                    }

                    if controller.logs.isEmpty {
                        Text("暂无日志")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(controller.logs.suffix(200).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .scaledFont(11, design: .monospaced)
                                .foregroundStyle(Theme.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("运行日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { showLogs = false } }
            }
        }
    }

    /// 设置弹窗：无分区小标题，顺序 = Wi-Fi 预设 → 画面 → 输出 → 叠画。
    var settingsSheet: some View {
        SheetShell(
            title: "CarPlay 设置",
            onClose: { showSettings = false }
        ) {
            ScrollView(showsIndicators: false) {
                AppleProDeviceDetailStack(bottom: 36) {
                    AppleProSectionLabel(title: "连接与投屏")
                    wifiSetupCard
                    outputSettingsCard
                    AppleProSectionLabel(title: "画面与叠画")
                    displayConfigCard
                    bmsOverlaySettingsCard
                    speedOverlaySettingsCard
                }
            }
            .background(Theme.groupedBackground)
        }
        .sheetChrome()
        // 扫码弹窗挂在内层 Wi-Fi 卡上：从设置弹窗内部弹出（叠加呈现），
        // 挂在外层会与设置弹窗抢同一呈现通道，表现为「关掉设置才弹扫码」
        .sheet(isPresented: $showQRScan) {
            qrScanSheet
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }    }

    /// 外观和主屏图标。仪表分辨率、帧率由车机协商，这里不再提供档位。
    private var displayConfigCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 14) {
                settingsIconTitle("画面", icon: "rectangle.ratio.16.to.9", tint: Theme.brand)
                Text("仪表的分辨率和帧率由车机协商，App 改不了。")
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                chipRow("外观",
                        items: CPDisplayConfig.Appearance.allCases.map(\.title),
                        symbols: ["circle.lefthalf.filled", "sun.max.fill", "moon.fill"],
                        currentIndex: CPDisplayConfig.Appearance.allCases
                            .firstIndex(of: carPlayAppearance) ?? 0) { index in
                    let value = CPDisplayConfig.Appearance.allCases[index]
                    carPlayAppearance = value
                    CPDisplayConfig.appearance = value
                    controller.applyCarPlayAppearance()
                }

                chipRow("主屏图标",
                        items: CPDisplayConfig.IconSize.allCases.map(\.title),
                        currentIndex: CPDisplayConfig.IconSize.allCases
                            .firstIndex(of: carPlayIconSize) ?? 1) { index in
                    let value = CPDisplayConfig.IconSize.allCases[index]
                    carPlayIconSize = value
                    CPDisplayConfig.iconSize = value
                    displayNeedsRestart = true
                }

                if displayNeedsRestart {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12, weight: .bold))
                        Text("主屏图标已修改，重新启动 CarPlay 后生效")
                            .scaledFont(12, weight: .semibold)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(AppleProColors.warning)
                    .padding(10)
                    .background(AppleProColors.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                Toggle("返回后台自动画中画", isOn: $autoPiPOnBackground)
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .tint(Theme.brand)
                    .onChange(of: autoPiPOnBackground) { _, value in
                        CPDisplayConfig.autoPiPOnBackground = value
                        controller.syncAutoPictureInPicturePolicy()
                    }
            }
        }
    }

    /// 「标题 + 整行 chip 组」选择器：选中项使用自适应 selectionFill / selectionInk 契约，
    /// 可选 symbols（SF Symbol 前缀）或 circleSizes（圆形大小预览，图标大小档用）。
    private func chipRow(_ title: String,
                         items: [String],
                         symbols: [String]? = nil,
                         circleSizes: [CGFloat]? = nil,
                         currentIndex: Int,
                         action: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(Theme.label)
            HStack(spacing: 8) {
                ForEach(items.indices, id: \.self) { index in
                    let selected = index == currentIndex
                    Button {
                        guard index != currentIndex else { return }
                        action(index)
                    } label: {
                        HStack(spacing: 5) {
                            if let symbols, index < symbols.count {
                                Image(systemName: symbols[index])
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            if let circleSizes, index < circleSizes.count {
                                Circle()
                                    .fill(selected ? AppleProColors.selectionInk : Theme.secondary.opacity(0.45))
                                    .frame(width: circleSizes[index], height: circleSizes[index])
                            }
                            Text(items[index])
                                .scaledFont(12.5, weight: selected ? .bold : .semibold)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(selected ? AppleProColors.selectionInk : Theme.label)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected ? AppleProColors.selectionFill : Theme.surfaceAlt)
                        )
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    /// 投屏速度浮窗设置：开关 / 角落位置 / 尺寸
    private var speedOverlaySettingsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "speedometer")
                        .scaledFont(13, weight: .semibold)
                        .foregroundStyle(AppleProColors.onAction)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.brand))
                    Text("速度浮窗")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 8)
                    Toggle("", isOn: $speedOverlayEnabled)
                        .labelsHidden()
                        .tint(Theme.brand)
                        .accessibilityLabel("速度浮窗")
                        .onChange(of: speedOverlayEnabled) { _, value in
                            SpeedOverlayConfig.enabled = value
                            if value, controller.phase.isRunning {
                                SpeedLocator.shared.start()
                            } else {
                                SpeedLocator.shared.stop()
                            }
                            SpeedOverlayBurnIn.shared.setPipelineActive(controller.phase.isRunning)
                            SpeedOverlayBurnIn.shared.synchronizeEnabled()
                        }
                }

                if speedOverlayEnabled {
                    HStack(spacing: 8) {
                        ForEach(BMSOverlayConfig.Position.allCases) { pos in
                            let selected = speedOverlayPosition == pos
                            Button {
                                speedOverlayPosition = pos
                                SpeedOverlayConfig.position = pos
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: pos.icon)
                                        .scaledFont(15, weight: .semibold)
                                    Text(pos.title)
                                        .scaledFont(11, weight: .semibold)
                                }
                                .foregroundStyle(selected ? AppleProColors.onAction : Theme.label)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? Theme.brand : Theme.surfaceAlt)
                                )
                            }
                            .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                        }
                    }

                    chipRow("尺寸",
                            items: BMSOverlayConfig.Size.allCases.map(\.title),
                            currentIndex: BMSOverlayConfig.Size.allCases
                                .firstIndex(of: speedOverlaySize) ?? 1) { index in
                        let value = BMSOverlayConfig.Size.allCases[index]
                        speedOverlaySize = value
                        SpeedOverlayConfig.size = value
                    }

                    Text("基于 GPS 实时车速烧录到投屏画面，锁屏期间保持更新。")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func settingsIconTitle(_ title: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppleProColors.onAction)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint))
            Text(title)
                .scaledFont(15, weight: .bold)
                .foregroundStyle(Theme.label)
            Spacer(minLength: 0)
        }
    }

    /// BMS 叠画：实时预览与调节合并一块（对位置/尺寸/字段的修改即时反映在预览里）。
    private var bmsOverlaySettingsCard: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppleProColors.onAction)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppleProColors.charge))
                    Text("BMS 叠画")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 8)
                    Toggle("BMS 叠画", isOn: $bmsOverlayEnabled)
                        .labelsHidden()
                        .tint(AppleProColors.charge)
 
                }

                if bmsOverlayEnabled {
                    RangeLearningSummaryRow()

                    DisclosureGroup {
                    VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        ForEach(BMSOverlayConfig.Position.allCases) { pos in
                            let selected = !bmsOverlayCustom && bmsOverlayPosition == pos
                            Button {
                                bmsOverlayPosition = pos
                                BMSOverlayConfig.position = pos
                                bmsOverlayCustom = false
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: pos.icon)
                                        .font(.system(size: 15, weight: .semibold))
                                    Text(pos.title)
                                        .scaledFont(11, weight: .semibold)
                                }
                                .foregroundStyle(selected ? AppleProColors.selectionInk : Theme.label)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 46)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? AppleProColors.selectionFill : Theme.surfaceAlt)
                                )
                            }
                            .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }

                    // 背景透明度（投到仪表时叠画挡画面的程度，实时可调）
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("背景透明度")
                                .scaledFont(12, weight: .bold)
                                .foregroundStyle(Theme.secondary)
                            Spacer()
                            Text("\(Int(bmsOverlayOpacity * 100))%")
                                .scaledFont(12, weight: .semibold, design: .rounded)
                                .monospacedDigit()
                                .foregroundStyle(Theme.secondary)
                        }
                        Slider(value: $bmsOverlayOpacity, in: BMSOverlayConfig.opacityRange) { editing in
                            guard !editing else { return }
                            BMSOverlayConfig.overlayOpacity = bmsOverlayOpacity
                            refreshBMSOverlayBurnIn()
                        }
                        .tint(AppleProColors.charge)
                    }

                    // 尺寸 + 字段（两列并排，紧凑）
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("尺寸")
                                .scaledFont(12, weight: .bold)
                                .foregroundStyle(Theme.secondary)
                            ForEach(BMSOverlayConfig.Size.allCases) { item in
                                Button {
                                    bmsOverlaySize = item
                                    BMSOverlayConfig.size = item
                                } label: {
                                    Text(item.title)
                                        .scaledFont(12, weight: .semibold)
                                        .foregroundStyle(bmsOverlaySize == item ? AppleProColors.onAction : Theme.label)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .background(
                                            Capsule().fill(bmsOverlaySize == item ? Theme.brand : Theme.surfaceAlt)
                                        )
                                }
                                .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                                .accessibilityAddTraits(bmsOverlaySize == item ? .isSelected : [])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("字段")
                                .scaledFont(12, weight: .bold)
                                .foregroundStyle(Theme.secondary)
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                                ForEach(BMSOverlayConfig.Field.allCases) { field in
                                    let on = bmsOverlayFields.contains(field)
                                    Button {
                                        var next = bmsOverlayFields
                                        if on {
                                            guard next.count > 1 else { return }
                                            next.remove(field)
                                        } else {
                                            next.insert(field)
                                        }
                                        bmsOverlayFields = next
                                        BMSOverlayConfig.fields = next
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: field.icon)
                                                .font(.system(size: 10, weight: .semibold))
                                            Text(field.title)
                                                .scaledFont(11, weight: .semibold)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.8)
                                        }
                                        .foregroundStyle(on ? Theme.brand : Theme.secondary)
                                        .padding(.horizontal, 6)
                                        .frame(minHeight: 44)
                                        .frame(maxWidth: .infinity)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(on ? Theme.brand.opacity(0.12) : Theme.surfaceAlt)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(on ? Theme.brand.opacity(0.35) : Color.clear, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                                    .accessibilityValue(on ? "已开启" : "已关闭")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text(overlaySource.previewConnected
                         ? "位置也可以直接在预览画面上拖。"
                         : "尚无有效电池数据（BMS 或计量模块），电池字段显示 --。")
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                    }
                    } label: {
                        Text("位置 · 尺寸 · 字段")
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(Theme.secondary)
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .tint(Theme.secondary)
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - 输出设置（画面输出到哪：本机预览，可选投到极核仪表）

    private var outputSettingsCard: some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "tv.and.hifispeaker.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppleProColors.onAction)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppleProColors.warning))
                    Text("输出设置")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 0)
                    if store.castToZeeho {
                        if controller.zeehoStatus.hasPrefix("失败") {
                            Button {
                                controller.retryDashboardLink()
                            } label: {
                                Label("重试", systemImage: "arrow.clockwise")
                                    .font(Theme.caption.weight(.semibold))
                                    .foregroundStyle(Theme.brand)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                        }
                        StatusPill(text: controller.zeehoStatus,
                                   color: controller.zeehoStatus == "投屏中" ? AppleProColors.charge : Theme.secondary)
                    }
                }

                Toggle("投到极核仪表", isOn: $store.castToZeeho)
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .tint(Theme.brand)
                    .onChange(of: store.castToZeeho) { _, value in
                        store.commitCastToZeeho()
                        controller.setCastToZeeho(value)
                    }
                Text("先出本机画面（家里 Wi-Fi 即可）。投到仪表必须连车机热点。")
                    .scaledFont(11, weight: .medium)
                    .foregroundStyle(Theme.tertiary)

                Toggle("投屏时保持屏幕常亮", isOn: $keepScreenOn)
                    .font(Theme.footnote.weight(.semibold))
                    .foregroundStyle(Theme.label)
                    .tint(Theme.brand)
                    .onChange(of: keepScreenOn) { _, value in
                        CPMirrorController.keepScreenOn = value
                        if controller.phase.isRunning {
                            UIApplication.shared.isIdleTimerDisabled = value
                        }
                    }

                if store.castToZeeho {
                    // 输出参数固定为极核默认：1024×480 · 25FPS · 自动码率（2.5M×fps/25）· Baseline，
                    // 不提供调节入口（仪表只吃这套规格，高帧率/高码率档没有意义）
                    HStack(spacing: 10) {
                        Image(systemName: "gauge.with.needle")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.brand)
                            .frame(width: 24)
                        TextField("仪表 IP，如 192.168.0.1", text: $store.dashboardIP)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.decimalPad)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityLabel("仪表 IP 地址")
                            .onChange(of: store.dashboardIP) { _, _ in store.commitDashboardIP() }
                        Menu {
                            Picker("裁剪", selection: $store.cropMode) {
                                Text("居中裁剪").tag("crop")
                                Text("完整画面").tag("fit")
                            }
                        } label: {
                            Image(systemName: "crop.rotate")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.secondary)
                                .frame(width: 44, height: 44)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Theme.surfaceAlt))
                        }
                        .accessibilityLabel("裁剪方式")
                        .onChange(of: store.cropMode) { _, value in
                            store.commitCropMode()
                            controller.setCropMode(value)
                        }
                    }

                    // 使用独立分组列表弹层替代 44 项长 Menu：
                    // 避免 MirrorView 高频刷新（叠画 1Hz / Wi-Fi 轮询）重建 UIMenu 导致下拉滚动回弹到顶部。
                    Button {
                        showVehicleModelPicker = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "car.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.brand)
                            Text("车型")
                                .scaledFont(14, weight: .semibold)
                                .foregroundStyle(Theme.label)
                            Spacer(minLength: 8)
                            Text(controller.zeehoModelName)
                                .scaledFont(13, weight: .semibold)
                                .foregroundStyle(Theme.brand)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.brand.opacity(0.75))
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surfaceAlt))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
                    .sheet(isPresented: $showVehicleModelPicker) {
                        CarPlayVehicleModelPickerSheet(
                            selectedID: controller.zeehoModelID,
                            onSelect: { modelID in
                                controller.setZeehoModel(modelID)
                                if let profile = CPMirrorController.profile(for: modelID) {
                                    store.applyKnownGateway(profile.gateway)
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Wi-Fi 预设卡片（防抖自动保存 + 显式保存按钮 + 记忆状态）

    private var wifiSetupCard: some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "wifi")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppleProColors.onAction)
                        .frame(width: 28, height: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppleProColors.action))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wi-Fi 预设")
                            .scaledFont(15, weight: .bold)
                            .foregroundStyle(Theme.label)
                        Text(store.currentSSID.map { "已检测：\($0)（家里或仪表热点均可）" }
                              ?? (store.locationDenied
                                  ? "定位被拒，请手填当前 Wi-Fi 名称"
                                  : "须与手机当前网络一致：家里路由器或仪表热点都可以"))
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 0)
                    Button {
                        showQRScan = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(AppleProColors.action)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(AppleProColors.action.opacity(0.12)))
                    }
                    .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                    .accessibilityLabel("扫码读取 Wi-Fi")
                    Button { store.detectSSID() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Theme.surfaceAlt))
                    }
                    .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                    .accessibilityLabel("重新检测 Wi-Fi")
                }

                TextField("Wi-Fi 名称（SSID）", text: $store.wifiSSID)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("Wi-Fi 名称（SSID）")
                    .onChange(of: store.wifiSSID) { _, _ in scheduleWifiSave() }

                SecureField("Wi-Fi 密码（开放网络留空，否则 8–63 位）", text: $store.wifiPassword)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("Wi-Fi 密码")
                    .onChange(of: store.wifiPassword) { _, _ in scheduleWifiSave() }

                // 记忆状态行 + 显式保存按钮：
                // 名称/密码持久化（密码按 SSID 存钥匙串），启动 CarPlay 自动使用
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: hasRememberedWiFi
                              ? "checkmark.seal.fill" : "square.and.arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(hasRememberedWiFi ? AppleProColors.charge : Theme.secondary)
                        Text(hasRememberedWiFi
                             ? "已记忆「\(store.resolvedSSID)」\(store.rememberedPassword ? "· 含密码" : "")"
                             : wifiSaved ? "已保存" : "尚未记忆")
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(hasRememberedWiFi ? AppleProColors.charge : Theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button {
                        wifiSaveTask?.cancel()
                        store.commitWiFi()
                        withAnimation(Motion.gated(.easeOut(duration: 0.2))) { wifiSaved = true }
                        Task {
                            try? await Task.sleep(nanoseconds: 2_000_000_000)
                            await MainActor.run { wifiSaved = false }
                        }
                    } label: {
                        Label("保存", systemImage: "square.and.arrow.down")
                            .scaledFont(13, weight: .bold)
                            .foregroundStyle(AppleProColors.onAction)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(AppleProColors.action, in: Capsule())
                    }
                    .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
                }
                Toggle("连上此 Wi-Fi 自动投屏", isOn: $store.autoStartOnWiFi)
                    .scaledFont(14, weight: .semibold)
                    .foregroundStyle(Theme.label)
                    .tint(Theme.brand)
                    .onChange(of: store.autoStartOnWiFi) { _, _ in store.commitAutoStartOnWiFi() }
                Text("App 在前台才会启动。手动停止后，离开这张网再连上才会再自动投。")
                    .scaledFont(11)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 密码输入防抖自动保存，省掉「仅保存」按钮。
    private func scheduleWifiSave() {
        wifiSaveTask?.cancel()
        wifiSaveTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            store.commitWiFi()
            await MainActor.run { wifiSaved = true }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { wifiSaved = false }
        }
    }

    /// 名称与密码是否都已持久化（名称在 UserDefaults，密码按 SSID 存钥匙串）
    private var hasRememberedWiFi: Bool {
        !store.resolvedSSID.isEmpty
            && UserDefaults.standard.string(forKey: "cp.wifi.ssid") == store.resolvedSSID
            && (store.rememberedPassword || MirrorStore.savedPassword(for: store.resolvedSSID) != nil)
    }
}

/// 独立隔离的 CarPlay 车型选择弹层：仅接收值类型 `selectedID`，不受 MirrorView 定时刷新干扰，
/// 与仪表设置「仪表尺寸」保持一致的 Apple HIG 分组列表与极光蓝视觉规范。
private struct CarPlayVehicleModelPickerSheet: View {
    let selectedID: String
    let onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredGroups: [(group: String, entries: [InstrumentDisplayCatalog.Entry])] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return InstrumentDisplayCatalog.grouped }
        return InstrumentDisplayCatalog.grouped.compactMap { bucket in
            if bucket.group.localizedCaseInsensitiveContains(query) {
                return bucket
            }
            let matched = bucket.entries.filter { entry in
                entry.title.localizedCaseInsensitiveContains(query)
            }
            return matched.isEmpty ? nil : (bucket.group, matched)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if filteredGroups.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        ForEach(filteredGroups, id: \.group) { bucket in
                            Section {
                                ForEach(bucket.entries) { entry in
                                    let selected = entry.id == selectedID
                                    Button {
                                        onSelect(entry.id)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 12) {
                                            Text(entry.title)
                                                .font(.body.weight(selected ? .semibold : .regular))
                                                .foregroundStyle(selected ? Theme.brand : Theme.label)
                                            Spacer(minLength: 8)
                                            if selected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 18, weight: .semibold))
                                                    .foregroundStyle(Theme.brand)
                                            }
                                        }
                                        .padding(.vertical, 4)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .listRowBackground(selected ? AppleProColors.selectionFill.opacity(0.65) : Theme.surface)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            } header: {
                                Text(bucket.group)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Theme.groupedBackground)
            .navigationTitle("选择车型")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索品牌或车型"
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.brand)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}
