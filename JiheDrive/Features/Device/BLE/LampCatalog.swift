import Foundation

/// 速牛产品目录（369 个产品）：
/// 蓝牙广播名按「前缀匹配（含跳过前 2 位）取最长」命中产品，
/// 产品名含 AE7/M5/FX/角度 时自动映射调试类型——与安卓版自动识别完全一致。
/// 产品再经 productId 关联每产品独立的模式库。
enum LampCatalog {

    struct Match {
        let productName: String
        let productId: Int?
    }

    private static let lock = NSLock()
    private static var loaded = false
    /// blePrefix → (productName, productId)
    private static var products: [String: (name: String, productId: Int?)] = [:]

    private static func loadIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard let url = Bundle.main.url(forResource: "catalog-seed", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let map = root["bleProductNameMap"] as? [String: Any] else { return }
        var parsed: [String: (name: String, productId: Int?)] = [:]
        for (prefix, entry) in map {
            guard let product = entry as? [String: Any],
                  let name = product["productName"] as? String, !name.isEmpty else { continue }
            parsed[prefix] = (name, (product["productId"] as? NSNumber)?.intValue)
        }
        products = parsed
    }

    /// 蓝牙广播名 → 产品（最长前缀匹配：name.hasPrefix(prefix) 或跳过前 2 位后 hasPrefix）
    static func match(for bleName: String) -> Match? {
        loadIfNeeded()
        guard !bleName.isEmpty, !products.isEmpty else { return nil }
        var bestPrefixLength = 0
        var best: Match?
        for (prefix, product) in products {
            guard !prefix.isEmpty else { continue }
            let matched = bleName.hasPrefix(prefix)
                || (bleName.count > 2 && bleName.dropFirst(2).hasPrefix(prefix))
            if matched, prefix.count > bestPrefixLength {
                bestPrefixLength = prefix.count
                best = Match(productName: product.name, productId: product.productId)
            }
        }
        return best
    }

    static func productName(for bleName: String) -> String? {
        match(for: bleName)?.productName
    }
}

// MARK: - 每产品模式库（15848 个模式 / 272 个产品）

/// 模式库中的一条模式：名称 / 模式号 / 所属分组，均来自云端按产品的真实数据
struct LampLibraryMode: Identifiable {
    let no: String
    let name: String
    let groupName: String
    let modeId: Int?
    let canUse: Bool

    var id: String { "\(groupName)-\(no)-\(modeId ?? -1)" }

    /// 模式号数值（"001" → 1；优先十进制，兼容十六进制写法）
    var number: Int? {
        let trimmed = no.trimmingCharacters(in: .whitespaces)
        if let v = Int(trimmed) { return v }
        if let v = Int(trimmed, radix: 16) { return v }
        return nil
    }

    /// 常用灯效英文词 → 中文（云端模式名为英文）
    private static let wordMap: [(String, String)] = [
        ("Rainbow", "彩虹"), ("Colorful", "七彩"), ("Gradient", "渐变"), ("Breathing", "呼吸"),
        ("Flash", "闪光"), ("Strobe", "频闪"), ("Wave", "波浪"), ("Chase", "追逐"),
        ("Flow", "流动"), ("Blink", "眨闪"), ("Static", "常亮"), ("Solid", "纯色"),
        ("Meteor", "流星"), ("Star", "星空"), ("Fire", "火焰"), ("Water", "水波"),
        ("Heart", "心跳"), ("Music", "音乐"), ("Running", "跑马"), ("Scan", "扫描"),
        ("Sweep", "扫光"), ("Pulse", "脉冲"), ("Twinkle", "闪亮"), ("Spark", "火花"),
        ("Comet", "彗星"), ("Snake", "蛇形"), ("Double", "双"), ("Triple", "三"),
        ("White", "白"), ("Red", "红"), ("Blue", "蓝"), ("Green", "绿"),
        ("Yellow", "黄"), ("Purple", "紫"), ("Cyan", "青"), ("Orange", "橙"),
        ("Pink", "粉"), ("Left", "左"), ("Right", "右"), ("Center", "中心"),
    ]

