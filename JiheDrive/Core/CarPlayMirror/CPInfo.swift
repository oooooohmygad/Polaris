import Foundation

/// CarPlay 会话描述：/info 属性列表、features 位图、HID 描述符与触控报告编码。
enum CPInfo {
    static let displayID = "b7e6c5a0-2222-4000-8000-00000000e402"

    /// HID 设备 uuid（hidSendReport 用）。
    enum HID {
        static let touch = "2a2a2a2a"
        static let knob = "2a2a2a2b"
        static let media = "2a2a2a2c"
        static let telephony = "2a2a2a2d"
    }

    static let touchContacts = 2
    private static let displayFeatureKnobs: Int = 0x02
    private static let displayFeatureHighFidelityTouch: Int = 0x08
    static let defaultWidthPhysicalMM = 200

    /// 会话能力位：无音频版本（音频留在 iPhone 本机）。
    static func features(audio: Bool) -> UInt64 {
        audio ? 0x615653aee2 : 0x615653aee2 & ~UInt64(0x10004540a00)
    }

    /// CarPlay 要求 maxFPS 为 30–60、步进 5。
    static func sanitizedFPS(_ fps: Int) -> Int {
        let clamped = min(60, max(30, fps))
        return ((clamped - 30) + 2) / 5 * 5 + 30
    }

    struct Configuration {
        var name: String
        var deviceID: String
        var address: String = ""
        var width: Int
        var height: Int
        var maxFPS: Int
        var port: UInt16 = 7000
        var widthPhysicalMM: Int = defaultWidthPhysicalMM
        var rightHandDrive: Bool = false
        /// CarPlay 主屏「车辆按钮」图标：方形 PNG（边长 ≤192px）。
        /// 非空时 /info 带 oemIconVisible/oemIconLabel/oemIcons，
        /// iPhone 会在 CarPlay 主屏渲染该按钮，点按时发 requestUI 命令。
        var oemIconPNG: Data?
        /// 车辆按钮下方显示的文字。
        var oemIconLabel: String = "Ride智行"

        static func `default`(deviceID: String) -> Configuration {
            // 画面参数来自设置（CPDisplayConfig）：默认 720P 档 × 仪表 32:15 比例（投极核满屏）；
            // 物理宽度决定 CarPlay 主屏图标大小（mm 越大图标越小）
            Configuration(name: "Ride智行", deviceID: deviceID,
                          width: CPDisplayConfig.width, height: CPDisplayConfig.height,
                          maxFPS: CPDisplayConfig.sanitizedFPS,
                          widthPhysicalMM: CPDisplayConfig.widthPhysicalMM)
        }
        /// 多尺寸图标（CarPlay 会挑合适的）；优先于单张 oemIconPNG
        var oemIconSet: [Data] = []
    }

