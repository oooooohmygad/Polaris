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

    // 连接状态
    @Published private(set) var phase: Phase = .idle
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
    private var fpsCounter = 0
    private var fpsWindowStart = Date()
    private var rtspClient: DashcamRTSPClient?
    /// CGI 串行闸：Novatek 方案 HTTP 服务一次只处理一个请求，
    /// 心跳/轮询/拉流并发发命令会互相超时（之前状态瓦片全 "--"、2015 返回 -1 的主因）。
    private let cgiGate = CGIRequestGate()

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
    /// 返回 nil = 已连接成功（或确认框通过后探测通过）；返回字符串 = 失败原因。
    func joinWiFi(ssid: String, password: String) async -> String? {
        let cleanSSID = ssid.trimmingCharacters(in: .whitespaces)
        let cleanPass = password.trimmingCharacters(in: .whitespaces)
        guard !cleanSSID.isEmpty else { return "请先填写记录仪热点名称（可扫码自动回填）" }
        guard !cleanPass.isEmpty else { return "请填写热点密码（一般印在机器贴纸上）" }
        saveWiFi(ssid: cleanSSID, password: cleanPass)
        appendLog("一键连接：申请加入 \(cleanSSID)…")
        // 重复 apply 同名 SSID 的旧配置会报「internal error.」：先移除再申请
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: cleanSSID)
        try? await Task.sleep(nanoseconds: 600_000_000)
        let result: String? = await withCheckedContinuation { continuation in
            let configuration = NEHotspotConfiguration(ssid: cleanSSID, passphrase: cleanPass, isWEP: false)
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                continuation.resume(returning: error?.localizedDescription)
            }
        }
        if let result {
            appendLog("一键连接报错：\(result)。仍按「可能已连上」探测一次…")
            // internal error 常见于系统里已连着这个网络：此时其实可用，直接探测
            if let host = await probeCandidates(detailed: true) {
                completeConnect(host, viaJoin: true)
                return nil
            }
            return result
        }
        // apply 无错≠网络已就绪：给 DHCP 一点时间，再走原有探测
        appendLog("热点配置已通过，等待网络就绪…")
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        await logNetworkContext()
        guard let host = await probeCandidates(detailed: true) else {
            let message = "已尝试加入 \(cleanSSID)，但未探测到记录仪。请确认：① 密码正确 ② 记录仪已开机 ③ 设置→本地网络 已允许本 App"
            appendLog("一键连接：\(message)")
            return message
        }
        completeConnect(host, viaJoin: true)
        return nil
    }

    /// 探测命中后的收尾：记录 host/方案、起轮询。
    private func completeConnect(_ host: String, viaJoin: Bool) {
        self.host = host
        self.scheme = host == "192.168.1.254" ? "Ly" : "Qz"
        self.phase = .connected
        self.appendLog("\(viaJoin ? "一键连接" : "已连上")成功：\(host)（\(self.scheme) 方案）")
        self.startTimers()
        self.refreshStatus()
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
            if detailed {
                appendLog("探测 \(candidate)：无有效响应（HTTP=\(httpStatus)，\(elapsed)ms）")
            }
        }
        return nil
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

    /// URL 错误码转人话：区分超时/拒绝/无网络/找不到主机
    private static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .timedOut:
            return "超时（4s 无响应：设备没开机、IP 不对，或本地网络权限被拒）"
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
            guard let store = self else { return }
            Task { @MainActor in
                guard store.isConnected else { return }
                let (response, httpStatus) = await store.command(8888)
                if httpStatus == 200, !Self.isDashcamCGI(response) {
                    store.appendLog("当前网络不是记录仪，取消已连接")
                    store.disconnect()
                }
            }
        }
        // 状态轮询：电量 8013 + 录像状态 3014
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let store = self else { return }
            Task { @MainActor in
                guard store.isConnected else { return }
                store.refreshStatus()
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
        fpsCounter = 0
        fpsWindowStart = Date()
        Task {
            // 拉流前先让设备开启直播流：
            // Ly 方案走旧 CGI cmd=2015；Qz 方案对 2015 一律回 Status=-1（8888 也一样），
            // Qz 开流序列：enterrecorder → rec=1，之后 RTSP 才监听 554。
            // 中途被 haltPreview（进设置）打断就停手，避免把设置模式又拉回录像。
            guard self.liveActive else { return }
            if scheme == "Qz" {
                let (enter, enterText) = await rawPost("/app/enterrecorder")
                guard self.liveActive else { return }
                if !enter { appendLog("进入录像模式失败：\(enterText)") }
                let (rec, recText) = await rawPost("/app/setparamvalue?param=rec&value=1")
                guard self.liveActive else { return }
                if !rec { appendLog("开启直播录像失败：\(recText)") }
            } else {
                let (res, _) = await self.command(2015, par: 1)
                guard self.liveActive else { return }
                if !res.ok {
                    self.appendLog("开启直播流失败（\(res.status)），仍尝试拉流")
                }
            }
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
            client.onAccessUnit = { annexB in
                Task { @MainActor in
                    self.decoder.feed(annexB: annexB)
                    self.noteFrame()
                }
            }
            self.rtspClient = client
            client.start()
            self.appendLog("开始拉流 rtsp://\(self.host)")
        }
    }

    /// 只停本地预览，不给设备发退出命令（进设置页时用，避免和 setting=enter 打架）
    private var fileSessionDepth = 0

    /// 进入/退出文件会话（文件页与播放器各自成对调用）
    func setFileSession(_ active: Bool) {
        fileSessionDepth = max(0, fileSessionDepth + (active ? 1 : -1))
    }

    /// 过 HTTP 串行闸执行一段请求/下载（Novatek 单连接服务防并发挂死）
    func withCGIGate<T>(_ body: () async throws -> T) async rethrows -> T {
        await cgiGate.enter()
        defer { cgiGate.leave() }
        return try await body()
    }

    /// 官方 ready2RemoteFile 序列前半：停录像 → 进回放模式（下载与列文件需处于回放模式）
    func beginQzPlayback() async {
        guard scheme == "Qz" else { return }
        haltPreview()
        _ = await rawPost("/app/setparamvalue?param=rec&value=0")
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await rawPost("/app/playback?param=enter")
    }

    /// 官方 leaveRemoteFile 序列后半：exitrecorder → playback exit
    func endQzPlayback() async {
        guard scheme == "Qz" else { return }
        _ = await rawPost("/app/exitrecorder")
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await rawPost("/app/playback?param=exit")
    }

    func haltPreview() {
        guard liveActive else { return }
        liveActive = false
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
        let (stopOK, stopText) = await rawPost("/app/setparamvalue?param=rec&value=0")
        // 页面已经关掉就别再发 setting=enter，交给 endQzSettings 恢复直播
        guard !Task.isCancelled else { return }
        if stopOK {
            recording = false
            recordSeconds = nil
        } else {
            appendLog("进入设置前停止录像失败：\(stopText)")
        }
        let (ok, text) = await rawPost("/app/setting?param=enter", timeout: 20)
        guard !Task.isCancelled else { return }
        appendLog(ok ? "已进入设置模式" : "进入设置模式失败：\(text)")
    }

    /// 官方离开设置：exitrecorder → setting=exit，再回到直播（enterrecorder + 开录像）
    func endQzSettings() async {
        guard scheme == "Qz" else { return }
        _ = await rawPost("/app/exitrecorder")
        let (ok, text) = await rawPost("/app/setting?param=exit", timeout: 20)
        appendLog(ok ? "已退出设置模式" : "退出设置模式失败：\(text)")
        if isConnected { startLive() }
    }

    func stopLive(reason: String? = nil) {
        guard liveActive else { return }
        liveActive = false
        let client = rtspClient
        rtspClient = nil
        client?.stop()
        decoder.invalidate()
        Task {
            // 退出序列：Qz 走 exitrecorder + playback exit，Ly 走 2015 par=0
            if scheme == "Qz" {
                _ = await rawPost("/app/exitrecorder")
                _ = await rawPost("/app/playback?param=exit")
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

    private func noteFrame() {
        fpsCounter += 1
        let elapsed = Date().timeIntervalSince(fpsWindowStart)
        if elapsed >= 2 {
            liveFPS = Double(fpsCounter) / elapsed
            fpsCounter = 0
            fpsWindowStart = Date()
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
