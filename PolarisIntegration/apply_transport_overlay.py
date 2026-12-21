#!/usr/bin/env python3
"""Apply a narrow, pinned transport lifecycle overlay to a disposable checkout only.
Preserve upstream license/NOTICE and all original protocol/authentication behavior.
"""
import argparse
import hashlib
import subprocess
from pathlib import Path

PIN = "58bb7b058b066f921ed41efc9689fbf3aac8d317"
CORE = "Sources/NinebotDashCore/"
BLOBS = {"NinebotStreamer.swift": "69757ff5d2aa723a9836040d31fd6d2a07e044c9",
         "ZeehoPXCStreamer.swift": "cea6731962ca46584b22b724c9998c1a3551c601",
         "DashboardRenderer.swift": "18aa1d585d1b18bb85d5ee71c39fc5a084bea85e"}

def git(path, *args):
    return subprocess.check_output(["git", "-C", str(path), *args], text=True).strip()

def git_blob(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()

def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError("Overlay anchor changed; review upstream before adapting")
    return text.replace(old, new, 1)

def transform(name, text):
    if name == "DashboardRenderer.swift":
        return adapt_dashboard_renderer(text)
    if name == "NinebotStreamer.swift":
        return replace_once(text, "    /// Submits a rendered BGRA pixel buffer using a latest-frame-wins policy.",
            """    /// Polaris local UDP/KCP queue drain. Caller owns a single-use non-ZEEHO streamer
    /// and must not call start again. This is NOT a remote disconnect acknowledgement.
    public func polarisStopAndDrain(sendPeerStop: Bool = true, completion: @escaping () -> Void) {
        polarisStop(sendPeerStop: sendPeerStop)
        queue.async { [self] in
            _ = self.stats
            completion()
        }
    }

    public func polarisStop(sendPeerStop: Bool = true) {
        let (wasZeeho, hadDemand): (Bool, Bool) = lock.withLock {
            startGeneration &+= 1
            active = false
            let prevZeeho = usingZeeho
            let prevDemand = prevZeeho ? zeehoStreamer.acceptsVideoFrames : _acceptsVideoFrames
            _acceptsVideoFrames = false
            usingZeeho = false
            return (prevZeeho, prevDemand)
        }
        if wasZeeho {
            zeehoStreamer.stop(sendPeerStop: sendPeerStop)
            let stoppedStats = zeehoStreamer.stats
            lock.withLock { currentStats = stoppedStats }
            if hadDemand {
                notifyVideoDemand(false)
            }
            publishStats()
            return
        }
        if hadDemand {
            notifyVideoDemand(false)
        }
        queue.async { [weak self] in
            self?.stopOnQueue(publishFinalStats: true)
        }
    }

    /// Submits a rendered BGRA pixel buffer using a latest-frame-wins policy.""")
    text = replace_once(text,
        """    public func close() {
        condition.lock()
        if closed {
            while !closeComplete { condition.wait() }
            condition.unlock()
            return
        }
        closed = true
        let sockets = resources
        let activeTimers = timers
        let reverse = (failure == nil) ? reverseControlSocket : nil""",
        """    public func close(sendPeerStop: Bool = true) {
        condition.lock()
        if closed {
            while !closeComplete { condition.wait() }
            condition.unlock()
            return
        }
        closed = true
        let sockets = resources
        let activeTimers = timers
        let reverse = (sendPeerStop && failure == nil) ? reverseControlSocket : nil""")
    text = replace_once(text,
        "    public func stop() {",
        "    public func stop(sendPeerStop: Bool = true) {")
    text = replace_once(text,
        """        conn?.close()
        wakeWaiters()
        if demandChanged {""",
        """        conn?.close(sendPeerStop: sendPeerStop)
        wakeWaiters()
        if demandChanged {""")
    text = replace_once(text, "    private let frameScaler = NinebotFrameScaler()",
        """    private let frameScaler = NinebotFrameScaler()
    // Polaris: track the whole PXC worker lifetime, including encoder cleanup.
    private let polarisWorkers = DispatchGroup()
    private var polarisMediaSize: ZeehoFrameSize?

    public var polarisNegotiatedSize: ZeehoFrameSize? {
        stateLock.withLock { active && currentStats.isConnected ? polarisMediaSize : nil }
    }""")
    text = replace_once(text, "        active = true\n        activeModel = model",
        "        active = true\n        polarisMediaSize = nil\n        activeModel = model")
    text = replace_once(text,
        """        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runSessionLoop(""",
        """        let workers = polarisWorkers
        workers.enter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { workers.leave() }
            self?.runSessionLoop(""")
    text = replace_once(text, "        let wasActive = active\n        active = false",
        "        let wasActive = active\n        active = false\n        polarisMediaSize = nil")
    text = replace_once(text, "    // MARK: - Worker Loop",
        """    /// Polaris local worker drain, for a single-use streamer. No restart until completion.
    public func polarisStopAndDrain(sendPeerStop: Bool = true, completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            stop(sendPeerStop: sendPeerStop)
            polarisWorkers.notify(queue: .global(qos: .userInitiated), execute: completion)
        }
    }

    // MARK: - Worker Loop""")
    text = replace_once(text,
        "            currentStats.isConnected = true\n            currentStats.targetIP = negotiated.targetIP",
        "            currentStats.isConnected = true\n            polarisMediaSize = size\n            currentStats.targetIP = negotiated.targetIP")
    text = replace_once(text,
        "                guard generation == gen, _acceptsVideoFrames else { return false }\n                _acceptsVideoFrames = false",
        """                guard generation == gen else { return false }
                polarisMediaSize = nil
                guard _acceptsVideoFrames else { return false }
                _acceptsVideoFrames = false""")
    return text

def adapt_dashboard_renderer(text):
    """速度表满刻度也要限制显示数值。

    上游只把 maxScale 用于刻度范围，速度文本仍取原始遥测值，
    因此设成 25 时数字会继续涨到 40 以上。在渲染入口压到上限，
    30 个主题一并生效，且不污染原始遥测数据。

    上游现有两条渲染路径（位图与 CGImage），两处都需要处理。
    """
    before = """        var effectiveSnapshot = snapshot
        if let wp = boundWallpaper {"""
    after = """        var effectiveSnapshot = snapshot
        // Polaris: clamp the displayed speed to the configured full scale.
        let polarisSpeedCap = max(25.0, snapshot.maxScaleKmh)
        if effectiveSnapshot.speedKmh > polarisSpeedCap {
            effectiveSnapshot.speedKmh = polarisSpeedCap
        }
        if effectiveSnapshot.maxSpeedKmh > polarisSpeedCap {
            effectiveSnapshot.maxSpeedKmh = polarisSpeedCap
        }
        if let wp = boundWallpaper {"""
    count = text.count(before)
    if count != 2:
        raise ValueError(f"DashboardRenderer wallpaper paths changed: {count}")
    return text.replace(before, after)


def apply(path, acknowledged):
    path = Path(path).resolve()
    if not acknowledged:
        raise ValueError("Explicit disposable-checkout acknowledgement required")
    if git(path, "rev-parse", "HEAD") != PIN or git(path, "status", "--porcelain", "--untracked-files=all"):
        raise ValueError("Need clean disposable checkout at the pinned revision")
    if not all((path / name).is_file() for name in ("LICENSE", "NOTICE", "Package.swift")):
        raise ValueError("Upstream legal files or manifest missing")
    changes = {}
    for name, expected in BLOBS.items():
        file = path / CORE / name
        data = file.read_bytes()
        if git_blob(data) != expected:
            raise ValueError("Unexpected source blob: " + name)
        changes[file] = transform(name, data.decode("utf-8"))
    for file, text in changes.items():
        file.write_bytes(text.encode("utf-8"))
    print(f"Applied {len(BLOBS)} reviewed overlay files; no model catalog or protocol changes.")

if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--upstream", type=Path, required=True)
    p.add_argument("--acknowledge-disposable-checkout", action="store_true")
    a = p.parse_args()
    apply(a.upstream, a.acknowledge_disposable_checkout)
