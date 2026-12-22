import Foundation
import CoreImage
import NetworkExtension
import UIKit
import SwiftUI

/// 极核记录仪（实验）：WiFi 直连 Novatek 方案设备（192.168.1.254 / 192.168.169.1）。
/// HTTP CGI 控制协议 + RTSP 实时画面（拉流前先发 cmd=2015 开直播流）。

/// 异步互斥闸（仅在主线程使用，无锁）：enter 排队，leave 放行下一个。
final class CGIRequestGate {
    private var occupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !occupied {
            occupied = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func leave() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            occupied = false
        }
    }
}

@MainActor
final class DashcamStore: ObservableObject {

    static let shared = DashcamStore()

    enum Phase: Equatable {
        case idle
        case probing
        case connected
        case failed(String)
    }

    /// 一键连接面板（DJI 式底部弹层）的阶段：驱动进度条与状态文案
    enum ConnectStage: Equatable {
        case applyingWiFi(String)   // 申请加入热点（等系统「加入网络」弹窗）
        case waitingNetwork         // 热点配置已通过，等 DHCP 就绪
        case probing                // 探测记录仪
        case success                // 连上（短暂展示后自动收起）
        case failed(String)         // 失败（展示原因 + 关闭按钮）
    }

    // 连接状态
    @Published private(set) var phase: Phase = .idle
    /// 非 nil 时详情页弹出连接面板
    @Published private(set) var connectStage: ConnectStage?

    /// 连接面板点「关闭」/自动收起
    func dismissConnectSheet() {
        connectStage = nil
    }

    /// 一键连接流程代次：切换设备/中止时 +1，旧流程在每个检查点自行退出，
    /// 避免「切换设备」后旧流程还在后台推进、又把连接面板弹回来
    private var joinGeneration = 0

    /// 中止当前一键连接流程（连接面板点「切换设备」时）：旧流程停步，面板立刻收起
    func abortConnectFlow() {
        joinGeneration += 1
        connectStage = nil
    }
    @Published private(set) var host: String = ""
    /// Ly 方案（192.168.1.254）/ Qz 方案（192.168.169.1）
    @Published private(set) var scheme: String = ""

    // 状态轮询结果
    @Published private(set) var battery: Int?
    @Published private(set) var recording = false
    @Published private(set) var recordSeconds: Int?
    @Published private(set) var cardStatus: String?
    @Published private(set) var firmware: String?
    @Published private(set) var ssid: String?
    @Published private(set) var sdFreeText: String?

    // 实时画面
    @Published private(set) var liveActive = false
    @Published private(set) var liveFPS: Double = 0
    let decoder = DashcamLiveDecoder()

    @Published private(set) var logs: [String] = []

    /// Ly 方案默认，Qz 方案备选
    private let candidateHosts = ["192.168.1.254", "192.168.169.1"]
    private var heartbeatTimer: Timer?
    private var pollTimer: Timer?
    private var fpsTimer: Timer?
    private var rtspClient: DashcamRTSPClient?
    /// CGI 串行闸：Novatek 方案 HTTP 服务一次只处理一个请求，
    /// 心跳/轮询/拉流并发发命令会互相超时（之前状态瓦片全 "--"、2015 返回 -1 的主因）。
    private let cgiGate = CGIRequestGate()
    /// 设备模式切换序列闸：页面生命周期（onDisappear 停流）与新页面的进回放/进设置
    /// 序列是两个并发 Task，命令级交错会把设备模式切乱（如 playback enter 之后
    /// 才收到 exitrecorder）。序列闸保证「一次完整切换」原子化。
    private let modeGate = CGIRequestGate()
    /// 文件会话持有计数（文件页/播放器页各自成对 +1/-1）：>0 时暂停状态轮询，
    /// 避免轮询命令与长时间文件下载在设备 HTTP 单连接服务上互相干扰。
    private var fileSessionDepth = 0

    /// 进入/退出文件会话（文件页与三个播放器各自成对调用）
    func setFileSession(_ active: Bool) {
        fileSessionDepth = max(0, fileSessionDepth + (active ? 1 : -1))
    }

    /// 整段原子执行一次设备模式切换序列。
    /// body 搬进非结构化 Task 执行：页面 .task 被取消（推走/返回）时 URLSession 会在
    /// 已取消 Task 里秒抛「已取消」，exit 命令全发不出去，设备就卡在回放/设置模式
    /// （通信日志里一串「已取消」的根因）。非结构化 Task 不继承取消，序列完整落地。
    private func runTransition(_ body: @escaping () async -> Void) async {
        await modeGate.enter()
        defer { modeGate.leave() }
        await Task { await body() }.value
    }

    // MARK: - 一键连接（NEHotspotConfiguration）

    private static let ssidKey = "dashcam.wifi.ssid"
    private static let passKey = "dashcam.wifi.password"

    /// 上次成功使用的热点信息（下次一键连接预填）
    var savedSSID: String { UserDefaults.standard.string(forKey: Self.ssidKey) ?? "" }
    var savedPassword: String { UserDefaults.standard.string(forKey: Self.passKey) ?? "" }

    private func saveWiFi(ssid: String, password: String) {
        UserDefaults.standard.set(ssid, forKey: Self.ssidKey)
        UserDefaults.standard.set(password, forKey: Self.passKey)
    }

    /// 创建热点配置拉起系统确认框；成功后稍等网络就绪再自动探测。
    /// 查已配置 SSID 列表：API 名是 getConfiguredSSIDs（返回 [String]），不存在 getConfigurations（b470/471 编译失败实锤，Apple 文档实锤）。
    private func hotspotConfiguredSSIDs() async -> [String] {
        await withCheckedContinuation { continuation in
            NEHotspotConfigurationManager.shared.getConfiguredSSIDs { ssids in
                continuation.resume(returning: ssids)
            }
        }
    }

