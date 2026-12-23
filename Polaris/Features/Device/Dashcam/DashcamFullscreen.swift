import SwiftUI
import UIKit

/// 记录仪全屏横屏切换：方向门控放行 + requestGeometryUpdate 主路径 + KVC 兜底，
/// 与 MirrorView.setFullscreenLandscape 同款双保险（进全屏转横屏，退出回竖屏）。
@MainActor
enum DashcamFullscreenOrientation {

    static func setLandscape(_ landscape: Bool) {
        AppDelegate.orientationMask = landscape ? .landscape : .portrait
        DispatchQueue.main.async {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
            if landscape {
                try? scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                UIDevice.current.setValue(UIInterfaceOrientation.landscapeRight.rawValue, forKey: "orientation")
            } else {
                try? scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
                UIDevice.current.setValue(UIInterfaceOrientation.portrait.rawValue, forKey: "orientation")
            }
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    /// 视频角上的展开/收起按钮（全屏内用收起图标）
    static func expandButton(isFullscreen: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Image(systemName: isFullscreen
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Color.black.opacity(0.5), in: Circle())
        }
        .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
        .accessibilityLabel(isFullscreen ? "退出全屏" : "全屏显示")
    }
}

/// 全屏黑底 + 16:9 画面铺满 + 左上退出按钮的公共骨架（实时/回放共用）
struct DashcamFullscreenScaffold<Video: View, Controls: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let video: Video
    @ViewBuilder let controls: Controls

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            video
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 0) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.5), in: Circle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.9, brightness: 0))
                    .accessibilityLabel("关闭")
                    Spacer()
                }
                Spacer()
                controls
            }
            .padding(12)
        }
        .onAppear { DashcamFullscreenOrientation.setLandscape(true) }
        .onDisappear { DashcamFullscreenOrientation.setLandscape(false) }
    }
}
