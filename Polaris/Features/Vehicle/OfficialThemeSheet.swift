import SwiftUI
import UIKit

/// 极核官方车辆主题列表：复用已登录的极核云端通道（/v1.0/app/cfmotoserverapp/vehicleTheme/list），
/// 展示当前车辆下已有/可用的官方主题与当前启用状态。购买与下发车机仍需在极核官方 App 操作。
struct OfficialThemeSheet: View {
    let vehicle: Vehicle

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var debugMode = DebugModeStore.shared

    private enum FilterTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case owned = "已拥有"
        var id: String { rawValue }
    }

    @State private var items: [OfficialVehicleThemeItem] = []
    @State private var filter: FilterTab = .all
    @State private var loading = false
    @State private var errorText: String?
    @State private var selected: OfficialVehicleThemeItem?
    @State private var rawDiagnostic: String?
    @State private var copiedToast = false

    private var hasOwnershipDistinction: Bool {
        items.contains { !$0.isOwned } && items.contains { $0.isOwned }
    }

    private var filteredItems: [OfficialVehicleThemeItem] {
        switch filter {
        case .all: return items
        case .owned: return items.filter(\.isOwned)
        }
    }

    var body: some View {
        SheetShell(
            title: "官方主题",
            subtitle: vehicle.name,
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    headerBar

                    if let errorText {
                        SoftBanner(text: errorText, icon: "exclamationmark.triangle.fill", tone: Theme.orange)
                    } else if !loading && filteredItems.isEmpty {
                        emptyCard
                    } else {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 10),
                                GridItem(.flexible(), spacing: 10)
                            ],
                            spacing: 10
                        ) {
                            ForEach(filteredItems) { item in
                                themeTile(item)
                            }
                        }
                    }

                    if (debugMode.isEnabled || (!loading && items.isEmpty && errorText == nil)),
                       let rawDiagnostic, !rawDiagnostic.isEmpty {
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
        .sheet(item: $selected) { item in
            themeDetail(item)
        }
        .overlay(alignment: .bottom) {
            if copiedToast {
                Text("已复制响应结构")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Theme.label.opacity(0.85), in: Capsule())
                    .padding(.bottom, 24)
            }
        }
        .animation(.easeOut(duration: 0.2), value: copiedToast)
    }

    // MARK: - 顶栏筛选与计数

    private var headerBar: some View {
        HStack(spacing: 8) {
            if hasOwnershipDistinction {
                HStack(spacing: 6) {
                    ForEach(FilterTab.allCases) { tab in
                        let active = filter == tab
                        Button {
                            withAnimation(Motion.quick) { filter = tab }
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 12.5, weight: active ? .bold : .semibold))
                                .foregroundStyle(active ? .white : Theme.secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(active ? Theme.brand : Theme.surface)
                                )
                        }
                        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    }
                }
            } else {
                Text("车辆官方主题")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
            }

            Spacer()

            if loading {
                ProgressView().scaleEffect(0.75)
            } else {
                Text("\(filteredItems.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.tertiary)
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Theme.surface))
                }
                .buttonStyle(PressableStyle(scale: 0.92, brightness: 0))
                .accessibilityLabel("刷新官方主题")
            }
        }
        .padding(.top, 2)
    }

    // MARK: - 主题卡片

    private func themeTile(_ item: OfficialVehicleThemeItem) -> some View {
        Button {
            selected = item
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color(hex: 0x0B1220))
                    .overlay {
                        if let url = item.coverURL {
                            CachedRemoteImage(url: url, contentMode: .fill)
                        } else {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if item.isLive {
                            statusBadge("使用中", tint: Theme.green)
                        } else if hasOwnershipDistinction && item.isOwned {
                            statusBadge("已拥有", tint: Theme.brand)
                        }
                    }

                Text(item.name)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if let scope = item.scopeText, !scope.isEmpty {
                        Text(scope)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    } else {
                        Text(item.isLive ? "当前仪表使用中" : (item.isOwned ? "已拥有" : "官方商城"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(item.isLive ? Theme.green : Theme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if let price = item.priceText {
                        Text(price)
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Theme.orange)
                    }
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(item.isLive ? Theme.green.opacity(0.5) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
    }

    private func statusBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.92)))
            .padding(6)
    }

    // MARK: - 详情弹窗

    private func themeDetail(_ item: OfficialVehicleThemeItem) -> some View {
        SheetShell(title: item.name, onClose: { selected = nil }) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    let previewURLs = item.galleryURLs.isEmpty ? [item.coverURL].compactMap { $0 } : item.galleryURLs
                    if !previewURLs.isEmpty {
                        ForEach(Array(previewURLs.enumerated()), id: \.offset) { _, url in
                            Color.clear
                                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .background(Color(hex: 0x0B1220))
                                .overlay {
                                    CachedRemoteImage(url: url, contentMode: .fill)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                                )
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(item.name)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(Theme.label)
                            Spacer()
                            if item.isLive {
                                StatusPill(text: "使用中", color: Theme.green, pulsing: false)
                            } else if item.isOwned {
                                StatusPill(text: "已拥有", color: Theme.brand, pulsing: false)
                            }
                        }

                        if let scope = item.scopeText, !scope.isEmpty {
                            Text("适用范围：\(scope)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.secondary)
                        }

                        if let desc = item.descText, !desc.isEmpty {
                            Text(desc)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if let price = item.priceText {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(price)
                                    .font(.system(size: 16, weight: .bold, design: .rounded))
                                    .foregroundStyle(Theme.orange)
                                if let origin = item.originPriceText {
                                    Text(origin)
                                        .font(.system(size: 12, weight: .medium))
                                        .strikethrough()
                                        .foregroundStyle(Theme.tertiary)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    SoftBanner(
                        text: "当前展示的是极核云端官方主题；付费购买与下发车机仪表请在极核官方 App 中操作。",
                        icon: "info.circle.fill",
                        tone: Theme.brand
                    )
                }
                .padding(.horizontal, Theme.page)
                .padding(.bottom, 28)
            }
        }
        .sheetChrome(detents: [.medium, .large])
    }

    // MARK: - 空态与调试辅助

    private var emptyCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Theme.tertiary)
            Text("当前车辆暂无官方主题")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.secondary)
            Text("已在极核官方 App 领取或购买并绑定本车的主题会同步展示在这里。")
                .font(.system(size: 12))
                .foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func diagnosticCard(_ raw: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("接口响应诊断（不含 Token）")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Button("复制") {
                    UIPasteboard.general.string = raw
                    copiedToast = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedToast = false }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.brand)
            }
            Text(raw.prefix(600))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 网络加载

    private func reload() async {
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let res = try await ZeehoClient.shared.get(
                "/v1.0/app/cfmotoserverapp/vehicleTheme/list",
                query: ["vinNo": vehicle.vinNo],
                fresh: true
            )
            let code = ZeehoClient.codeString(res["code"])
            guard code == "10000" || code == "0" || code.isEmpty else {
                errorText = ZeehoClient.errorText(res) ?? "读取官方主题失败（\(code)）"
                rawDiagnostic = Self.prettyJSON(res)
                return
            }
            let parsed = OfficialVehicleThemeItem.parseList(res["data"])
            items = parsed
            rawDiagnostic = Self.prettyJSON(res)
            if filter == .owned && !hasOwnershipDistinction {
                filter = .all
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private static func prettyJSON(_ obj: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }
}

/// 极核云端官方主题条目（自适应解析 vehicleTheme/list 响应结构）
struct OfficialVehicleThemeItem: Identifiable, Hashable {
    let id: String
    let name: String
    let scopeText: String?
    let descText: String?
    let coverURL: URL?
    let galleryURLs: [URL]
    let isLive: Bool
    let isOwned: Bool
    let priceText: String?
    let originPriceText: String?

    static func parseList(_ data: Any?) -> [OfficialVehicleThemeItem] {
        let rawList = extractRows(from: data)
        var seen = Set<String>()
        return rawList.compactMap { map in
            let id = firstString(map, keys: [
                "id", "themeId", "vehicleThemeId", "subjectId", "pkId", "themeCode", "code"
            ]) ?? UUID().uuidString
            guard seen.insert(id).inserted else { return nil }

            let name = firstString(map, keys: [
                "themeName", "name", "title", "subjectName", "displayName"
            ]) ?? "未命名主题"

            let scopeText = resolveScope(map)
            let descText = firstString(map, keys: [
                "themeDesc", "desc", "description", "remark", "subTitle", "subtitle", "introduce"
            ])

            let gallery = extractImageURLs(map)
            let coverURL = gallery.first

            let isLive = boolFlag(map, keys: [
                "useState", "isUse", "isUsing", "using", "isCurrent", "currentFlag", "usedFlag"
            ]) ?? (intValue(map["status"]) == 1 && firstString(map, keys: ["useState"]) == nil && boolFlag(map, keys: ["buyState"]) == nil)

            let explicitOwned = boolFlag(map, keys: [
                "buyState", "isBuy", "isOwned", "owned", "hasOwned", "isOwn", "ownFlag", "haveFlag", "purchased"
            ])
            let isFree = boolFlag(map, keys: ["freeFlag", "isFree"]) == true
            // vehicleTheme/list?vinNo= 默认返回该车辆已有/已授权主题；有显式购买标记时按真实标记区分
            let isOwned = explicitOwned ?? (isLive || isFree || explicitOwned == nil)

            let salePrice = doubleValue(map["discountPrice"] ?? map["salePrice"] ?? map["actualPrice"] ?? map["price"] ?? map["themePrice"])
            let originPrice = doubleValue(map["originPrice"] ?? map["originalPrice"] ?? map["marketPrice"])
            let priceText: String? = {
                guard let salePrice, salePrice > 0 else { return nil }
                return formatYuan(salePrice)
            }()
            let originPriceText: String? = {
                guard let originPrice, let salePrice, originPrice > salePrice else { return nil }
                return formatYuan(originPrice)
            }()

            return OfficialVehicleThemeItem(
                id: id,
                name: name,
                scopeText: scopeText,
                descText: descText,
                coverURL: coverURL,
                galleryURLs: gallery,
                isLive: isLive,
                isOwned: isOwned,
                priceText: priceText,
                originPriceText: originPriceText
            )
        }
    }

    private static func extractRows(from data: Any?) -> [[String: Any]] {
        if let list = data as? [[String: Any]] { return list }
        guard let map = data as? [String: Any] else { return [] }
        for key in ["list", "records", "rows", "items", "themeList", "vehicleThemeList", "myThemeList", "data"] {
            if let list = map[key] as? [[String: Any]], !list.isEmpty { return list }
            if let nested = map[key] as? [String: Any] {
                let rows = extractRows(from: nested)
                if !rows.isEmpty { return rows }
            }
        }
        // 兜底：若 data 本身是单条主题对象
        if firstString(map, keys: ["themeName", "themeId", "vehicleThemeId", "name"]) != nil {
            return [map]
        }
        return []
    }

    private static func resolveScope(_ map: [String: Any]) -> String? {
        if let text = firstString(map, keys: ["typeName", "applyTypeName", "scopeName", "tagName", "themeTypeName", "platformName"]) {
            return text
        }
        if let tags = map["tags"] as? [String], !tags.isEmpty {
            return tags.joined(separator: " | ")
        }
        if let tags = map["labelList"] as? [String], !tags.isEmpty {
            return tags.joined(separator: " | ")
        }
        return nil
    }

    private static func extractImageURLs(_ map: [String: Any]) -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        func add(_ raw: String?) {
            guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  s.hasPrefix("http://") || s.hasPrefix("https://"),
                  let u = URL(string: s),
                  seen.insert(s).inserted else { return }
            urls.append(u)
        }

        let priorityKeys = [
            "coverUrl", "previewUrl", "themeCover", "themeImg", "themePic",
            "imgUrl", "imageUrl", "picUrl", "homeUrl", "dashboardImg",
            "thumbnailUrl", "iconUrl", "bannerUrl", "appImg", "meterImg", "url"
        ]
        for key in priorityKeys {
            add(map[key] as? String)
        }

        // 解析数组或 JSON 字符串中的嵌套图片（与 wallpaperContent 同风格）
        for key in ["themeContent", "wallpaperContent", "previewList", "imageList", "images", "picList", "mediaList"] {
            guard let raw = map[key] else { continue }
            if let arr = raw as? [String] {
                arr.forEach { add($0) }
            } else if let arr = raw as? [[String: Any]] {
                for entry in arr {
                    for k in ["url", "imgUrl", "imageUrl", "picUrl", "coverUrl", "previewUrl"] {
                        add(entry[k] as? String)
                    }
                }
            } else if let text = raw as? String,
                      let data = text.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) {
                if let arr = parsed as? [[String: Any]] {
                    for entry in arr {
                        for k in ["url", "imgUrl", "imageUrl", "picUrl", "coverUrl", "previewUrl"] {
                            add(entry[k] as? String)
                        }
                    }
                } else if let arr = parsed as? [String] {
                    arr.forEach { add($0) }
                }
            }
        }
        return urls
    }

    private static func firstString(_ map: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = map[key] {
                let s = "\(value)".trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty && s != "<null>" && s != "null" { return s }
            }
        }
        return nil
    }

    private static func boolFlag(_ map: [String: Any], keys: [String]) -> Bool? {
        for key in keys {
            guard let raw = map[key] else { continue }
            if let b = raw as? Bool { return b }
            if let n = raw as? Int { return n == 1 }
            if let n = raw as? NSNumber { return n.intValue == 1 }
            let s = "\(raw)".trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if s == "1" || s == "true" || s == "yes" { return true }
            if s == "0" || s == "false" || s == "no" { return false }
        }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let n = raw as? Int { return n }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func formatYuan(_ value: Double) -> String {
        if value.rounded() == value {
            return String(format: "¥%.0f", value)
        }
        return String(format: "¥%.1f", value)
    }
}
