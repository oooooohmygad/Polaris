#if canImport(NinebotDashCore)
import Foundation
import CoreGraphics
import CoreVideo
import NinebotDashCore

/// Bounded in-memory cache; only approved preview themes may produce an image.
/// Keys include the exact theme and upstream model, never just the display name.
actor NativeThumbnailCache {
    static let shared = NativeThumbnailCache()
    private struct Key: Hashable {
        let theme: DashboardTheme
        let model: NinebotDashboardModel
        let scale: Double
    }
    private var images: [Key: CGImage] = [:]
    private var order: [Key] = []
    private let capacity = 20

    var count: Int { images.count }

    func image(theme: DashboardTheme, model: NinebotDashboardModel, scale: Double) -> CGImage? {
        // Keep in sync with NativeThemeStore.scaleOptions (25 is a valid maxScaleKmh).
        guard [25.0, 60, 80, 100, 120].contains(scale), NativeThemeSelection.canRender(theme, model: model) else { return nil }
        let key = Key(theme: theme, model: model, scale: scale)
        if let hit = images[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        let renderer = DashboardRenderer()
        var snapshot = DemoRideSimulator().advance(dt: 0.1, dashboardConnected: false)
        snapshot.maxScaleKmh = scale
        guard let buffer = renderer.renderPixelBuffer(snapshot: snapshot, theme: theme,
                    screenProfile: model.screenProfile),
              CVPixelBufferGetWidth(buffer) == model.width,
              CVPixelBufferGetHeight(buffer) == model.height,
              let original = renderer.makeCGImage(from: buffer) else { return nil }
        let width = min(360, original.width)
        let height = max(1, Int((Double(width) * Double(original.height) / Double(original.width)).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { return nil }
        images[key] = result
        order.append(key)
        while order.count > capacity { images.removeValue(forKey: order.removeFirst()) }
        return result
    }
}

#endif
