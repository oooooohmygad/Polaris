import Foundation

/// Pixel-visible HUD content, independent of raw measurement noise and timestamps.
/// A nil line is hidden; an empty or placeholder line remains visible.
struct DashboardOverlayContentIdentity: Equatable {
    let connected: Bool
    let status: String
    let accent: String
    let showsSOC: Bool
    let soc: Int?
    let metrics: String?
    let range: String?
    let controller: String?
    let footer: String?

    init(
        connected: Bool,
        status: String,
        accent: String,
        showsSOC: Bool,
        soc: Int?,
        metrics: String?,
        range: String? = nil,
        controller: String?,
        footer: String?
    ) {
        self.connected = connected
        self.status = status
        self.accent = accent
        self.showsSOC = showsSOC
        self.soc = soc
        self.metrics = metrics
        self.range = range
        self.controller = controller
        self.footer = footer
    }
}

/// Identity of one browser preview JPEG, including the overlay and requested quality.
/// Video frame number alone is insufficient: a stationary video can have a live HUD.
struct DashboardPreviewJPEGIdentity: Equatable {
    let frame: Int
    let overlayRevision: UUID?
    let quality: Double
}

/// One nonzero opaque ticket per encoder submission. Access under the encoder condition lock.
/// Invalidation and late callbacks cannot complete a later submission.
struct DashboardEncodeTickets {
    private var sequence: UInt = 0
    private(set) var active: UInt?

    mutating func begin() -> UInt {
        sequence &+= 1
        if sequence == 0 { sequence = 1 }
        active = sequence
        return sequence
    }

    func accepts(_ ticket: UInt) -> Bool { active == ticket }

    mutating func cancel() { active = nil }
}

/// Queue accounting counts actual queued/running work, including retired generations.
/// The caller serializes admission, enqueue, reset and completion under one lock.
struct DashboardDecodeBacklog {
    let limit: Int
    private(set) var pending = 0
    private(set) var generation: UInt = 0
    private(set) var needsKeyframe = false

    mutating func admit(isKeyframe: () -> Bool) -> UInt? {
        guard pending < limit else {
            needsKeyframe = true
            return nil
        }
        if needsKeyframe {
            guard isKeyframe() else { return nil }
            needsKeyframe = false
        }
        pending += 1
        return generation
    }

    func accepts(_ value: UInt) -> Bool { generation == value }

    mutating func finish() {
        precondition(pending > 0, "Unbalanced decoder queue completion")
        pending -= 1
    }

    mutating func reset() {
        generation &+= 1
        // Old queued jobs still occupy capacity until they actually exit.
        needsKeyframe = false
    }
}

/// Transport-independent HUD geometry, in Core Image's bottom-left coordinates.
/// Preserve the existing corner margins and manual-position clamp.
enum PolarisOverlayCorner: CaseIterable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing
}

struct PolarisOverlayPlacement: Equatable {
    let scale: CGFloat
    let origin: CGPoint

    // Explicit scalar equality also works in Foundation-only macOS CLI builds,
    // where CoreGraphics overlay conformances may not be imported.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scale == rhs.scale && lhs.origin.x == rhs.origin.x && lhs.origin.y == rhs.origin.y
    }

    static func resolve(imageSize: CGSize, canvasSize: CGSize, corner: PolarisOverlayCorner,
                        widthRatio: CGFloat, marginRatio: CGFloat, point: CGPoint?) -> Self {
        let targetW = canvasSize.width * widthRatio
        let scale = targetW / max(imageSize.width, 1)
        let targetH = imageSize.height * scale
        if let center = point {
            let halfW = targetW / 2
            let halfH = targetH / 2
            let cx = min(max(center.x * canvasSize.width, halfW + 4), canvasSize.width - halfW - 4)
            let cy = min(max(center.y * canvasSize.height, halfH + 4), canvasSize.height - halfH - 4)
            return Self(scale: scale, origin: CGPoint(x: cx - halfW, y: cy - halfH))
        }
        let marginX = canvasSize.width * marginRatio
        let marginY = canvasSize.height * marginRatio
        let x: CGFloat
        let y: CGFloat
        switch corner {
        case .topLeading:
            x = marginX
            y = canvasSize.height - marginY - targetH
        case .topTrailing:
            x = canvasSize.width - marginX - targetW
            y = canvasSize.height - marginY - targetH
        case .bottomLeading:
            x = marginX
            y = marginY
        case .bottomTrailing:
            x = canvasSize.width - marginX - targetW
            y = marginY
        }
        return Self(scale: scale, origin: CGPoint(x: x, y: y))
    }
}
