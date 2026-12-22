import Darwin
import Foundation
import UIKit

// MARK: - 崩溃留痕

/// 投屏闪退留痕：NSException 走 UncaughtExceptionHandler，Swift 运行时崩溃/野指针/
/// 越界大多走信号（SIGABRT/SIGILL/SIGSEGV/SIGFPE/SIGBUS，系统崩溃报告 App 内看不到），
/// 报告写 App Group，下次启动读进投屏日志。信号处理器内只做 open/write/close，
/// 路径与文案在 install() 时预热，处理器内不分配内存。
enum MirrorCrashCatcher {

    /// 上一份未读的崩溃报告（install() 读出后清空）。
    private(set) static var previousReport: String?

    private static var filePathC: [CChar] = []
    private static var headerText: [UInt8] = []
    private static var signalTexts: [Int32: [UInt8]] = [:]

    static func install() {
        // 上一次异常退出的报告读进投屏日志后删除
        let url = reportURL()
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            previousReport = String(data: data, encoding: .utf8)
            MirrorLogStore.append("检测到上次异常退出记录，已并入投屏日志")
            for line in previousReport?.split(separator: "\n", omittingEmptySubsequences: true) ?? [] {
                MirrorLogStore.append("[上次崩溃] \(line)")
            }
            try? FileManager.default.removeItem(at: url)
        }

        // 预热信号安全写盘所需的一切（信号处理器内绝不触发惰性初始化）
        filePathC = Array(url.path.utf8CString)
        headerText = Array("JiheDrive 异常退出报告\n".utf8)
        let named: [(Int32, String)] = [
            (SIGABRT, "SIGABRT（abort/未捕获异常）"),
            (SIGILL, "SIGILL（非法指令）"),
            (SIGSEGV, "SIGSEGV（野指针/越界）"),
            (SIGFPE, "SIGFPE（算术错误）"),
            (SIGBUS, "SIGBUS（总线错误）"),
        ]
        for (sig, name) in named {
            signalTexts[sig] = Array("故障信号: \(name)\n".utf8)
        }
        _ = signalTexts.count // 强制完成字典构建

        NSSetUncaughtExceptionHandler { exception in
            // OC 异常路径不是信号上下文，可以正常用 Foundation
            let reason = exception.reason ?? exception.name.rawValue
            let text = "未捕获 NSException: \(exception.name.rawValue)\n原因: \(reason)\n"
                + exception.callStackSymbols.prefix(24).joined(separator: "\n") + "\n"
            let url = MirrorCrashCatcher.reportURL()
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }

        for (sig, _) in named {
            // signal 的处理器签名是 @convention(c) (Int32) -> Void（返回 void），
            // 写成返回 UnsafeMutableRawPointer? 的闭包编译不过（exit 65 首发就是这个）
            signal(sig) { code in
                MirrorCrashCatcher.signalHandler(code)
            }
        }
    }

    /// 信号处理器：只允许 async-signal-safe 系统调用。
    private static func signalHandler(_ code: Int32) {
        guard !filePathC.isEmpty else { return }
        filePathC.withUnsafeBufferPointer { pathBuffer in
            guard let pathPtr = pathBuffer.baseAddress else { return }
            let fd = open(pathPtr, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
            guard fd >= 0 else { return }
            _ = headerText.withUnsafeBufferPointer { buffer in
                buffer.baseAddress.map { write(fd, $0, headerText.count) }
            } ?? 0
            if let text = signalTexts[code] {
                _ = text.withUnsafeBufferPointer { buffer in
                    buffer.baseAddress.map { write(fd, $0, text.count) }
                } ?? 0
            }
            close(fd)
        }
    }

    private static func reportURL() -> URL {
        let base: URL
        if let group = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: MirrorLogStore.appGroupID) {
            base = group
        } else {
            base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
        }
        return base.appendingPathComponent("MirrorLogs").appendingPathComponent("crash-report.txt")
    }
}

// MARK: - 内存看护

/// 无日志闪退最常见的是内存超限被系统直接杀（JetsamEvent 不在崩溃报告里，
/// 在「分析数据」的 JetsamEvent-*.ips 里，用户很难找到）。这里把
/// phys_footprint 定期写进投屏日志：下次再闪退，日志里能直接看到内存爬坡。
/// 收到系统内存警告立即丢解码缓存并请求关键帧，快速压回峰值。
enum MirrorMemoryWatch {

    static func currentFootprintMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int(info.phys_footprint) / (1024 * 1024)
    }

    /// 投屏期间启动：每 5 秒采样一次；低于 800MB 每 30 秒记一条，
    /// 800MB 以上逐条记录；1600MB 以上升级告警。
    /// - Parameters:
    ///   - log: 写投屏日志
    ///   - onMemoryPressure: 收到系统内存警告时的应急动作（丢缓存/要关键帧）
    static func start(log: @escaping (String) -> Void,
                      onMemoryPressure: @escaping () -> Void) -> Task<Void, Never> {
        let center = NotificationCenter.default
        // 基线先行：把「CarPlay 已起、仪表未投」的占用记下来，与投屏后的爬坡区分开
        let baseline = currentFootprintMB().map { "\($0)MB" } ?? "未知"
        log("内存看护启动，基线 \(baseline)")
        let token = center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            let mb = currentFootprintMB().map { "\($0)MB" } ?? "未知"
            log("收到系统内存警告（当前 \(mb)），丢弃解码缓存并请求关键帧")
            onMemoryPressure()
        }
        return Task.detached {
            defer { center.removeObserver(token) }
            var tick = 0
            var peak = 0
            var lastLogAt = Date().timeIntervalSince1970
            var lastHardGuardAt: TimeInterval = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { break }
                tick += 1
                guard let mb = currentFootprintMB() else { continue }
                if mb > peak { peak = mb }
                let now = Date().timeIntervalSince1970
                // 内存硬保护：系统内存警告不一定来得及发（实测 2.7GB 无警告直达回收线），
                // ≥2200MB 时主动回收解码/转码缓存，不等 Jetsam 动手
                if mb >= 2200, now - lastHardGuardAt >= 10 {
                    lastHardGuardAt = now
                    log("内存硬保护触发（\(mb)MB ≥ 2200MB）：强制回收解码/转码缓存并请求关键帧")
                    onMemoryPressure()
                }
                if mb >= 1600 {
                    log("内存告警 \(mb)MB（峰值 \(peak)MB）：接近系统回收线，先关预览/画中画再观察")
                    lastLogAt = now
                } else if mb >= 400 {
                    // 投屏主嫌疑是内存击杀（SIGKILL 无崩溃报告），加密采样把爬坡曲线记全
                    if now - lastLogAt >= 10 {
                        lastLogAt = now
                        log("内存占用 \(mb)MB（峰值 \(peak)MB）")
                    }
                } else if tick % 6 == 0 {
                    lastLogAt = now
                    log("内存占用 \(mb)MB（峰值 \(peak)MB）")
                }
            }
        }
    }
}
