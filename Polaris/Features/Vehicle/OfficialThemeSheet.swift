import SwiftUI
import UIKit

/// 极核官方车辆主题状态页：
/// 复用已验证可用的极核云端接口（vehicleHomePageV2 + vehicleSetInfo）读取当前车辆正在使用的官方主题、
/// 主题背景预览、主题色与商店支持态，并在同页提供 Polaris 内置免费热加载仪表主题市场入口。
struct OfficialThemeSheet: View {
    let vehicle: Vehicle

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var debugMode = DebugModeStore.shared

    @State private var snapshot: OfficialThemeSnapshot?
    @State private var loading = false
    @State private var errorText: String?
    @State private var refreshErrorText: String?
    @State private var previewImageURL: URL?
    @State private var rawDiagnostic: String?
    @State private var copiedToast = false

    var body: some View {
        SheetShell(
            title: "官方主题",
            subtitle: vehicle.name,
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    headerBar

                    if let errorText, snapshot == nil {
                        SoftBanner(text: errorText, icon: "exclamationmark.triangle.fill", tone: AppleProColors.warning)
                    } else if let refreshErrorText, let snapshot {
                        SoftBanner(text: refreshErrorText, icon: "exclamationmark.triangle.fill", tone: AppleProColors.warning)
                    } else if let snapshot {
                        currentThemeHeroCard(snapshot)
                        themeDetailsCard(snapshot)
                    } else if loading {
                        loadingCard
                    }

                    polarisThemeMarketCard

                    SoftBanner(
                        text: "当前展示本车在极核云端同步的官方主题状态；极核官方主题商店购买与下发车机请在极核官方 App 中操作。",
                        icon: "info.circle.fill",
                        tone: Theme.brand
                    )

                    if debugMode.isEnabled, let rawDiagnostic, !rawDiagnostic.isEmpty {
                        diagnosticCard(rawDiagnostic)
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.bottom, 28)
            }
            .refreshable { await reload() }
        }
        .sheetChrome(detents: [.medium, .large])
        .task { await reload() }
        .sheet(isPresented: Binding(
            get: { previewImageURL != nil },
            set: { if !$0 { previewImageURL = nil } }
        )) {
            if let url = previewImageURL {
                fullPreviewSheet(url: url)
            }
        }
        .overlay(alignment: .bottom) {
            if copiedToast {
                ToastView(text: "已复制主题字段诊断")
                    .padding(.bottom, 24)
                    .transition(Motion.gatedTransition(.opacity))
            }
        }
        .animation(Motion.gated(.easeOut(duration: 0.2)), value: copiedToast)
    }

    // MARK: - 顶栏

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("当前车机官方主题")
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(Theme.secondary)
            Spacer()
            if loading {
                ProgressView().scaleEffect(0.75)
            } else {
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Theme.surface))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                .accessibilityLabel("刷新官方主题")
            }
        }
        .padding(.top, 2)
    }

    // MARK: - 当前官方主题主卡

    private func currentThemeHeroCard(_ info: OfficialThemeSnapshot) -> some View {
        let accentColor = info.accentColor ?? AppleProColors.action
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                if let url = info.appThemeImageURL {
                    previewImageURL = url
                }
            } label: {
                ZStack {
                    LinearGradient(
                        colors: [
                            accentColor.opacity(0.82),
                            DomainColor.c0B1220
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    if let url = info.appThemeImageURL {
                        CachedRemoteImage(url: url, contentMode: .fill)
                    } else if let carURL = vehicle.imageURL {
                        CachedRemoteImage(url: carURL, contentMode: .fit)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                    } else {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    if info.themeShopHasNew {
                        badge("有新主题", tint: AppleProColors.warning)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    badge("使用中", tint: AppleProColors.charge)
                }
                .overlay(alignment: .bottomTrailing) {
                    if info.appThemeImageURL != nil {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(8)
                    }
                }
            }
            .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))
            .disabled(info.appThemeImageURL == nil)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.displayTitle)
                        .scaledFont(17, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Text(info.displaySubtitle)
                        .scaledFont(12.5, weight: .medium)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 6)
                if let hex = info.appThemeRgb, let color = info.accentColor {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(color)
                            .frame(width: 12, height: 12)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                        Text(hex.uppercased())
                            .scaledFont(11, weight: .semibold, design: .monospaced)
                            .foregroundStyle(Theme.secondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Theme.groupedBackground, in: Capsule())
                }
            }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .scaledFont(11, weight: .bold)
            .foregroundStyle(AppleProColors.onAction)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(tint))
            .padding(8)
    }

    // MARK: - 云端主题元数据明细

    private func themeDetailsCard(_ info: OfficialThemeSnapshot) -> some View {
        VStack(spacing: 0) {
            detailRow(title: "当前官方主题", value: info.themeName ?? "默认官方主题")

            if let themeId = info.themeId {
                HairLine(inset: 14)
                detailRow(title: "主题编号", value: "#\(themeId)")
            }

            if let subjectId = info.mmiSubjectConfigId {
                HairLine(inset: 14)
                detailRow(title: "仪表主题配置 ID", value: subjectId)
            }

            if let resolution = info.resolutionText {
                HairLine(inset: 14)
                detailRow(title: "仪表分辨率", value: resolution)
            }

            HairLine(inset: 14)
            detailRow(
                title: "官方主题商店",
                value: info.themeShopSupported ? (info.themeShopHasNew ? "支持（有上新）" : "本车支持") : "暂未开启",
                valueColor: info.themeShopSupported ? AppleProColors.charge : Theme.secondary
            )
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func detailRow(title: String, value: String, valueColor: Color = Theme.secondary) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .scaledFont(14, weight: .medium)
                .foregroundStyle(Theme.label)
            Spacer(minLength: 8)
            Text(value)
                .scaledFont(14, weight: .semibold)
                .foregroundStyle(valueColor)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    // MARK: - Polaris 内置免费热加载主题市场入口

    private var polarisThemeMarketCard: some View {
        Button {
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NotificationCenter.default.post(
                    name: Notification.Name("Polaris.host.openInstrumentThemes"),
                    object: nil
                )
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Theme.brand.opacity(0.14))
                        .frame(width: 40, height: 40)
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Polaris 仪表主题市场")
                        .scaledFont(15, weight: .bold)
                        .foregroundStyle(Theme.label)
                    Text("前往「仪表」浏览免费热加载社区仪表主题")
                        .scaledFont(12, weight: .medium)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
    }

    // MARK: - 加载态、大图预览与调试诊断

    private var loadingCard: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("正在同步本车官方主题状态…")
                .scaledFont(13, weight: .medium)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func fullPreviewSheet(url: URL) -> some View {
        SheetShell(title: snapshot?.displayTitle ?? "官方主题预览", onClose: { previewImageURL = nil }) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    CachedRemoteImage(url: url, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                }
                .padding(.horizontal, Theme.page)
                .padding(.bottom, 28)
            }
        }
        .sheetChrome(detents: [.medium, .large])
    }

    private func diagnosticCard(_ raw: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("云端主题字段诊断（不含 Token）")
                    .scaledFont(12, weight: .bold)
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Button("复制") {
                    UIPasteboard.general.string = raw
                    copiedToast = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedToast = false }
                }
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(AppleProColors.action)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            Text(raw.prefix(700))
                .scaledFont(11, design: .monospaced)
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 网络加载（已验证双源并行，单源失败不阻断）

    private func reload() async {
        refreshErrorText = nil
        loading = true
        errorText = nil
        defer { loading = false }

        let vin = vehicle.vinNo
        guard !vin.isEmpty else {
            errorText = "未选中车辆"
            return
        }

        async let homeResult: Result<[String: Any], Error> = {
            do {
                let res = try await ZeehoClient.shared.get(
                    "/v1.0/app/cfmotoserverapp/vehicleHomePageV2/\(vin)",
                    fresh: true
                )
                try ZeehoClient.requireOK(res, fallback: "读取车辆首页主题状态失败")
                return .success(res["data"] as? [String: Any] ?? [:])
            } catch {
                return .failure(error)
            }
        }()

        async let settingsResult: Result<[String: Any], Error> = {
            do {
                let data = try await VehicleSettingsService.fetch(vin: vin)
                return .success(data)
            } catch {
                return .failure(error)
            }
        }()

        let (homeRes, setRes) = await (homeResult, settingsResult)

        let homeData = (try? homeRes.get())
        let setData = (try? setRes.get())

        if homeData == nil && setData == nil {
            if case .failure(let err) = homeRes {
                if snapshot == nil { errorText = err.localizedDescription } else { refreshErrorText = "刷新失败：\(err.localizedDescription)" }
            } else if case .failure(let err) = setRes {
                if snapshot == nil { errorText = err.localizedDescription } else { refreshErrorText = "刷新失败：\(err.localizedDescription)" }
            } else {
                if snapshot == nil { errorText = "暂时无法同步云端主题状态" } else { refreshErrorText = "刷新失败，暂时无法同步云端主题状态" }
            }
            return
        }

        let parsed = OfficialThemeSnapshot.parse(home: homeData ?? [:], settings: setData ?? [:])
        snapshot = parsed
        rawDiagnostic = Self.sanitizedDiagnostic(home: homeData ?? [:], settings: setData ?? [:])
    }

    private static func sanitizedDiagnostic(home: [String: Any], settings: [String: Any]) -> String? {
        func pickThemeFields(_ dict: [String: Any]) -> [String: Any] {
            var picked: [String: Any] = [:]
            for (k, v) in dict {
                let low = k.lowercased()
                if low.contains("theme") || low.contains("subject") || low.contains("wallpaper") {
                    picked[k] = v
                }
            }
            return picked
        }
        let payload: [String: Any] = [
            "vehicleHomePageV2": pickThemeFields(home),
            "vehicleSetInfo": pickThemeFields(settings)
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }
}