    /// 返回 nil = 已连接成功（或确认框通过后探测通过）；返回字符串 = 失败原因。
    func joinWiFi(ssid: String, password: String) async -> String? {
        let cleanSSID = ssid.trimmingCharacters(in: .whitespaces)
        let cleanPass = password.trimmingCharacters(in: .whitespaces)
        guard !cleanSSID.isEmpty else { return "请先填写记录仪热点名称（可扫码自动回填）" }
        guard !cleanPass.isEmpty else { return "请填写热点密码（一般印在机器贴纸上）" }
        saveWiFi(ssid: cleanSSID, password: cleanPass)
        appendLog("一键连接：申请加入 \(cleanSSID)…")
        let generation = joinGeneration
        // NEHotspotConfigurationManager 的「internal error.」（NEHotspotConfigurationError code=8）已确认成因：
        // ① Apple DTS 官方帖（forums 819133，2026-03 更新）：装机签名缺
        //    com.apple.developer.networking.HotspotConfiguration entitlement → 每次秒回 internal、
        //    从不弹系统确认框。entitlements 文件里声明不够，重签用的描述文件必须带 Hotspot capability。
        // ② 系统里已有同名 SSID 的旧配置：removeConfiguration 无回调、异步落盘，
        //    没删干净就 apply 会撞配置 → internal；
        // ③ 系统设置里手动加入过这个网络（已知网络冲突），apply 连续 internal ——
        //    下方「本机已在同网段就跳过申请直接探测」专门绕开这条路；
        // ④ 系统残留 bug：重启手机就恢复（Quinn：这类属于系统 bug，要报 FB）。
        // ⑤ 另注意 getConfiguredSSIDs 只列【本 App】创建的配置，查不到系统手动加入的网络。
        let existing = await hotspotConfiguredSSIDs()
        guard generation == joinGeneration else { return nil }
        if existing.contains(where: { $0 == cleanSSID }) {
            appendLog("本 App 配置列表里已有 \(cleanSSID)，先删除再申请（删配置异步落盘，等 1.5s）…")
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: cleanSSID)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        } else {
            appendLog("本 App 配置列表里没有 \(cleanSSID)（共 \(existing.count) 条；不含系统手动加入的网络）")
        }
        guard generation == joinGeneration else { return nil }
        // 手机已在记录仪网段（比如刚在系统设置里手动连过）：直接探测，探到就收工，
        // 不再跟 NEHotspotConfiguration 的已知网络冲突搏斗；探不到才走申请流程。
        if let subnetCandidate = candidateHosts.first(where: { Self.isOnSubnet(of: $0) }) {
            appendLog("本机已在 \(subnetCandidate) 同网段，跳过热点申请直接探测…")
            connectStage = .probing
            if let host = await probeCandidates(detailed: true) {
                guard generation == joinGeneration else { return nil }
                completeConnect(host, viaJoin: true)
                return nil
            }
            guard generation == joinGeneration else { return nil }
            connectStage = .applyingWiFi(cleanSSID)
            appendLog("同网段但探测不到记录仪（多半没开机或本地网络权限被拒），继续走热点申请…")
        }
        guard generation == joinGeneration else { return nil }
        connectStage = .applyingWiFi(cleanSSID)
        let configuration = NEHotspotConfiguration(ssid: cleanSSID, passphrase: cleanPass, isWEP: false)
        var lastError: String? = nil
        var joined = false
        let backoffs: [UInt64] = [0, 1_000_000_000, 2_000_000_000, 3_000_000_000]
        for attempt in 1...4 {
            guard generation == joinGeneration else { return nil }
            if backoffs[attempt - 1] > 0 {
                // 重试前再删一次同名配置：internal error 往往是删配置还没落盘
                NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: cleanSSID)
                try? await Task.sleep(nanoseconds: backoffs[attempt - 1])
            }
            let result: (message: String, userDenied: Bool)? = await withCheckedContinuation { (continuation: CheckedContinuation<(message: String, userDenied: Bool)?, Never>) in
                NEHotspotConfigurationManager.shared.apply(configuration) { error in
                    // 报错打到 code 级别：code=8 internal 秒回 → 优先怀疑签名缺 Hotspot entitlement；
                    // code=7 是用户在系统弹窗点了「取消」（NEHotspotConfigurationErrorUserDenied），
                    // 不是故障，不能当失败重试（否则反复弹系统弹窗）。
                    // 底层错误（NSUnderlyingErrorKey）一并打出，方便对照系统日志。
                    if let nsError = error as NSError? {
                        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)
                            .map { "，底层 \($0.domain) code=\($0.code)" } ?? ""
                        let message = "code=\(nsError.code)（\(nsError.localizedDescription)）\(underlying)"
                        continuation.resume(returning: (message, nsError.code == 7))
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let failure = result {
                if failure.userDenied {
                    lastError = failure.message
                    appendLog("一键连接：用户在系统弹窗点了「取消」，停止重试")
                    guard generation == joinGeneration else { return nil }
                    let message = "已取消加入热点。想连接时点「连接记录仪」重试，或点「切换设备」重新输入。"
                    connectStage = .failed(message)
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    return message
                }
                lastError = failure.message
                appendLog("一键连接：第 \(attempt) 次申请失败（\(failure.message)）\(attempt < 4 ? "，稍候重试…" : "")")
            } else {
                joined = true
                lastError = nil
                break
            }
        }
        guard generation == joinGeneration else { return nil }
        if !joined {
            // apply 失败 ≠ 密码错（密码错 apply 不会报错，是连上之后才失败）。
            // 等 2s 让网络栈稳定，打印当前 WiFi/网卡再探测，顺带看配置有没有真写进系统。
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard generation == joinGeneration else { return nil }
            await logNetworkContext()
            let stillListed = await hotspotConfiguredSSIDs()
                .contains(where: { $0 == cleanSSID })
            appendLog("申请结束后本 App 配置列表\(stillListed ? "里仍有" : "里没有")\(cleanSSID)")
            appendLog("一键连接报错：\(lastError ?? "未知")。仍按「可能已连上」探测一次…")
            guard generation == joinGeneration else { return nil }
            connectStage = .probing
            if let host = await probeCandidates(detailed: true) {
                guard generation == joinGeneration else { return nil }
                completeConnect(host, viaJoin: true)
                return nil
            }
            guard generation == joinGeneration else { return nil }
            // code=8 internal 的两个主因（Apple DTS forums 819133）：签名缺 Hotspot entitlement / 系统残留。
            let joinError = """
            连续 4 次申请失败（\(lastError ?? "internal error")），且没探测到记录仪。按顺序排查：
            ① 判签名：每次点连接都【秒回失败且不弹】系统「加入网络」确认框 → 基本是装机重签没带上
               Hotspot Configuration 权限（entitlements 里有声明没用，重签的描述文件必须含该 capability）；
            ② 判系统：重启手机后再试一键连接，若重启后就能成功 → 是 iOS 系统残留 bug（各版本都有，
               27.x 也不例外），可报 FB；
            ③ 设置→WLAN→\(cleanSSID) 的ⓘ→「忽略此网络」，回 App 重试一键连接；
            ④ 手动连上 \(cleanSSID) 后回 App 直接点「连接」（已在同网段时会自动跳过热点申请）。
            """
            connectStage = .failed(joinError)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return joinError
        }
        // apply 无错≠网络已就绪：给 DHCP 一点时间，再走原有探测
        guard generation == joinGeneration else { return nil }
        appendLog("热点配置已通过，等待网络就绪…")
        connectStage = .waitingNetwork
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        guard generation == joinGeneration else { return nil }
        await logNetworkContext()
        guard generation == joinGeneration else { return nil }
        connectStage = .probing
        guard let host = await probeCandidates(detailed: true) else {
            guard generation == joinGeneration else { return nil }
            let message = "已尝试加入 \(cleanSSID)，但未探测到记录仪。请确认：① 密码正确 ② 记录仪已开机 ③ 设置→本地网络 已允许本 App"
            appendLog("一键连接：\(message)")
            connectStage = .failed(message)
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return message
        }
        guard generation == joinGeneration else { return nil }
        completeConnect(host, viaJoin: true)
        return nil
    }