    static func build(_ config: Configuration) -> [String: Any] {
        let area: [String: Any] = ["widthPixels": config.width, "heightPixels": config.height,
                                   "originXPixels": 0, "originYPixels": 0]
        var view = area
        var safe = area
        safe["drawUIOutsideSafeArea"] = true
        view["safeArea"] = safe
        let widthPhysical = config.widthPhysicalMM
        let heightPhysical = max(1, Int((Double(widthPhysical) * Double(config.height)
            / Double(config.width)).rounded()))
        let display: [String: Any] = [
            "uuid": displayID, "type": 110, "maxFPS": sanitizedFPS(config.maxFPS),
            "widthPixels": config.width, "heightPixels": config.height,
            "widthPhysical": widthPhysical, "heightPhysical": heightPhysical,
            "features": displayFeatureHighFidelityTouch | displayFeatureKnobs,
            "primaryInputDevice": 1,
            // 外观：0 = 自动跟随手机；白天/夜间由会话就绪后发 setNightMode 命令切换
            // （注意：字典字面量 key 重复会触发 Swift 运行时崩溃，此前构建 203 即因此闪退）
            "uiAppearanceMode": 0, "uiAppearanceSetting": 0,
            "mapAppearanceMode": 0, "mapAppearanceSetting": 0,
            "viewAreas": [view], "initialViewArea": 0,
        ]
        let resource: [String: Any] = ["resourceID": 1, "transferType": 1, "transferPriority": 100,
                                       "takeConstraint": 100, "borrowConstraint": 100,
                                       "unborrowConstraint": 100]
        // speechMode -1 = 配件不接管语音（音频留在手机）。写成 0 时 iPhone 会按
        // 「可借走语音」协商，RECORD 后若没有音频流就空 TEARDOWN，本机也不出画。
        let modes: [String: Any] = ["resources": [resource], "appStates": [
            ["appStateID": 2, "state": false], ["appStateID": 1, "speechMode": -1],
            ["appStateID": 3, "state": false],
        ]]
        let hidDevices = [
            hidDevice(HID.touch, name: "Ride智行触控屏",
                      descriptor: touchDescriptor(width: config.width, height: config.height)),
            hidDevice(HID.knob, name: "Ride智行旋钮", descriptor: knobDescriptor),
            hidDevice(HID.media, name: "Ride智行多媒体键", descriptor: mediaDescriptor),
            hidDevice(HID.telephony, name: "Ride智行电话键", descriptor: telephonyDescriptor),
        ]
        var info: [String: Any] = [
            "sourceVersion": "509.11",
            "features": NSNumber(value: features(audio: false)),
            "statusFlags": 4,
            "model": "JiheDrive1,1",
            "manufacturer": "Ride智行",
            "deviceID": config.deviceID,
            "bluetoothIDs": [config.deviceID],
            "name": config.name,
            "rightHandDrive": config.rightHandDrive,
            "keepAliveLowPower": false,
            "keepAliveSendStatsAsBody": false,
            "modes": modes,
            "extendedFeatures": ["vocoderInfo", "enhancedRequestCarUI"],
            "displays": [display],
            "hidDevices": hidDevices,
        ]
        let iconEntries = oemIconEntries(for: config)
        if !iconEntries.isEmpty {
            info["oemIconVisible"] = true
            info["oemIconLabel"] = config.oemIconLabel
            info["oemIcons"] = iconEntries
        }
        return info
    }

    /// 组装 oemIcons：多尺寸优先，兼容单张；尺寸解析失败的条目丢弃。
    private static func oemIconEntries(for config: Configuration) -> [[String: Any]] {
        var sources = config.oemIconSet
        if let single = config.oemIconPNG { sources.append(single) }
        var seen = Set<Int>()
        var entries: [[String: Any]] = []
        for png in sources {
            guard let size = vehicleButtonSize(in: png), !seen.contains(size) else { continue }
            seen.insert(size)
            entries.append([
                "imageData": png,
                "widthPixels": size,
                "heightPixels": size,
                "prerendered": true,
            ])
        }
        return entries
    }