/// 极核官方主题云端快照（来自已验证的 vehicleHomePageV2 + vehicleSetInfo）
struct OfficialThemeSnapshot: Equatable {
    let themeId: String?
    let themeName: String?
    let appThemeImageURL: URL?
    let appThemeRgb: String?
    let appThemePlayType: String?
    let mmiSubjectConfigId: String?
    let themeShopSupported: Bool
    let themeShopHasNew: Bool
    let resolutionWidth: Int?
    let resolutionHeight: Int?

    var displayTitle: String {
        if let name = themeName, !name.isEmpty { return name }
        if let id = themeId, !id.isEmpty { return "官方主题 #\(id)" }
        return "默认官方主题"
    }

    var displaySubtitle: String {
        var parts: [String] = []
        if let id = themeId, !id.isEmpty { parts.append("主题 #\(id)") }
        if let res = resolutionText { parts.append("仪表 \(res)") }
        if parts.isEmpty {
            return themeShopSupported ? "已开启官方主题商店" : "极核云端已同步"
        }
        return parts.joined(separator: " · ")
    }

    var resolutionText: String? {
        guard let w = resolutionWidth, let h = resolutionHeight, w > 0, h > 0 else { return nil }
        return "\(w) × \(h)"
    }

    var accentColor: Color? {
        guard let raw = appThemeRgb?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        return DomainColor.dynamicHex(value)
    }

