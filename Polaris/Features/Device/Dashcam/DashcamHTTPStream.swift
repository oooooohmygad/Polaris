import Foundation

/// 记录仪 HTTP 分块流（TS 回放 / 大文件下载共用）：
/// URLSessionDataDelegate 拿原始 Data 块（比 URLSession.bytes 逐字节迭代快几个量级——
/// 逐字节 for try await byte in bytes 在 1080p 录像流上 CPU 打满，就是之前「边下边播卡」的根因）。
/// 消费慢时用 dataTask.suspend()/resume() 做背压：缓冲超 highWater 暂停网络读取，
/// 降到 lowWater 以下恢复——既不爆内存也不丢数据（AsyncThrowingStream 的丢弃策略会破坏 TS 流，不能用）。
final class DashcamHTTPChunkStream: NSObject, URLSessionDataDelegate {

    private let lock = NSLock()
    private var chunks: [Data] = []
    private var bufferedBytes = 0
    private var finished = false
    private var finishedError: Error?
    private var responseStatus: Int?
    private var dataTask: URLSessionDataTask?
    private var urlSession: URLSession?
    private var suspended = false
    private var cancelled = false
    private var chunkWaiter: CheckedContinuation<Data?, Error>?
    private var responseWaiter: CheckedContinuation<Int, Error>?

    /// 背压水位：6MB 约几秒 1080p 录像，足够吸收网络抖动
    private let highWater = 6 * 1024 * 1024
    private let lowWater = 1 * 1024 * 1024

    /// 发起请求并等到响应头，返回 HTTP 状态码（非 200 由调用方处置）
    func open(url: URL, timeout: TimeInterval = 20) async throws -> Int {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = 0 // 流式读取不设总时长上限
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.name = "dashcam.http.stream"
        let session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let task = session.dataTask(with: request)
        lock.lock()
        self.urlSession = session
        self.dataTask = task
        lock.unlock()
        task.resume()
        return try await withTaskCancellationHandler(handler: { [weak self] in
            self?.cancel()
        }, operation: {
            try await withCheckedThrowingContinuation { continuation in
                self.lock.lock()
                if let status = self.responseStatus {
                    self.lock.unlock()
                    continuation.resume(returning: status)
                } else if self.finished || self.cancelled {
                    let error = self.finishedError
                    self.lock.unlock()
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: -1) }
                } else {
                    self.responseWaiter = continuation
                    self.lock.unlock()
                }
            }
        })
    }

    /// 取下一块数据；返回 nil = 流正常结束（或被取消）。网络阻塞与背压都在内部处理。
    func nextChunk() async throws -> Data? {
        lock.lock()
        if cancelled {
            lock.unlock()
            return nil
        }
        if let chunk = popChunkLocked() {
            lock.unlock()
            return chunk
        }
        if finished {
            let error = finishedError
            lock.unlock()
            if let error { throw error }
            return nil
        }
        lock.unlock()
        return try await withTaskCancellationHandler(handler: { [weak self] in
            self?.cancel()
        }, operation: {
            try await withCheckedThrowingContinuation { continuation in
                self.lock.lock()
                if self.cancelled {
                    self.lock.unlock()
                    continuation.resume(returning: nil)
                } else if let chunk = self.popChunkLocked() {
                    self.lock.unlock()
                    continuation.resume(returning: chunk)
                } else if self.finished {
                    let error = self.finishedError
                    self.lock.unlock()
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: nil) }
                } else {
                    self.chunkWaiter = continuation
                    self.lock.unlock()
                }
            }
        })
    }

    /// 取消读取（退出页面/中断回放）：平衡挂起计数后再取消任务，并唤醒所有等待者
    func cancel() {
        lock.lock()
        cancelled = true
        let task = dataTask
        if suspended {
            suspended = false
            task?.resume() // 挂起中的任务必须先恢复计数才能取消
        }
        let chunkW = chunkWaiter
        chunkWaiter = nil
        let responseW = responseWaiter
        responseWaiter = nil
        lock.unlock()
        task?.cancel()
        chunkW?.resume(returning: nil)
        responseW?.resume(returning: -1)
    }

    // MARK: - 内部（持锁）

    /// 弹出一块数据，并检查是否该解除背压挂起
    private func popChunkLocked() -> Data? {
        guard !chunks.isEmpty else { return nil }
        let chunk = chunks.removeFirst()
        bufferedBytes -= chunk.count
        if suspended, bufferedBytes < lowWater, let task = dataTask {
            suspended = false
            task.resume()
        }
        return chunk
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        lock.lock()
        responseStatus = status
        let waiter = responseWaiter
        responseWaiter = nil
        lock.unlock()
        waiter?.resume(returning: status)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            return
        }
        if let waiter = chunkWaiter {
            // 有消费者在等：直接交付刚到的这块（缓冲本来就是空的才会有人在等）
            chunkWaiter = nil
            if !data.isEmpty {
                chunks.append(data)
                bufferedBytes += data.count
            }
            let chunk = popChunkLocked()
            lock.unlock()
            waiter.resume(returning: chunk)
            return
        }
        chunks.append(data)
        bufferedBytes += data.count
        if bufferedBytes > highWater, !suspended, let task = self.dataTask {
            suspended = true
            task.suspend()
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        finished = true
        finishedError = error
        let chunkW = chunkWaiter
        chunkWaiter = nil
        let responseW = responseWaiter
        responseWaiter = nil
        lock.unlock()
        if let waiter = chunkW {
            if let error { waiter.resume(throwing: error) }
            else { waiter.resume(returning: nil) }
        } else if let waiter = responseW {
            if let error { waiter.resume(throwing: error) }
            else { waiter.resume(returning: responseStatus ?? -1) }
        }
        session.finishTasksAndInvalidate()
    }
}
