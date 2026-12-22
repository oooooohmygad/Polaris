import CryptoKit
import Foundation

/// 极核接口签名
enum ZeehoSigner {
    static let appId = "S7qPWPU1"
    static let appSecret = "c5e0da7f4da28df805694ec3dd1fc6792e9df99d"

    struct Params {
        let sign: String
        let appParam: String
        let timestamp: String
        let nonce: String
    }

    static func sign(query: String = "", bodyJSON: String = "") -> Params {
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let nonce = timestamp + randomAlphanumeric(16)
        let appParam = "appId=\(appId)&nonce=\(nonce)&timestamp=\(timestamp)"
        let raw = query + bodyJSON + appParam + appSecret
        return Params(
            sign: digest(raw),
            appParam: appParam,
            timestamp: timestamp,
            nonce: nonce
        )
    }

    static func digest(_ raw: String) -> String {
        let sha = Insecure.SHA1.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return Insecure.MD5.hash(data: Data(sha.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func randomAlphanumeric(_ length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count, using: &rng)] })
    }

    static func uuid() -> String {
        UUID().uuidString.lowercased()
    }

    /// 统一 UA：官方形态 `ZEEHO/<版本> CFNetwork/<版本> Darwin/<版本>`。
    /// 不设置时 URLSession 默认带 `JiheDrive/<构建号> CFNetwork/...`，会把自家标识发给极核/高德；
    /// 形态必须保持官方（App 名/版本 + CFNetwork + Darwin），改脚本风格会被网关 30121 拒。
    /// CFNetwork/Darwin 版本号与当前测试机一致，官方 App 在同系统版本上发的一样。
    static let userAgent = "ZEEHO/2.6.15 CFNetwork/3896.200.61 Darwin/27.2.0"

    /// x-app-info 保持官方形态（unknown 占位 + 0*0 + 2.6.15）。改成脚本风格
    /// （随机真机型号 + 3.0.5）会让骑行/轨迹端点全 30121——网关对敏感端点校验官方 UA 形态。
    static func appInfoHeader() -> String {
        "MOBILE|unknown|0|ZEEHO_APP|2.6.15|unknown|unknown|0*0|\(uuid())|unknown|unknown"
    }
}
