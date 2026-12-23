import Foundation

enum ZeehoError: LocalizedError {
    case network(String)
    case decoding(String)
    case server(code: String, message: String)
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .network(let message), .decoding(let message):
            return message
        case .server(_, let message):
            return message
        case .unauthorized:
            return "登录已过期，请重新登录"
        }
    }
}

final class ZeehoClient {
    static let shared = ZeehoClient()
    static let host = "https://tapi.zeehoev.com"

    private let session: URLSession
    private let store: KeychainStore

    init(session: URLSession = .shared, store: KeychainStore = .shared) {
        self.session = session
        self.store = store
        if let token = store.value(for: .token), !token.isEmpty {
            UserDefaults(suiteName: WidgetSnapshot.suiteName)?.set(token, forKey: "sessionToken")
        }
        if let uid = store.value(for: .userId), !uid.isEmpty {
            UserDefaults(suiteName: WidgetSnapshot.suiteName)?.set(uid, forKey: "sessionUserId")
        }
        UserDefaults(suiteName: WidgetSnapshot.suiteName)?.synchronize()
    }

    var token: String? {
        get {
            if let value = store.value(for: .token), !value.isEmpty { return value }
            return UserDefaults(suiteName: WidgetSnapshot.suiteName)?.string(forKey: "sessionToken")
        }
        set {
            store.set(newValue, for: .token)
            let defaults = UserDefaults(suiteName: WidgetSnapshot.suiteName)
            if let newValue, !newValue.isEmpty {
                defaults?.set(newValue, forKey: "sessionToken")
            } else {
                defaults?.removeObject(forKey: "sessionToken")
            }
            defaults?.synchronize()
        }
    }

    var userId: String? {
        get {
            if let value = store.value(for: .userId), !value.isEmpty { return value }
            return UserDefaults(suiteName: WidgetSnapshot.suiteName)?.string(forKey: "sessionUserId")
        }
        set {
            store.set(newValue, for: .userId)
            let defaults = UserDefaults(suiteName: WidgetSnapshot.suiteName)
            if let newValue, !newValue.isEmpty {
                defaults?.set(newValue, forKey: "sessionUserId")
            } else {
                defaults?.removeObject(forKey: "sessionUserId")
            }
            defaults?.synchronize()
        }
    }

    /// 登录返回的 refresh_token：access_token 服务端过期（实测 10 天）后用它续期，
    /// 有它 401 时才能自动恢复登录态，否则只能踢回登录页
    var refreshToken: String? {
        get {
            let value = store.value(for: .refreshToken)
            return (value?.isEmpty == false) ? value : nil
        }
        set { store.set(newValue, for: .refreshToken) }
    }

    /// access_token 过期时刻（epoch 秒）。登录响应 expires_in=863999（约 10 天）
    var tokenExpiresAt: TimeInterval {
        get {
            let text = store.value(for: .tokenExpiresAt) ?? ""
            return TimeInterval(text) ?? 0
        }
        set { store.set(newValue > 0 ? String(Int(newValue)) : nil, for: .tokenExpiresAt) }
    }

    var isLoggedIn: Bool {
        !(token ?? "").isEmpty
    }

    func clearSession() {
        token = nil
        userId = nil
        refreshToken = nil
        tokenExpiresAt = 0
    }

    // MARK: - Token 续期

    /// 正在进行的刷新：并发多个 401 只发一次刷新请求，其余等同一个结果
    private var refreshTask: Task<Bool, Never>?

