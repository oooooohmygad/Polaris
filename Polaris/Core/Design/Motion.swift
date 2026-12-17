import SwiftUI
import UIKit

/// 全局动效曲线，统一节奏
enum Motion {
    static let spring = Animation.spring(response: 0.45, dampingFraction: 0.78)
    static let softSpring = Animation.spring(response: 0.62, dampingFraction: 0.86)
    static let quick = Animation.easeOut(duration: 0.2)
    static let gauge = Animation.spring(response: 0.95, dampingFraction: 0.8)
    static let breathe = Animation.easeInOut(duration: 2.8).repeatForever(autoreverses: true)
    static let drift = Animation.easeInOut(duration: 9).repeatForever(autoreverses: true)

    // MARK: - Reduce Motion gate (IMP-A11Y-05)

    /// 系统「减弱动态效果」是否开启。在调用时读取，因此用户中途修改设置后也会生效。
    static var reduceMotionEnabled: Bool { UIAccessibility.isReduceMotionEnabled }

    /// 把动画交给 Reduce Motion 门控：开启时返回 nil（状态立即切换，不做动画）。
    /// 用法：`withAnimation(Motion.gated(Motion.spring)) { … }`、
    /// `.animation(Motion.gated(Motion.quick), value: x)`。
    static func gated(_ animation: Animation?) -> Animation? {
        reduceMotionEnabled ? nil : animation
    }

    /// 转场门控：开启 Reduce Motion 时改为 `.identity`（无位移 / 缩放 / 淡入淡出）。
    static func gatedTransition(_ transition: AnyTransition) -> AnyTransition {
        reduceMotionEnabled ? .identity : transition
    }

    /// 内容转场（数字滚动、符号替换）门控：开启 Reduce Motion 时改为 `.identity`。
    static func gatedContentTransition(_ transition: ContentTransition) -> ContentTransition {
        reduceMotionEnabled ? .identity : transition
    }
}

/// 错峰入场：index 越大延迟越久；Reduce Motion 时直接显示（不位移、不做动画）。
struct StaggerIn: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .offset(y: shown || reduceMotion ? 0 : 10)
            .onAppear {
                if reduceMotion {
                    shown = true
                } else {
                    withAnimation(Motion.softSpring.delay(Double(index) * 0.06)) {
                        shown = true
                    }
                }
            }
    }
}

extension View {
    func staggerIn(_ index: Int) -> some View {
        modifier(StaggerIn(index: index))
    }
}