    /// 中文名：逐词替换常用灯效词；整串命中后去掉词间空格
    var displayName: String {
        var text = name
        for (en, zh) in Self.wordMap where text.contains(en) {
            text = text.replacingOccurrences(of: en, with: zh)
        }
        if text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
            text = text.replacingOccurrences(of: " ", with: "")
        }
        return text
    }

    /// 分组名 → 本 App 的通道（行车/开机/转向/急刹）；其余分组不附加通道 TLV
    var channel: LampChannel? {
        switch groupName.lowercased() {
        case "driving": return .driving
        case "welcome": return .welcome
        case "turn": return .turn
        case "brake": return .brake
        default: return nil
        }
    }

    /// 分组中文名
    var groupTitle: String {
        switch groupName.lowercased() {
        case "driving": return "行车"
        case "welcome": return "开机"
        case "turn": return "转向"
        case "brake": return "急刹"
        case "tail", "tail1", "tail2": return "尾灯"
        case "light ring": return "灯环"
        case "shift1", "shift2": return "换挡"
        default: return groupName.isEmpty ? "其他" : groupName
        }
    }

    // MARK: 模式视觉档案（模式库无颜色字段，按名称词表推断主色与灯效）

    struct Visual: Equatable {
        enum Effect: Equatable { case steady, breathe, strobe, flow, rainbow }
        /// RGB 0–1 三元组，1–2 个为渐变色，5 个为彩虹全谱
        /// （元组数组无法自动合成 Equatable，手写逐位比较）
        var stops: [(Double, Double, Double)]
        var effect: Effect

        static func == (lhs: Visual, rhs: Visual) -> Bool {
            guard lhs.effect == rhs.effect, lhs.stops.count == rhs.stops.count else { return false }
            for (a, b) in zip(lhs.stops, rhs.stops) where a != b { return false }
            return true
        }
    }

    /// 名称 → 主色/灯效推断（英文原名与中文名都参与匹配）
    var visual: Visual {
        let lower = name.lowercased()
        let text = lower + " " + displayName

        // 1) 主色：红蓝绿黄紫青橙粉白，命中即用
        let colorTable: [(String, (Double, Double, Double))] = [
            ("red", (0.95, 0.22, 0.22)), ("蓝", (0.25, 0.5, 1.0)),
            ("blue", (0.25, 0.5, 1.0)), ("绿", (0.2, 0.85, 0.4)),
            ("green", (0.2, 0.85, 0.4)), ("黄", (1.0, 0.85, 0.2)),
            ("yellow", (1.0, 0.85, 0.2)), ("紫", (0.7, 0.35, 1.0)),
            ("purple", (0.7, 0.35, 1.0)), ("青", (0.2, 0.9, 0.95)),
            ("cyan", (0.2, 0.9, 0.95)), ("橙", (1.0, 0.55, 0.15)),
            ("orange", (1.0, 0.55, 0.15)), ("粉", (1.0, 0.45, 0.7)),
            ("pink", (1.0, 0.45, 0.7)), ("白", (0.98, 0.98, 1.0)),
            ("white", (0.98, 0.98, 1.0)), ("amber", (1.0, 0.62, 0.1)),
        ]
        var color: (Double, Double, Double)?
        for (word, rgb) in colorTable where text.contains(word) {
            color = rgb
            break
        }

        // 2) 灯效类型：频闪 > 呼吸 > 流动 > 彩虹 > 常亮
        let strobeWords = ["flash", "strobe", "blink", "twinkle", "闪"]
        let breatheWords = ["breathing", "breathe", "pulse", "heart", "呼吸", "心跳", "脉冲"]
        let flowWords = ["wave", "chase", "flow", "meteor", "running", "scan", "sweep",
                         "comet", "snake", "star", "spark", "fire", "water", "trail",
                         "波浪", "追逐", "流动", "流星", "跑马", "扫描", "扫光", "彗星",
                         "蛇形", "星空", "火花", "火焰", "水波"]
        let rainbowWords = ["rainbow", "colorful", "gradient", "彩虹", "七彩", "渐变"]

        let effect: Visual.Effect
        if strobeWords.contains(where: text.contains) {
            effect = .strobe
        } else if breatheWords.contains(where: text.contains) {
            effect = .breathe
        } else if flowWords.contains(where: text.contains) {
            effect = .flow
        } else if rainbowWords.contains(where: text.contains) && color == nil {
            effect = .rainbow
        } else {
            effect = .steady
        }

        // 3) 色板：七彩/彩虹词命中即用全谱（可与呼吸/频闪等效果叠加）；
        //    单色配深浅两档渐变；无色词回退暖白
        if rainbowWords.contains(where: text.contains) && color == nil {
            return Visual(stops: [(1.0, 0.3, 0.3), (1.0, 0.75, 0.25), (0.4, 0.9, 0.4),
                                  (0.2, 0.85, 0.95), (0.5, 0.45, 1.0)], effect: effect)
        }
        let base = color ?? (0.92, 0.92, 0.97)
        let dim = (base.0 * 0.5, base.1 * 0.5, base.2 * 0.55)
        return Visual(stops: [base, dim], effect: effect)
    }
}

enum LampModeLibrary {
    private static let lock = NSLock()
    private static var cache: [Int: [LampLibraryMode]]?

    /// productId → 该产品可用模式列表（canUse != false）
    static func modes(for productId: Int?) -> [LampLibraryMode] {
        guard let productId, let all = loadAll() else { return [] }
        return all[productId] ?? []
    }

    private static func loadAll() -> [Int: [LampLibraryMode]]? {
        lock.lock()
        defer { lock.unlock() }
        if let cache { return cache }
        guard let url = Bundle.main.url(forResource: "mode-library-seed", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["products"] as? [String: Any] else { return nil }
        // 瘦身版结构：products.{productId} = { name, modes: [{ name, no, groupName, modeId }] }
        var result: [Int: [LampLibraryMode]] = [:]
        for (key, entry) in raw {
            guard let productId = Int(key),
                  let product = entry as? [String: Any],
                  let modes = product["modes"] as? [[String: Any]] else { continue }
            result[productId] = modes.compactMap { item in
                let no = (item["no"] as? String) ?? ""
                guard !no.isEmpty else { return nil }
                return LampLibraryMode(
                    no: no,
                    name: (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "模式 \(no)",
                    groupName: (item["groupName"] as? String) ?? "",
                    modeId: (item["modeId"] as? NSNumber)?.intValue,
                    canUse: true)
            }
        }
        cache = result
        return result
    }
}