    /// 用 refresh_token 换新 access_token。
    /// 端点与参数来自青龙脚本 ZEEHO_极核.py 的成熟实现（GET user/access_token_v2，
    /// grant_type=refresh_token&password=<refresh_token>，Basic 鉴权）。
    /// 2026-12-03 直连实测返回 31000「非法的请求」，成功路径未验证；
    /// 失败时调用方保持原有清会话行为，不影响现状。
    func refreshAccessToken() async -> Bool {
        if let running = refreshTask { return await running.value }
        let task = Task { [weak self] () -> Bool in
            guard let self, let refresh = self.refreshToken, !refresh.isEmpty else { return false }
            let query = [
                "grant_type": "refresh_token",
                "username": "",
                "password": refresh,
                "sign": "",
            ]
            // isLogin=true 走 Basic 鉴权；该请求自身若 401 不会再触发刷新（send 里按 isLogin 区分）
            guard let response = try? await self.send(
                "GET",
                "/v1.0/mine/cfmotoservermine/user/access_token_v2",
                query: query,
                body: nil,
                isLogin: true,
                dropsSession: false
            ) else { return false }
            let code = Self.codeString(response["code"])
            guard code.isEmpty || code == "10000" else { return false }
            guard let access = Self.accessTokenString(response["data"]) else { return false }

            self.token = access
            if let info = response["data"] as? [String: Any] {
                if let newRefresh = Self.refreshTokenString(from: info) {
                    self.refreshToken = newRefresh
                }
                if let expiresIn = Self.expiresInSecond(from: info) {
                    self.tokenExpiresAt = Date().timeIntervalSince1970 + expiresIn
                }
            }
            let defaults = UserDefaults(suiteName: WidgetSnapshot.suiteName)
            defaults?.set(access, forKey: "sessionToken")
            defaults?.synchronize()
            return true
        }
        refreshTask = task
        let ok = await task.value
        refreshTask = nil
        return ok
    }

    private static func accessTokenString(_ data: Any?) -> String? {
        guard let map = data as? [String: Any] else { return nil }
        let sources: [[String: Any]] = {
            if let info = map["tokenInfo"] as? [String: Any] { return [info, map] }
            return [map]
        }()
        for dict in sources {
            for key in ["access_token", "accessToken", "token"] {
                if let value = dict[key] as? String, !value.isEmpty { return value }
            }
        }
        return nil
    }

