import SwiftUI

/// Dynamic Type-aware replacement for a fixed `.font(.system(size:weight:design:))`.
///
/// A literal `.font(.system(size: 13))` renders at 13 pt no matter what the user picked in
/// Settings → Display & Brightness → Text Size. `scaledFont` keeps the given size as the
/// default (Large) value and scales it with `@ScaledMetric`, so existing layouts are
/// unchanged at the default setting and follow the system text-size preference otherwise.
///
/// Usage:
///     Text("电量").scaledFont(13, weight: .semibold)
///     Text("12.5").scaledFont(12.5, weight: .bold, design: .rounded)
///
/// Prefer a semantic text style (`.body`, `.headline`, `.footnote` …) for new UI; use
/// `scaledFont` when an existing design needs a specific point size that still has to scale.
/// Icon sizing stays on `.font(.system(size:))`: SF Symbols are not text.
struct ScaledSystemFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(size: CGFloat, weight: Font.Weight, design: Font.Design, relativeTo textStyle: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: textStyle)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

extension View {
    /// Applies a system font whose point size follows Dynamic Type (see `ScaledSystemFont`).
    /// - Parameters:
    ///   - size: point size at the default (Large) content size category.
    ///   - weight: font weight.
    ///   - design: font design (`.default`, `.rounded`, `.monospaced`).
    ///   - textStyle: the Dynamic Type scale to follow (defaults to `.body`).
    func scaledFont(
        _ size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default,
        relativeTo textStyle: Font.TextStyle = .body
    ) -> some View {
        modifier(ScaledSystemFont(size: size, weight: weight, design: design, relativeTo: textStyle))
    }
}