    /// 从 PNG 数据块里扫描 IHDR 读边长（兼容 CgBI 块插在签名后的情况，
    /// UIImage.pngData() 的产物即是——固定偏移解析会把 CgBI 当 IHDR 读错尺寸，
    /// 导致 oemIcons 永远为空、CarPlay 主屏不显示图标和名称）；只接受 1–192 正方形。
    static func vehicleButtonSize(in png: Data) -> Int? {
        let bytes = [UInt8](png)
        guard bytes.count >= 24, bytes[0] == 0x89, bytes[1] == 0x50 else { return nil }
        var offset = 8
        while offset + 8 <= bytes.count {
            let length = bytes[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) }
            let typeStart = offset + 4
            guard typeStart + 4 <= bytes.count else { return nil }
            let type = String(bytes: bytes[typeStart..<(typeStart + 4)], encoding: .ascii) ?? ""
            let dataStart = offset + 8
            if type == "IHDR", length >= 8, dataStart + 8 <= bytes.count {
                let width = bytes[dataStart..<(dataStart + 4)].reduce(0) { $0 << 8 | Int($1) }
                let height = bytes[(dataStart + 4)..<(dataStart + 8)].reduce(0) { $0 << 8 | Int($1) }
                return width == height && (1...192).contains(width) ? width : nil
            }
            // length + type(4) + crc(4)
            let next = offset + 8 + length + 4
            if next <= offset { return nil }
            offset = next
        }
        return nil
    }

    private static func hidDevice(_ uuid: String, name: String, descriptor: Data) -> [String: Any] {
        ["hidProductID": 1, "hidVendorID": 2, "hidCountryCode": 0, "uuid": uuid, "name": name,
         "displayUUID": displayID, "hidDescriptor": descriptor]
    }

    // MARK: HID 报告

    struct TouchContact {
        let slot: Int
        let x: UInt16
        let y: UInt16
        let down: Bool
    }

    /// 每槽 6 字节：[slot, tip, xL, xH, yL, yH]；无接触的槽上报抬起。
    static func touchReport(_ contacts: [TouchContact]) -> Data {
        var report = Data(count: 6 * touchContacts)
        for slot in 0..<touchContacts {
            let offset = slot * 6
            report[offset] = UInt8(slot)
            guard let contact = contacts.first(where: { $0.slot == slot }) else { continue }
            report[offset + 1] = contact.down ? 1 : 0
            report[offset + 2] = UInt8(truncatingIfNeeded: contact.x)
            report[offset + 3] = UInt8(truncatingIfNeeded: contact.x >> 8)
            report[offset + 4] = UInt8(truncatingIfNeeded: contact.y)
            report[offset + 5] = UInt8(truncatingIfNeeded: contact.y >> 8)
        }
        return report
    }

    // 旋钮/媒体键的 HID 报告构造已随「按键控制 CarPlay」功能整体删除；
    // /info 的 HID 设备声明保留（会话协商按既有能力位工作，勿改动）。

    // MARK: HID 描述符

    private static func touchDescriptor(width: Int, height: Int) -> Data {
        let finger: [UInt8] = [0x05,0x0d,0x09,0x22,0xa1,0x02,0x09,0x38,0x75,0x08,0x95,0x01,0x81,0x02,
            0x15,0x00,0x25,0x01,0x09,0x33,0x75,0x01,0x95,0x01,0x81,0x02,0x95,0x07,0x81,0x03,
            0x05,0x01,0x26,UInt8(truncatingIfNeeded: width),UInt8(truncatingIfNeeded: width >> 8),
            0x09,0x30,0x75,0x10,0x95,0x01,0x81,0x02,0x26,UInt8(truncatingIfNeeded: height),
            UInt8(truncatingIfNeeded: height >> 8),0x09,0x31,0x81,0x02,0xc0]
        return Data([0x05,0x0d,0x09,0x04,0xa1,0x01]
            + Array(repeating: finger, count: touchContacts).flatMap { $0 } + [0xc0])
    }

    /// 与首次能出画的构建一致：旋钮 / 媒体 / 电话 HID。改描述符后 iOS 会在 RECORD 后拆会话。
    private static let knobDescriptor = Data([
        0x05,0x01,0x09,0x08,0xa1,0x01,
        0x05,0x09,0x09,0x01,0x15,0x00,0x25,0x01,0x75,0x01,0x95,0x01,0x81,0x02,
        0x05,0x0c,0x0a,0x23,0x02,0x0a,0x24,0x02,0x95,0x02,0x81,0x02,
        0x95,0x05,0x81,0x01,
        0x05,0x01,0x09,0x01,0xa1,0x00,
        0x09,0x30,0x09,0x31,0x15,0x81,0x25,0x7f,0x75,0x08,0x95,0x02,0x81,0x02,0xc0,
        0x05,0x09,0x09,0x02,0x15,0x81,0x25,0x7f,0x75,0x08,0x95,0x01,0x81,0x02,0xc0,
    ])

    private static let mediaDescriptor = Data([
        0x05,0x0c,0x09,0x01,0xa1,0x01,
        0x19,0xb3,0x19,0xb1,0x19,0xcd,0x19,0xb5,0x19,0xb6,0x15,0x81,0x25,0x7f,
        0x75,0x05,0x95,0x05,0x81,0x02,0x75,0x03,0x95,0x01,0x81,0x01,0xc0,
    ])

    private static let telephonyDescriptor = Data([
        0x05,0x0b,0x09,0x02,0xa1,0x01,
        0x09,0x20,0x09,0x4d,0x09,0x24,0x09,0x4b,0x15,0x81,0x25,0x7f,
        0x75,0x04,0x95,0x04,0x81,0x02,0x75,0x04,0x95,0x01,0x81,0x01,0xc0,
    ])
}