    private static func refreshTokenString(from data: Any?) -> String? {
        guard let map = data as? [String: Any] else { return nil }
        let info = (map["tokenInfo"] as? [String: Any]) ?? map
        for key in ["refresh_token", "refreshToken"] {
            if let value = info[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    private static func expiresInSecond(from data: Any?) -> TimeInterval? {
        guard let map = data as? [String: Any] else { return nil }
        let info = (map["tokenInfo"] as? [String: Any]) ?? map
        let raw = info["expires_in"] ?? info["expiresIn"]
        if let number = raw as? NSNumber { return number.doubleValue }
        if let text = raw as? String { return Double(text) }
        return nil
    }

    // MARK: - Verbs

    func get(_ path: String, query: [String: String] = [:], fresh: Bool = false) async throws -> [String: Any] {
        try await send("GET", path, query: query, body: nil, isLogin: false, fresh: fresh)
    }

    func post(_ path: String, body: [String: Any]? = nil, query: [String: String] = [:]) async throws -> [String: Any] {
        try await send("POST", path, query: query, body: body ?? [:], isLogin: false)
    }

    func put(_ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        try await send("PUT", path, query: [:], body: body, isLogin: false)
    }

    /// query 走参数通道才会参与签名；把查询串拼在 path 里签名会按空算，服务端校验必挂
    func delete(_ path: String, query: [String: String] = [:]) async throws -> [String: Any] {
        try await send("DELETE", path, query: query, body: nil, isLogin: false)
    }

    /// multipart 按字段顺序交错上传（仪表壁纸 save 接口依赖顺序）
    func postMultipartOrdered(
        path: String,
        parts: [MultipartPart],
        allowAuthRetry: Bool = true
    ) async throws -> [String: Any] {
        let (url, queryString) = Self.makeURL(path: path, query: [:])
        // multipart 签名不带 body 原文
        let sign = ZeehoSigner.sign(query: queryString, bodyJSON: "")
        let boundary = "----Zeeho\(Int(Date().timeIntervalSince1970 * 1000))"

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN", forHTTPHeaderField: "Accept-Language")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "interfaceversion")
        request.setValue(sign.sign, forHTTPHeaderField: "Cfmoto-X-Sign")
        request.setValue(sign.appParam, forHTTPHeaderField: "Cfmoto-X-Param")
        request.setValue("0", forHTTPHeaderField: "Cfmoto-X-Sign-Type")
        request.setValue(sign.sign, forHTTPHeaderField: "signature")
        request.setValue(ZeehoSigner.appId, forHTTPHeaderField: "appid")
        request.setValue(sign.timestamp, forHTTPHeaderField: "timestamp")
        request.setValue(sign.nonce, forHTTPHeaderField: "nonce")
        request.setValue(ZeehoSigner.appInfoHeader(), forHTTPHeaderField: "x-app-info")
        request.setValue(ZeehoSigner.userAgent, forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let userId, !userId.isEmpty {
            request.setValue(userId, forHTTPHeaderField: "user_id")
        }
        request.httpBody = Self.buildMultipartBody(boundary: boundary, parts: parts)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if error is CancellationError { throw error }
            if let urlError = error as? URLError, urlError.code == .cancelled { throw CancellationError() }
            throw ZeehoError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ZeehoError.decoding("无响应")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            throw ZeehoError.decoding("响应解析失败 (\(http.statusCode))")
        }
        let code = Self.codeString(dict["code"])
        if code == "401" {
            // 与 send 同策略：续期成功就整单重试一次（multipart 重新序列化 body）
            if allowAuthRetry, await refreshAccessToken() {
                return try await postMultipartOrdered(path: path, parts: parts, allowAuthRetry: false)
            }
            clearSession()
            throw ZeehoError.unauthorized
        }
        if http.statusCode >= 400 {
            throw ZeehoError.server(
                code: code,
                message: Self.errorText(dict) ?? "请求失败 (\(http.statusCode))"
            )
        }
        return dict
    }

    enum MultipartPart {
        case field(name: String, value: String)
        case file(name: String, filename: String, mime: String, data: Data)
    }

    private static func buildMultipartBody(boundary: String, parts: [MultipartPart]) -> Data {
        var body = Data()
        let crlf = "\r\n"
        for part in parts {
            body.append("--\(boundary)\(crlf)".data(using: .utf8)!)
            switch part {
            case .field(let name, let value):
                body.append("Content-Disposition: form-data; name=\"\(name)\"\(crlf)\(crlf)".data(using: .utf8)!)
                body.append(value.data(using: .utf8)!)
                body.append(crlf.data(using: .utf8)!)
            case .file(let name, let filename, let mime, let data):
                body.append(
                    "Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\(crlf)".data(using: .utf8)!
                )
                body.append("Content-Type: \(mime)\(crlf)\(crlf)".data(using: .utf8)!)
                body.append(data)
                body.append(crlf.data(using: .utf8)!)
            }
        }
        body.append("--\(boundary)--\(crlf)".data(using: .utf8)!)
        return body
    }

    func login(phone: String, code: String) async throws -> [String: Any] {
        let body: [String: Any] = [
            "authCode": code,
            "phone": phone,
            "city": "330100",
            "latitude": "30.274100",
            "longitude": "120.155100",
            "province": "",
            "referralCode": "",
        ]
        return try await send(
            "POST",
            "/v1.0/mine/cfmotoservermine/user/loginByPhone",
            query: [:],
            body: body,
            isLogin: true
        )
    }

    /// 发送短信验证码
    func requestAuthCode(phone: String) async throws -> [String: Any] {
        try await get("/v1.0/mine/cfmotoservermine/authCode/\(phone)")
    }

    // MARK: - Transport

    private func send(
        _ method: String,
        _ path: String,
        query: [String: String],
        body: [String: Any]?,
        isLogin: Bool,
        allowAuthRetry: Bool = true,
        fresh: Bool = false,
        dropsSession: Bool = true
    ) async throws -> [String: Any] {
        let (url, queryString) = Self.makeURL(path: path, query: query)

        var bodyString = ""
        if (method == "POST" || method == "PUT"), let body {
            let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            bodyString = String(data: data, encoding: .utf8) ?? "{}"
        }

        // 签名与发送必须使用同一串 body；430/429 重试时在闭包内换新 nonce/timestamp 重签
        func makeRequest() -> URLRequest {
            let sign = ZeehoSigner.sign(query: queryString, bodyJSON: bodyString)
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 15
            if fresh && method == "GET" {
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            } else if method == "GET" {
                request.cachePolicy = .reloadIgnoringLocalCacheData
            }
            request.setValue("*/*", forHTTPHeaderField: "Accept")
            request.setValue("zh-CN", forHTTPHeaderField: "Accept-Language")
            request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.setValue("2", forHTTPHeaderField: "interfaceversion")
            request.setValue(sign.sign, forHTTPHeaderField: "Cfmoto-X-Sign")
            request.setValue(sign.appParam, forHTTPHeaderField: "Cfmoto-X-Param")
            request.setValue("0", forHTTPHeaderField: "Cfmoto-X-Sign-Type")
            request.setValue(sign.sign, forHTTPHeaderField: "signature")
            request.setValue(ZeehoSigner.appId, forHTTPHeaderField: "appid")
            request.setValue(sign.timestamp, forHTTPHeaderField: "timestamp")
            request.setValue(sign.nonce, forHTTPHeaderField: "nonce")
            request.setValue(ZeehoSigner.appInfoHeader(), forHTTPHeaderField: "x-app-info")
            request.setValue(ZeehoSigner.userAgent, forHTTPHeaderField: "User-Agent")

            if isLogin {
                request.setValue("Basic bWNrOjEyMzQ1Ng==", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } else {
                if let token, !token.isEmpty {
                    request.setValue("bearer \(token)", forHTTPHeaderField: "Authorization")
                }
                if let userId, !userId.isEmpty {
                    request.setValue(userId, forHTTPHeaderField: "user_id")
                }
            }

            if (method == "POST" || method == "PUT"), !bodyString.isEmpty {
                request.httpBody = Data(bodyString.utf8)
            }
            return request
        }

        let data: Data
        let response: URLResponse
        var attempt = 0
        var current = makeRequest()
        var result: (Data, URLResponse)?
        while true {
            do {
                result = try await session.data(for: current)
            } catch {
                // 上层切车/关页面会取消请求，原样抛出，避免被当成网络错误弹给用户
                if error is CancellationError { throw error }
                if let urlError = error as? URLError, urlError.code == .cancelled { throw CancellationError() }
                throw ZeehoError.network(error.localizedDescription)
            }
            let status = (result?.1 as? HTTPURLResponse)?.statusCode ?? 0
            if (status == 430 || status == 429), attempt == 0 {
                attempt += 1
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { throw CancellationError() }
                current = makeRequest()
                continue
            }
            break
        }
        guard let ok = result else { throw ZeehoError.network("无结果") }
        data = ok.0
        response = ok.1

        guard let http = response as? HTTPURLResponse else {
            throw ZeehoError.decoding("无响应")
        }

        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            throw ZeehoError.decoding("响应解析失败 (\(http.statusCode))")
        }

        let code = Self.codeString(dict["code"])
        if code == "401" {
            // access_token 服务端过期：先续期再重试一次；刷新请求自身失败绝不能清会话
            if !isLogin, allowAuthRetry, await refreshAccessToken() {
                return try await send(
                    method, path, query: query, body: body,
                    isLogin: isLogin, allowAuthRetry: false, fresh: fresh, dropsSession: dropsSession
                )
            }
            if dropsSession { clearSession() }
            throw ZeehoError.unauthorized
        }
        if http.statusCode >= 400 {
            throw ZeehoError.server(
                code: code,
                message: Self.errorText(dict) ?? "请求失败 (\(http.statusCode))"
            )
        }
        return dict
    }

    /// query 值编码白名单：RFC 3986 非保留字符 + 冒号原样（避免日期 `.` 被编成 `%2E` 触发 430）
    private static let queryAllowed = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._~:"))

    private static func makeURL(path: String, query: [String: String]) -> (URL, String) {
        var components = URLComponents(string: host + path)!
        guard !query.isEmpty else {
            return (components.url!, "")
        }
        let queryString = query.keys.sorted().map { key -> String in
            let value = query[key] ?? ""
            let encoded = value.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        components.percentEncodedQuery = queryString
        return (components.url!, queryString)
    }

    static func codeString(_ raw: Any?) -> String {
        if let string = raw as? String { return string }
        if let number = raw as? NSNumber { return number.stringValue }
        return ""
    }

    /// 错误码 -> 用户可读文案，返回 nil 表示沿用服务端原文
    static func errorText(_ response: [String: Any]) -> String? {
        switch codeString(response["code"]) {
        case "30121":
            return "请求校验未通过，请更新到最新版本后重试"
        case "40005":
            return "该手机号今日获取验证码过于频繁，请明天再试"
        case "3006CM0002001":
            return "手机号格式有误，请检查后重试"
        case "3006CM0002002":
            return "验证码有误或已过期，请重新获取"
        case "401":
            return "登录已过期，请重新登录"
        default:
            break
        }
        let message = (response["message"] as? String) ?? ""
        if message.isEmpty || message == "success" || message == "permit error" {
            return nil
        }
        return message
    }

    static func requireOK(_ response: [String: Any], fallback: String) throws {
        let code = codeString(response["code"])
        if code.isEmpty || code == "10000" || code == "0" { return }
        throw ZeehoError.server(
            code: code,
            message: errorText(response) ?? fallback
        )
    }
}