    /// 探测命中后的收尾：记录 host/方案、起轮询；连接面板走完进「连接成功」并自动收起
    private func completeConnect(_ host: String, viaJoin: Bool) {
        self.host = host
        self.scheme = host == "192.168.1.254" ? "Ly" : "Qz"
        self.phase = .connected
        self.appendLog("\(viaJoin ? "一键连接" : "已连上")成功：\(host)（\(self.scheme) 方案）")
        self.startTimers()
        self.refreshStatus()
        if connectStage != nil {
            connectStage = .success
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if self.connectStage == .success { self.connectStage = nil }
            }
        }
    }

    /// 断开记录仪热点配置（回正常 WiFi 用）
    func forgetWiFi() {
        let ssid = savedSSID
        guard !ssid.isEmpty else { return }
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        appendLog("已移除热点配置 \(ssid)，可回正常网络")
    }

    // MARK: - 连接

    func connect() {
        guard phase != .probing else { return }
        phase = .probing
        appendLog("开始探测记录仪…")
        Task {
            await self.logNetworkContext()
            if let host = await self.probeCandidates(detailed: true) {
                self.host = host
                self.scheme = host == "192.168.1.254" ? "Ly" : "Qz"
                self.phase = .connected
                self.appendLog("已连上 \(host)（\(self.scheme) 方案）")
                self.startTimers()
                self.refreshStatus()
            } else {
                self.phase = .failed("未找到记录仪。请先在系统设置里连上记录仪的 WiFi（192.168.1.254 / 192.168.169.1 网段）。")
                self.appendLog("两个候选地址均无响应。若 WiFi 已连上，请检查 设置→隐私与安全性→本地网络 是否允许本 App")
            }
        }
    }

    /// 逐个候选地址发心跳，HTTP 200 即命中。
    /// detailed = true 时逐条记录探测耗时与具体失败原因（连接/一键连接后排查用）。
    private func probeCandidates(detailed: Bool) async -> String? {
        for candidate in candidateHosts {
            let started = Date()
            // 探测以 HTTP 200 为准：心跳响应体各固件字段不一，不依赖 XML 结构
            let (response, httpStatus) = await self.command(8888, host: candidate, detailed: detailed)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            // 家里路由器常在 192.168.1.254 回一个网页，HTTP 200 不能当记录仪
            if httpStatus == 200, Self.isDashcamCGI(response) {
                if detailed { appendLog("探测 \(candidate)：HTTP 200 ✓（\(elapsed)ms）") }
                return candidate
            }
            // Qz 兜底：Qz 固件对 8888 不按 Novatek XML 应答（2026-12-20 实测 HTTP 200/38 字节、
            // 无 Cmd/Status 标签，被旧判定误杀），改试只读的 /app/getdeviceattr：
            // HTTP 200 且应答是 JSON 即认定记录仪；路由器网页不是 JSON，不会误命中。
            if await probeQzJSON(candidate, detailed: detailed) {
                if detailed { appendLog("探测 \(candidate)：Qz /app JSON 命中 ✓") }
                return candidate
            }
            if detailed {
                appendLog("探测 \(candidate)：无有效响应（HTTP=\(httpStatus)，\(elapsed)ms）")
            }
        }
        return nil
    }

    /// Qz 探测兜底：GET /app/getdeviceattr（只读，探测阶段 self.host 还没定，所以用显式地址）。
    private func probeQzJSON(_ candidate: String, detailed: Bool) async -> Bool {
        guard let url = URL(string: "http://\(candidate)/app/getdeviceattr") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        await cgiGate.enter()
        defer { cgiGate.leave() }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            let object = try? JSONSerialization.jsonObject(with: data)
            let isJSON = object is [String: Any] || object is [Any]
            if detailed {
                appendLog("  Qz 兜底 /app/getdeviceattr：HTTP=\(status)，\(data.count) 字节，JSON=\(isJSON ? "是" : "否")")
            }
            return status == 200 && isJSON
        } catch {
            if detailed { appendLog("  Qz 兜底 /app/getdeviceattr：\(Self.describe(error))") }
            return false
        }
    }

    // MARK: - 网络诊断

    /// 记录当前 WiFi 名与本机各网卡 IPv4：
    /// 用于区分「热点没连上 / 手机仍走蜂窝 / WiFi 连上但被本地网络权限拦」三类问题。
    private func logNetworkContext() async {
        let ssid: String = await withCheckedContinuation { continuation in
            NEHotspotNetwork.fetchCurrent { network in
                continuation.resume(returning: network?.ssid ?? "")
            }
        }
        if ssid.isEmpty {
            appendLog("当前 WiFi：读不到（系统限制；一键连接建过配置才可读）")
        } else {
            appendLog("当前 WiFi：\(ssid)")
        }
        appendLog("本机网卡：\(Self.localIPv4Summary())")
    }

    /// 枚举本机 IPv4：en0=WiFi，pdp_ip=蜂窝，bridge=热点共享。
    /// 记录仪 WiFi 无互联网，若这里没有 en0 地址说明热点根本没连上。
    private static func localIPv4Summary() -> String {
        var lines: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return "获取失败" }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = pointer {
            pointer = entry.pointee.ifa_next
            let interface = entry.pointee
            guard let sockaddr = interface.ifa_addr, sockaddr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(sockaddr, socklen_t(sockaddr.pointee.sa_len),
                                     &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard result == 0 else { continue }
            let name = String(cString: interface.ifa_name)
            let ip = String(cString: host)
            if ip.hasPrefix("127.") { continue }
            let tag: String
            if name.hasPrefix("pdp_ip") || name.hasPrefix("ipsec") || name.hasPrefix("utun") {
                tag = "蜂窝"
            } else if name == "en0" {
                tag = "WiFi"
            } else if name.hasPrefix("bridge") {
                tag = "共享"
            } else {
                tag = "其他"
            }
            lines.append("\(name)(\(tag))=\(ip)")
        }
        return lines.isEmpty ? "无 IPv4 地址" : lines.joined(separator: "，")
    }

    /// 本机任一 WiFi 物理网卡（en*）是否与 candidate 同 /24 网段。
    /// 只看 en*：排除 pdp_ip/utun（蜂窝/VPN），真被该网段的 AP 关联时才为真。
    private static func isOnSubnet(of candidate: String) -> Bool {
        let octets = candidate.split(separator: ".")
        guard octets.count == 4 else { return false }
        let prefix = octets[0...2].joined(separator: ".") + "."
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = pointer {
            pointer = entry.pointee.ifa_next
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            guard let sockaddr = entry.pointee.ifa_addr,
                  sockaddr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sockaddr, socklen_t(sockaddr.pointee.sa_len),
                              &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            if String(cString: host).hasPrefix(prefix) { return true }
        }
        return false
    }

    /// URL 错误码转人话：区分超时/拒绝/无网络/找不到主机
    private static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .timedOut:
            return "超时（设备无响应：没开机、IP 不对，或本地网络权限被拒）"
        case .cannotConnectToHost:
            return "主机拒绝连接（端口未开/固件不是 Novatek CGI）"
        case .cannotFindHost, .dnsLookupFailed:
            return "找不到主机"
        case .notConnectedToInternet:
            return "无可用网络路由（WiFi 没连上，或系统把流量切到了蜂窝）"
        case .networkConnectionLost:
            return "连接中途断开"
        case .appTransportSecurityRequiresSecureConnection:
            return "系统策略拦截：\(urlError.localizedDescription)"
        default:
            return urlError.localizedDescription
        }
    }

    func disconnect() {
        stopLive()
        stopTimers()
        fileSessionDepth = 0
        phase = .idle
        battery = nil
        recording = false
        recordSeconds = nil
        cardStatus = nil
        firmware = nil
        ssid = nil
        sdFreeText = nil
        appendLog("已断开")
    }

    var isConnected: Bool { phase == .connected }

    private func startTimers() {
        stopTimers()
        // 心跳 cmd=8888：App 每 10 秒发一次，否则部分固件断连
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isConnected else { return }
                // Qz 固件对 8888 不按 Novatek XML 应答（38 字节无标签），拿它判生死会秒断线；
                // Qz 的保活由 pollTimer 每 5s 的 getparamvalue?param=rec 承担（官方 App 同款心跳）。
                if self.scheme == "Qz" { return }
                // Ly：文件会话期间同样让路（下载流别被心跳打断）
                guard self.fileSessionDepth == 0 else { return }
                let (response, httpStatus) = await self.command(8888)
                if httpStatus == 200, !Self.isDashcamCGI(response) {
                    self.appendLog("当前网络不是记录仪，取消已连接")
                    self.disconnect()
                }
            }
        }
        // 状态轮询：电量 8013 + 录像状态 3014
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isConnected else { return }
                self.refreshStatus()
            }
        }
    }

    private func stopTimers() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - 状态刷新

    func refreshStatus() {
        // 文件会话期间（文件列表/缩略图/回放下载）暂停轮询：
        // 设备 HTTP 服务单连接，轮询命令插进长下载里会把流打断
        guard fileSessionDepth == 0 else { return }
        Task {
            // 全部串行走 cgiGate：Novatek HTTP 服务单连接，之前 async let 并发会把设备打死
            if scheme == "Qz" {
                await refreshStatusQz()
                return
            }
            let (batteryRes, _) = await self.command(8013)
            if batteryRes.ok, let value = batteryRes.intValue(from: ["Battery", "Value", "Percent"]) {
                battery = value
            }
            let (recordRes, _) = await self.command(3014)
            recording = recordRes.recordingFlag
            if recordRes.ok, recordSeconds == nil || recording {
                let (duration, _) = await self.command(2016)
                if duration.ok, let seconds = duration.intValue(from: ["Time", "Value", "Duration"]) {
                    recordSeconds = seconds
                }
            }
            if firmware == nil {
                let (fw, _) = await self.command(3012)
                if fw.ok { firmware = fw.stringValue(from: ["Version", "Value"]) ?? fw.tagValue("Str") }
            }
            if ssid == nil {
                let (name, _) = await self.command(3029)
                if name.ok { ssid = name.stringValue(from: ["SSID", "Value", "Str"]) ?? name.tagValue("Str") }
            }
            if cardStatus == nil {
                let (card, _) = await self.command(3024)
                if card.ok {
                    cardStatus = card.stringValue(from: ["SD", "Value", "Status"]) ?? "正常"
                }
            }
            if sdFreeText == nil {
                let (space, _) = await self.command(3017)
                if space.ok, let text = space.stringValue(from: ["Free", "Value", "Space"]) {
                    sdFreeText = text
                }
            }
        }
    }

    // MARK: - 控制

    /// Qz 方案状态刷新：走 /app/* JSON 接口（Qz 固件对旧 CGI 命令一律不响应，
    /// 之前存储/版本/电量全 "--" 的根因）。官方 App 用 getparamvalue?param=rec
    /// 当心跳，这里轮询同一接口，录像状态顺带拿到。
    private func refreshStatusQz() async {
        // 录像状态（兼 4~5s 心跳）
        if let info = await jsonInfo("/app/getparamvalue?param=rec") {
            if let value = Self.firstInt(in: info, keys: ["rec", "value", "Value", "status", "Status"]) {
                recording = value == 1
            }
        }
        if recording || recordSeconds == nil {
            if let info = await jsonInfo("/app/getrecduration") {
                recordSeconds = Self.firstInt(in: info, keys: ["duration", "value", "Value", "Time"])
            }
        }
        if ssid == nil, let info = await jsonInfo("/app/getdeviceattr") {
            ssid = Self.firstString(in: info, keys: ["ssid", "SSID", "name", "model"])
        }
        if firmware == nil, let info = await jsonInfo("/app/getproductinfo") {
            firmware = Self.firstString(in: info, keys: ["version", "sw_version", "firmware", "product", "model", "name"])
        }
        if sdFreeText == nil, let info = await jsonInfo("/app/getsdinfo") {
            if let freeMB = Self.firstDouble(in: info, keys: ["free", "free_size", "available", "remain"]) {
                sdFreeText = freeMB >= 1024
                    ? String(format: "剩余 %.2f GB", freeMB / 1024)
                    : String(format: "剩余 %.0f MB", freeMB)
            }
        }
        // Qz 固件不报电量（官方 getBatteryState 为空实现），保持 "--"
    }

    /// GET /app/* JSON 并拆外层包装（{"result":0,"info":{...}} → info 字典）。
    /// 失败时把原始响应写日志，便于对照固件实际字段名。
    private func jsonInfo(_ path: String) async -> [String: Any]? {
        let (ok, text) = await rawGet(path)
        guard ok, let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            appendLog("GET \(path)：\(ok ? "响应非 JSON：\(text.prefix(120))" : text)")
            return nil
        }
        if let info = object["info"] as? [String: Any] { return info }
        return object
    }

    private static func firstInt(in info: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let value = info[key] as? Int { return value }
            if let number = info[key] as? NSNumber { return number.intValue }
            if let text = info[key] as? String, let value = Int(text.trimmingCharacters(in: .whitespaces)) { return value }
        }
        return nil
    }

    private static func firstDouble(in info: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = info[key] as? Double { return value }
            if let number = info[key] as? NSNumber { return number.doubleValue }
            if let text = info[key] as? String, let value = Double(text) { return value }
        }
        return nil
    }

    private static func firstString(in info: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let text = info[key] as? String, !text.isEmpty { return text }
            if let number = info[key] as? NSNumber { return number.stringValue }
        }
        return nil
    }

    /// 拍照（存记录仪 SD 卡）。Qz 走 /app/snapshot，Ly 走 CGI 1001
    func capture() {
        Task {
            var ok = false
            if scheme == "Qz" {
                (ok, _) = await rawGet("/app/snapshot")
            } else {
                let (res, _) = await command(1001)
                ok = res.ok
            }
            appendLog(ok ? "拍照成功" : "拍照失败")
        }
    }

    /// 录像开/关。Qz 走 setparamvalue?param=rec，Ly 走 CGI 2001
    func toggleRecord() {
        let target = recording ? 0 : 1
        Task {
            var ok = false
            if scheme == "Qz" {
                (ok, _) = await rawPost("/app/setparamvalue?param=rec&value=\(target)")
            } else {
                let (res, _) = await command(2001, par: target)
                ok = res.ok
            }
            if ok {
                recording = target == 1
                recordSeconds = nil
                appendLog(target == 1 ? "开始录像" : "停止录像")
                // 立即拉一次录像时长，计时红标马上出现
                if scheme == "Qz" {
                    if let info = await jsonInfo("/app/getrecduration") {
                        recordSeconds = Self.firstInt(in: info, keys: ["duration", "value", "Value", "Time"])
                    }
                } else {
                    let (duration, _) = await command(2016)
                    if duration.ok, let seconds = duration.intValue(from: ["Time", "Value", "Duration"]) {
                        recordSeconds = seconds
                    }
                }
            } else {
                appendLog("录像\(target == 1 ? "启动" : "停止")失败")
            }
        }
    }

    // MARK: - 实时画面（RTSP）

    func startLive() {
        guard isConnected else { return }
        guard !liveActive else { return }
        liveActive = true
        liveFPS = 0
        // 帧率显示：1s 定时器读解码器内部统计（之前逐帧 Task { @MainActor } 跳主线程计数，
        // 30 次/秒的主线程调度抖动 + 帧顺序不保证，是直播画面发顿的来源之一）
        fpsTimer?.invalidate()
        fpsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.liveActive else {
                    self.fpsTimer?.invalidate()
                    self.fpsTimer = nil
                    return
                }
                self.liveFPS = self.decoder.currentFPS()
            }
        }
        Task {
            // 拉流前先让设备开启直播流：
            // Ly 方案走旧 CGI cmd=2015；Qz 方案对 2015 一律回 Status=-1（8888 也一样），
            // Qz 开流序列：enterrecorder → rec=1，之后 RTSP 才监听 554。
            // 中途被 haltPreview（进设置）打断就停手，避免把设置模式又拉回录像。
            guard self.liveActive else { return }
            if scheme == "Qz" {
                // 开流序列走 modeGate 原子化：从回放页返回时，文件会话/播放器的
                // exitrecorder 收尾可能还在 modeGate 里排队，若开流命令插队先发，
                // 后到的 exitrecorder 会把刚切进来的录像模式踢掉 → RTSP 断流
                //（12-21 真机实锤：回放返回实时画面断，退出重进才恢复）。
                await self.runTransition {
                    guard self.liveActive else { return }
                    let (enter, enterText) = await self.rawPost("/app/enterrecorder")
                    guard self.liveActive else { return }
                    if !enter { self.appendLog("进入录像模式失败：\(enterText)") }
                    let (rec, recText) = await self.rawPost("/app/setparamvalue?param=rec&value=1")
                    guard self.liveActive else { return }
                    if !rec { self.appendLog("开启直播录像失败：\(recText)") }
                }
            } else {
                let (res, _) = await self.command(2015, par: 1)
                guard self.liveActive else { return }
                if !res.ok {
                    self.appendLog("开启直播流失败（\(res.status)），仍尝试拉流")
                }
            }
            guard self.liveActive else { return }
            // 设备切完模式要缓一口气，立刻连 554 会撞上内部切换
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard self.liveActive else { return }
            let client = DashcamRTSPClient(host: self.host)
            client.onLog = { text in Task { @MainActor in self.appendLog("RTSP \(text)") } }
            client.onError = { text in
                Task { @MainActor in
                    self.appendLog("RTSP 错误：\(text)")
                    self.stopLive(reason: text)
                }
            }
            client.onParameterSets = { sps, pps in
                Task { @MainActor in self.decoder.setParameterSets(sps: sps, pps: pps) }
            }
            // 访问单元直接在 RTSP 串行队列喂解码器：decoder.feed 内部 async 到解码队列，线程安全。
            // 之前逐帧包一层 Task { @MainActor }，主线程一忙就排队抖动、帧顺序也无人保证。
            let decoder = self.decoder
            client.onAccessUnit = { annexB in
                decoder.feed(annexB: annexB)
            }
            self.rtspClient = client
            client.start()
            self.appendLog("开始拉流 rtsp://\(self.host)")
        }
    }

    /// 只停本地预览，不给设备发退出命令（进设置页时用，避免和 setting=enter 打架）
    func haltPreview() {
        guard liveActive else { return }
        liveActive = false
        liveFPS = 0
        fpsTimer?.invalidate()
        fpsTimer = nil
        let client = rtspClient
        rtspClient = nil
        client?.stop()
        decoder.invalidate()
    }

    /// 官方进设置：先停录像，再 POST /app/setting?param=enter。不在设置模式里改参数，固件不落盘。
    func beginQzSettings() async {
        guard scheme == "Qz" else { return }
        guard !Task.isCancelled else { return }
        haltPreview()
        await runTransition {
            let (stopOK, stopText) = await self.rawPost("/app/setparamvalue?param=rec&value=0")
            // 页面已经关掉就别再发 setting=enter，交给 endQzSettings 恢复直播
            guard !Task.isCancelled else { return }
            if stopOK {
                self.recording = false
                self.recordSeconds = nil
            } else {
                self.appendLog("进入设置前停止录像失败：\(stopText)")
            }
            let (ok, text) = await self.rawPost("/app/setting?param=enter", timeout: 20)
            guard !Task.isCancelled else { return }
            self.appendLog(ok ? "已进入设置模式" : "进入设置模式失败：\(text)")
        }
    }

    /// 官方离开设置：exitrecorder → setting=exit，再回到直播（enterrecorder + 开录像）
    func endQzSettings() async {
        guard scheme == "Qz" else { return }
        await runTransition {
            _ = await self.rawPost("/app/exitrecorder")
            let (ok, text) = await self.rawPost("/app/setting?param=exit", timeout: 20)
            self.appendLog(ok ? "已退出设置模式" : "退出设置模式失败：\(text)")
        }
        if isConnected { startLive() }
    }

    /// 官方 ready2RemoteFile 序列前半：停录像 → 进回放模式。
    /// 文件列表（getfilelist）与文件下载都要求设备处于回放模式。
    /// 进回放前先停 RTSP 直播（与 beginQzSettings 同款前置，设置链路 12-20 真机验证可用）：
    /// 12-21 日志实测，RTSP 未停干净时 playback?param=enter 超时（15:37:24）。
    func beginQzPlayback() async {
        guard scheme == "Qz" else { return }
        haltPreview()
        await runTransition {
            _ = await self.rawPost("/app/setparamvalue?param=rec&value=0")
            // 官方 App 命令间带 200ms 延时（QzIC 实锤），rec=0 后立刻 enter 会撞上设备内部切换
            try? await Task.sleep(nanoseconds: 300_000_000)
            _ = await self.rawPost("/app/playback?param=enter")
        }
    }

    /// 官方 leaveRemoteFile 序列后半（QzIC 实锤顺序）：exitrecorder → playback exit
    /// （回直播时 startLive 会重新 enterrecorder）
    func endQzPlayback() async {
        guard scheme == "Qz" else { return }
        await runTransition {
            _ = await self.rawPost("/app/exitrecorder")
            try? await Task.sleep(nanoseconds: 300_000_000)
            _ = await self.rawPost("/app/playback?param=exit")
        }
    }

    /// 完整文件列表会话（进回放模式 → 拉列表 → 退回放模式）整段原子化：
    /// 若拆成 begin/…/end 三段，详情页遗留的停流序列可能插在中间把回放模式退出。
    /// 进回放前先停 RTSP 直播（直播流挂着 playback enter 必超时，见 beginQzPlayback）。
    func withQzFileSession(_ body: @escaping () async -> Void) async {
        haltPreview()
        await runTransition {
            await self.qzEnterPlaybackCommands()
            await body()
            await self.qzExitPlaybackCommands()
        }
    }

    /// 回放模式进出命令（不带闸，供已持有 modeGate 的序列复用，防重入死锁）。
    /// 命令间留 300ms：官方 App 每条命令间隔 200ms（QzIC 实锤），连发会互相撞。
    private func qzEnterPlaybackCommands() async {
        _ = await rawPost("/app/setparamvalue?param=rec&value=0")
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await rawPost("/app/playback?param=enter")
    }

    private func qzExitPlaybackCommands() async {
        // 官方 leaveRemoteFile 顺序（QzIC 实锤）：exitrecorder → playback exit
        _ = await rawPost("/app/exitrecorder")
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await rawPost("/app/playback?param=exit")
    }

    func stopLive(reason: String? = nil) {
        guard liveActive else { return }
        liveActive = false
        liveFPS = 0
        fpsTimer?.invalidate()
        fpsTimer = nil
        let client = rtspClient
        rtspClient = nil
        client?.stop()
        decoder.invalidate()
        Task {
            // 退出序列原子化（Qz 走 exitrecorder + playback exit，Ly 走 2015 par=0），
            // 防止与新页面的进回放/进设置序列命令交错
            await runTransition {
                if self.scheme == "Qz" {
                    _ = await self.rawPost("/app/exitrecorder")
                    _ = await self.rawPost("/app/playback?param=exit")
                } else {
                    _ = await self.command(2015, par: 0)
                }
                if let reason {
                    self.appendLog("已停流（\(reason)）")
                } else {
                    self.appendLog("已停流")
                }
            }
        }
    }

    /// 最新画面转 JPEG（保存截图用；不翻转，与 CPVideoTranscoder.jpegLatest 同链路）
    func snapshotJPEG() -> UIImage? {
        guard let (buffer, _) = decoder.snapshot() else { return nil }
        let ciImage = CIImage(cvPixelBuffer: buffer)
        let context = CIContext(options: [.cacheIntermediates: false])
        let extent = ciImage.extent.integral
        guard let cgImage = context.createCGImage(ciImage, from: extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    // MARK: - 文件与设置支持（回放页 / 设置页共用）

    /// CGI 命令（内部已过串行闸），回放/设置页用
    func send(_ cmd: Int, par: Int? = nil, str: String? = nil) async -> (CGIResponse, Int) {
        await command(cmd, par: par, str: str)
    }

    /// 直连 HTTP GET（Qz 方案 /app/* JSON 接口），同样过串行闸
    func rawGet(_ path: String, timeout: TimeInterval = 10) async -> (ok: Bool, text: String) {
        guard !host.isEmpty else { return (false, "未连接记录仪") }
        await cgiGate.enter()
        defer { cgiGate.leave() }
        guard let url = URL(string: "http://\(host)\(path)") else { return (false, "URL 无效") }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            return (status == 200, String(data: data, encoding: .utf8) ?? "")
        } catch {
            appendLog("GET \(path)：\(Self.describe(error))")
            return (false, Self.describe(error))
        }
    }

    /// 直连 HTTP POST（Qz 方案 /app/setparamvalue 等），同样过串行闸
    func rawPost(_ path: String, timeout: TimeInterval = 10) async -> (ok: Bool, text: String) {
        guard !host.isEmpty else { return (false, "未连接记录仪") }
        await cgiGate.enter()
        defer { cgiGate.leave() }
        guard let url = URL(string: "http://\(host)\(path)") else { return (false, "URL 无效") }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.httpMethod = "POST"
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            return (status == 200, String(data: data, encoding: .utf8) ?? "")
        } catch {
            appendLog("POST \(path)：\(Self.describe(error))")
            return (false, Self.describe(error))
        }
    }

    /// 过 HTTP 串行闸执行一段下载（缩略图/照片/视频流共用）。
    /// 设备 HTTP 服务一次只吐一个响应：文件页缩略图此前每格各开一个 URLSession
    /// 并发轰炸，请求互相挂死、永远转圈（2026-12-21 真机实锤），必须全部串行。
    func withCGIGate<T>(_ body: () async throws -> T) async rethrows -> T {
        await cgiGate.enter()
        defer { cgiGate.leave() }
        return try await body()
    }

    /// 回放文件二进制下载（过串行闸）。返回 nil = 失败。
    func downloadFileData(path: String, timeout: TimeInterval = 30) async -> Data? {
        guard !host.isEmpty else { return nil }
        var clean = path.replacingOccurrences(of: "\\", with: "/")
        // Ly 列表路径带盘符前缀（A:/Novatek/...），换成本机地址
        if let range = clean.range(of: "^[A-Za-z]:", options: .regularExpression) {
            clean = String(clean[range.upperBound...])
        }
        clean = clean.hasPrefix("/") ? String(clean.dropFirst()) : clean
        let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean
        guard let url = URL(string: "http://\(host)/\(encoded)") else { return nil }
        return await withCGIGate { () -> Data? in
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                return data
            } catch {
                if !(error is CancellationError) && !Task.isCancelled {
                    appendLog("下载 \(clean)：\(Self.describe(error))")
                }
                return nil
            }
        }
    }

    /// Qz 专用缩略图接口（官方 App 同款，FileInfo 逆向实锤）：
    /// GET /app/getthumbnail?file=<列表路径>，秒回小图。返回 nil = 失败/不是图片。
    func downloadThumbnailData(path: String, timeout: TimeInterval = 10) async -> Data? {
        guard !host.isEmpty else { return nil }
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? path
        guard let url = URL(string: "http://\(host)/app/getthumbnail?file=\(encoded)") else { return nil }
        return await withCGIGate { () -> Data? in
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                // JPEG 必以 FF D8 开头：有的固件对无效路径回 200 + JSON 错误体，不能当缩略图
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      data.count > 2, data[data.startIndex] == 0xFF else { return nil }
                return data
            } catch {
                return nil
            }
        }
    }

    /// 删除单个文件。Qz 走 /app/deletefile?file=，Ly 走 CGI 4003
    func deleteFile(_ name: String) async -> Bool {
        var ok = false
        if scheme == "Qz" {
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            (ok, _) = await rawGet("/app/deletefile?file=\(encoded)")
        } else {
            let (res, _) = await command(4003, str: name)
            ok = res.ok
        }
        appendLog(ok ? "已删除文件 \(name)" : "删除 \(name) 失败")
        if ok { sdFreeText = nil } // 让下次轮询重新读剩余空间
        return ok
    }

    /// HTTP 200 且 JSON result 缺省或为 0 才算成功（Qz 失败也常回 200 + result≠0）
    static func jsonAccepted(httpOK: Bool, text: String) -> Bool {
        guard httpOK else { return false }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = object["result"] else { return true }
        if let number = result as? Int { return number == 0 }
        if let number = result as? NSNumber { return number.intValue == 0 }
        if let text = result as? String { return text == "0" }
        return false
    }

    /// SD 卡格式化（Qz POST /app/sdformat / Ly 3010&par=1），调用方负责二次确认
    func formatSDCard() async -> Bool {
        let ok: Bool
        if scheme == "Qz" {
            let (posted, text) = await rawPost("/app/sdformat", timeout: 20)
            ok = Self.jsonAccepted(httpOK: posted, text: text)
            if !ok { appendLog("SD 卡格式化响应：\(text.prefix(120))") }
        } else {
            let (res, _) = await command(3010, par: 1)
            ok = res.ok
        }
        appendLog(ok ? "SD 卡格式化命令已下发" : "SD 卡格式化失败")
        if ok { sdFreeText = nil; cardStatus = nil }
        return ok
    }

    /// 恢复出厂（Qz POST /app/reset / Ly 3011），调用方负责二次确认
    func factoryReset() async -> Bool {
        let ok: Bool
        if scheme == "Qz" {
            let (posted, text) = await rawPost("/app/reset", timeout: 20)
            ok = Self.jsonAccepted(httpOK: posted, text: text)
            if !ok { appendLog("恢复出厂响应：\(text.prefix(120))") }
        } else {
            let (res, _) = await command(3011)
            ok = res.ok
        }
        appendLog(ok ? "恢复出厂命令已下发，设备会重启" : "恢复出厂失败")
        return ok
    }

    // MARK: - HTTP CGI

    struct CGIResponse {
        let ok: Bool
        let status: Int
        let raw: String
        let tags: [String: String]

        /// 3014 录像状态：Novatek 返回 <Recording>1/0</Recording>（个别固件 <Status> 复用）
        var recordingFlag: Bool {
            if let v = tags["Recording"] { return v == "1" }
            return false
        }

        func intValue(from keys: [String]) -> Int? {
            for key in keys {
                if let text = tags[key], let value = Int(text.trimmingCharacters(in: .whitespaces)) {
                    return value
                }
            }
            return nil
        }

        func stringValue(from keys: [String]) -> String? {
            for key in keys where !(tags[key]?.isEmpty ?? true) {
                return tags[key]
            }
            return nil
        }

        func tagValue(_ key: String) -> String? { tags[key] }
    }

    /// 发 CGI 命令：http://<host>/?custom=1&cmd=<CMD>&par=<par>&str=<str>
    /// 返回 (解析结果, HTTP 状态码)。detailed=true 时把请求结果/失败原因写入通信日志。
    private func command(_ cmd: Int, par: Int? = nil, str: String? = nil, host target: String? = nil, detailed: Bool = false) async -> (CGIResponse, Int) {
        let targetHost = target ?? self.host
        guard !targetHost.isEmpty else {
            return (CGIResponse(ok: false, status: -1, raw: "未连接", tags: [:]), -1)
        }
        var url = "http://\(targetHost)/?custom=1&cmd=\(cmd)"
        if let par { url += "&par=\(par)" }
        if let str { url += "&str=\(str)" }
        guard let requestURL = URL(string: url) else {
            return (CGIResponse(ok: false, status: -1, raw: "URL 无效", tags: [:]), -1)
        }
        var request = URLRequest(url: requestURL)
        request.timeoutInterval = 4
        await cgiGate.enter()
        defer { cgiGate.leave() }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? -1
            let text = String(data: data, encoding: .utf8) ?? ""
            let parsed = Self.parseCGI(text)
            let ok = httpStatus == 200 && (parsed.status == 0 || parsed.tags.isEmpty == false)
            if detailed {
                appendLog("  \(url): HTTP=\(httpStatus)，\(data.count) 字节，Status=\(parsed.status)，tags=\(parsed.tags.isEmpty ? "无" : parsed.tags.keys.sorted().joined(separator: "/"))")
            }
            return (CGIResponse(ok: ok, status: parsed.status, raw: text, tags: parsed.tags), httpStatus)
        } catch {
            if detailed {
                appendLog("  \(url)：失败 → \(Self.describe(error))")
            }
            return (CGIResponse(ok: false, status: -1, raw: Self.describe(error), tags: [:]), -1)
        }
    }

    /// CGI 响应是 XML（<?xml...><Function><Cmd>8013</Cmd><Status>0</Status>...），
    /// 各固件字段名不一，宽松抽全部 tag → value 对
    private static func parseCGI(_ text: String) -> (status: Int, tags: [String: String]) {
        var tags: [String: String] = [:]
        var position = text.startIndex
        while let open = text.range(of: "<", range: position..<text.endIndex) {
            guard let close = text.range(of: ">", range: open.upperBound..<text.endIndex) else { break }
            let tag = String(text[open.upperBound..<close.lowerBound])
            // 结束标签跳过
            if !tag.hasPrefix("/") && !tag.hasPrefix("?") && !tag.contains(" ") {
                if let valueEnd = text.range(of: "</\(tag)>", range: close.upperBound..<text.endIndex) {
                    tags[tag] = String(text[close.upperBound..<valueEnd.lowerBound])
                    position = valueEnd.upperBound
                    continue
                }
            }
            position = close.upperBound
        }
        let status = Int(tags["Status"] ?? "") ?? (tags.isEmpty ? -1 : 0)
        return (status, tags)
    }

    /// 记录仪 CGI 一定带 Cmd 或 Status。普通网页的 html/head 不算。
    private static func isDashcamCGI(_ response: CGIResponse) -> Bool {
        response.tags["Cmd"] != nil || response.tags["Status"] != nil
    }

    private func appendLog(_ text: String) {
        let stamp = DateFormatter.stamp.string(from: Date())
        logs.insert("[\(stamp)] \(text)", at: 0)
        if logs.count > 120 { logs.removeLast(logs.count - 120) }
    }
}

private extension DateFormatter {
    static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