    static func parse(home: [String: Any], settings: [String: Any]) -> OfficialThemeSnapshot {
        let themeId = cleanString(settings["themeId"] ?? home["themeId"])
        let themeName = cleanString(settings["themeName"] ?? home["themeName"])
        let appThemeImageURL: URL? = {
            guard let raw = cleanString(home["appThemeImage"]),
                  raw.hasPrefix("http://") || raw.hasPrefix("https://") else { return nil }
            return URL(string: raw)
        }()
        let appThemeRgb = cleanString(home["appThemeRgb"])
        let appThemePlayType = cleanString(home["appThemePlayType"])
        let mmiSubjectConfigId = cleanString(home["mmiSubjectConfigId"])
        let themeShopSupported = boolValue(home["themeShopFlag"])
        let themeShopHasNew = boolValue(home["themeShopNewFlag"])
        let width = intValue(home["wallpaperResolutionWidth"])
        let height = intValue(home["wallpaperResolutionHeight"])

        return OfficialThemeSnapshot(
            themeId: themeId,
            themeName: themeName,
            appThemeImageURL: appThemeImageURL,
            appThemeRgb: appThemeRgb,
            appThemePlayType: appThemePlayType,
            mmiSubjectConfigId: mmiSubjectConfigId,
            themeShopSupported: themeShopSupported,
            themeShopHasNew: themeShopHasNew,
            resolutionWidth: width,
            resolutionHeight: height
        )
    }

    private static func cleanString(_ raw: Any?) -> String? {
        guard let raw else { return nil }
        if raw is NSNull { return nil }
        let s = "\(raw)".trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s == "<null>" || s == "null" { return nil }
        return s
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let b = raw as? Bool { return b }
        if let n = raw as? Int { return n == 1 }
        if let n = raw as? NSNumber { return n.intValue == 1 }
        let s = "\(raw)".trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return s == "1" || s == "true" || s == "yes"
    }

    private static func intValue(_ raw: Any?) -> Int? {
        guard let raw else { return nil }
        if let n = raw as? Int { return n }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
