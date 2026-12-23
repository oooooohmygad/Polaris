import Foundation

// MARK: - 蚂蚁充电机云端 9 级授权（逆向实锤自官方 uni-app 小程序包 out_charger/）
//
// 官方「一键获取9级权限」完整链路：
//   1. BLE 读 dtuId2：func 04，线上 reg 字节 00 12（寄存器值 0x1200），dtuId2 读 18 字节 / dtuId3 读 20 字节，
//      应答 func 14。payload = [2B 随机码][16B ASCII 唯一码]（dtuId3 尾部多 2B 加密方式）。
//      官方 De() 把字节转「大写 hex、空格分隔后去空格」，即 randomCode/pwdType = "6156" 这类字符串。
//   2. POST https://api.antbms.com/admin-api/business/dtuControl/randomAuth9
//      头：Tenant-Id: 000000 · Authorization: Bearer <accessToken> · application/json
//      体：{randomCode, uniCode, chipId, pwdType, loginId, source:"ios_app", level:9}
//      （主路径 uniCode = dtuId2 唯一码，chipId 不传；备用链路 /business/risk/autoAuth 为
//       DES-ECB(key="gW#8#6I2") 加密体 + 头 k="aW7#uS7]"，暂未接入）
//   3. 应答信封 {code, data:{errCode, errMsg, auth9Code}}；errCode=0 成功，
//      auth9Code = 点分十进制 12 字节字符串（如 "18.52.7.33.0.0.0.0.0.0.0.1"）。
//      服务端 failStage：验证客户关系 → 客户与设备绑定关系验证失败 → 授权码获取失败 → 执行授权指令失败。
//      ⚠️ 设备必须绑定在登录账号下（possess/share/child），否则云端拒绝。
//   4. BLE 写 func 23 reg(76 01) DATA = 12 字节原值 → 应答 func 43（9级权限校验）。
//      权限有时效，续期 = func 23 reg(01 82)，同样走云端拿码（暂未接入）。
//
// 登录（小程序 pages_WifiPage/login 实测参数）：
//   POST {base}/system/auth/send-sms-code {mobile, captchaVerification, scene:21}
//   POST {base}/system/auth/sms-login {mobile, code} → data{userId, accessToken}
//   ⚠️ 发码接口官方带滑块验证码（captchaVerification），此处传空串；
//      若服务端强制校验滑块会返回错误 → 走手动粘贴 accessToken 兜底（抓包小程序请求可取到）。

/// 蚂蚁 antbms.com 账号（token 本地持久化）
struct AntBMSAccount: Codable, Equatable {
    var accessToken: String
    var userId: String
}

@MainActor
final class AntBMSAccountStore: ObservableObject {
    static let shared = AntBMSAccountStore()
    private static let storageKey = "polaris.antbms.account"

    @Published var account: AntBMSAccount? {
        didSet { persist() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(AntBMSAccount.self, from: data) {
            account = saved
        }
    }

    var isLoggedIn: Bool { !(account?.accessToken.isEmpty ?? true) }

    func save(userId: String, token: String) {
        account = AntBMSAccount(accessToken: token, userId: userId)
    }

    /// 手动贴 token：保留原 userId（没有就空）
    func save(token: String) {
        account = AntBMSAccount(accessToken: token, userId: account?.userId ?? "")
    }

    func logout() { account = nil }

    private func persist() {
        if let account, let data = try? JSONEncoder().encode(account) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.storageKey)
        }
    }
}

enum AntChargerCloudAuthError: LocalizedError {
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .badResponse(let message): return message
        }
    }
}

enum AntChargerCloudAuth {
    /// 官方 prod baseUrl（app-service.js envConfigs.prod.protocol.apiUrl 同源）
    private static let baseURL = "https://api.antbms.com/admin-api"
    /// 官方 request.js 固定租户头
    private static let tenantID = "000000"

    // MARK: - 通用 POST（{code, data, msg} 信封）

