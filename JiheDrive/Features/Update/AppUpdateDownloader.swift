import Foundation

/// 在线更新的后台下载器：用 background URLSession（前台流式下载会在退后台/锁屏
/// 时被系统挂起断掉），下完靠 sessionSendsLaunchEvents 叫回 App。
/// 校验（ZIP 头/大小/SHA-256）由 AppUpdateService 统一做。
final class AppUpdateDownloader: NSObject, URLSessionDownloadDelegate {

    static let shared = AppUpdateDownloader()

    private static let sessionID = "com.qianxu.jihedrive.update"
    /// 系统把 App 唤醒来送后台事件时给的回调，处理完必须调一次，否则会被扣后台配额
    static var backgroundCompletion: (() -> Void)?

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        // 不用 discretionary：用户点了「下载更新」就要立刻下，别等系统空闲
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private struct Job {
        let task: URLSessionDownloadTask
        let continuation: CheckedContinuation<URL, Error>
        let progress: (Int64, Int64) -> Void
    }

    private let lock = NSLock()
    private var job: Job?
    /// didFinishDownloadingTo 里搬出来的落点（方法返回后系统会删掉原文件）
    private var movedFile: URL?
    private var moveError: Error?

    /// 让 delegate 存在即可接管后台事件（App 被唤起重连会话时调用）
    func attachBackgroundSession() {
        _ = session
    }

    /// 后台下载 + await 结束。返回已搬到临时目录的文件 URL。
    func download(url: URL, progress: @escaping (Int64, Int64) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                     timeoutInterval: 60)
            request.setValue("JiheDrive-iOS", forHTTPHeaderField: "User-Agent")
            let task = session.downloadTask(with: request)

            lock.lock()
            let previous = job
            movedFile = nil
            moveError = nil
            job = Job(task: task, continuation: continuation, progress: progress)
            lock.unlock()

            // 同一时刻只允许一个下载：旧的一律按取消收尾，别让它的 continuation 悬着
            if let previous {
                previous.task.cancel()
                previous.continuation.resume(throwing: CancellationError())
            }
            task.resume()
        }
    }

    func cancel() {
        lock.lock()
        let current = job
        job = nil
        lock.unlock()
        guard let current else { return }
        current.task.cancel()
        current.continuation.resume(throwing: CancellationError())
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let current = job
        lock.unlock()
        guard let current, current.task === downloadTask else { return }
        let expected = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : downloadTask.countOfBytesExpectedToReceive
        current.progress(totalBytesWritten, max(0, expected))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        lock.lock()
        let current = job
        lock.unlock()
        guard let current, current.task === downloadTask else { return }

        // 这个方法一返回系统就删临时文件，必须当场搬走
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("JiheDrive-update-\(UUID().uuidString).ipa")
        do {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
            lock.lock()
            movedFile = dest
            lock.unlock()
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            lock.lock()
            moveError = AppUpdateError.invalid("服务器返回 \(http.statusCode)，请稍后重试")
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard let current = job, current.task === task else {
            // 已被 cancel() 接管的旧任务：它的 continuation 早就收尾过了
            lock.unlock()
            return
        }
        job = nil
        let file = movedFile
        let failure = moveError ?? error
        movedFile = nil
        moveError = nil
        lock.unlock()

        if let failure {
            if (failure as? URLError)?.code == .cancelled {
                current.continuation.resume(throwing: CancellationError())
            } else {
                current.continuation.resume(throwing: failure)
            }
        } else if let file {
            current.continuation.resume(returning: file)
        } else {
            current.continuation.resume(throwing: AppUpdateError.invalid("下载未产出文件"))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            AppUpdateDownloader.backgroundCompletion?()
            AppUpdateDownloader.backgroundCompletion = nil
        }
    }
}