    private static func post(_ path: String, body: [String: Any],
                             token: String?) async throws -> [String: Any] {
        guard let url = URL(string: baseURL + path) else {
            throw AntChargerCloudAuthError.badResponse("URL 无效")
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(tenantID, forHTTPHeaderField: "Tenant-Id")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw AntChargerCloudAuthError.badResponse("响应非 JSON（HTTP \(status)）")
        }
        return json
    }

    // MARK: - 登录

    /// 发送短信验证码（scene 21；滑块验证码字段官方有，这里传空串，服务端若强校验会报错）
    static func sendSmsCode(mobile: String) async throws {
        let json = try await post(
            "/system/auth/send-sms-code",
            body: ["mobile": mobile, "captchaVerification": "", "scene": 21],
            token: nil
        )
        if let code = json["code"] as? Int, code != 0 {
            throw AntChargerCloudAuthError.badResponse(
                json["msg"] as? String ?? "发送验证码失败（code \(code)，官方发码带滑块校验，可改用手动贴 token）")
        }
    }

    /// 短信验证码登录 → accessToken
    static func smsLogin(mobile: String, code: String) async throws -> AntBMSAccount {
        let json = try await post("/system/auth/sms-login", body: ["mobile": mobile, "code": code], token: nil)
        guard let envelopeCode = json["code"] as? Int, envelopeCode == 0,
              let data = json["data"] as? [String: Any] else {
            throw AntChargerCloudAuthError.badResponse(json["msg"] as? String ?? "登录失败")
        }
        guard let token = data["accessToken"] as? String, !token.isEmpty else {
            throw AntChargerCloudAuthError.badResponse("登录响应缺少 accessToken")
        }
        let userId: String
        if let number = data["userId"] as? Int64 {
            userId = String(number)
        } else if let text = data["userId"] as? String {
            userId = text
        } else {
            userId = ""
        }
        return AntBMSAccount(accessToken: token, userId: userId)
    }

    // MARK: - 9 级授权码

    /// 拉取 9 级授权码，返回 12 字节原值（直接写入 func 23 reg 7601）。
    /// - Parameters:
    ///   - uniqueCode: BMS 唯一码（dtuId2 读出的 16 字符 ASCII）
    ///   - randomCode: 随机码（2 字节大写 hex）
    ///   - pwdType: 加密方式（dtuId3 尾 2 字节大写 hex，可空）
    static func fetchAuth9Code(uniqueCode: String, randomCode: String?,
                               pwdType: String?, account: AntBMSAccount) async throws -> [UInt8] {
        var body: [String: Any] = [
            "uniCode": uniqueCode,
            "loginId": Int64(account.userId) ?? account.userId,
            "source": "ios_app",
            "level": 9,
        ]
        if let randomCode, !randomCode.isEmpty { body["randomCode"] = randomCode }
        if let pwdType, !pwdType.isEmpty { body["pwdType"] = pwdType }

        let json = try await post("/business/dtuControl/randomAuth9", body: body, token: account.accessToken)
        guard let data = json["data"] as? [String: Any] else {
            throw AntChargerCloudAuthError.badResponse(
                json["msg"] as? String ?? "响应缺少 data（未登录 / 设备未绑定该账号）")
        }
        if let errCode = data["errCode"] as? Int, errCode != 0 {
            throw AntChargerCloudAuthError.badResponse(
                data["errMsg"] as? String ?? "服务端拒绝（errCode \(errCode)，检查设备是否绑定在当前账号下）")
        }
        let codeText = (data["auth9Code"] as? String)
            ?? ((data["data"] as? [String: Any])?["auth9Code"] as? String)
        guard let codeText, !codeText.isEmpty else {
            throw AntChargerCloudAuthError.badResponse("响应缺少 auth9Code")
        }
        guard let bytes = ChargerProtocol.authCodeBytes(from: codeText), bytes.count == 12 else {
            throw AntChargerCloudAuthError.badResponse("授权码格式异常：\(codeText)")
        }
        return bytes
    }
}
