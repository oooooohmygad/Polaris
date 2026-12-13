#if POLARIS_FULL_RUNTIME
import SwiftUI

/// A cached CarPlay runtime, as in the original shell, with its entry nested
/// under the instrument page. Only the native runtime is lazily mounted.
@MainActor
struct FullInstrumentTabHost: View {
    let instrumentMounted: Bool
    let onRevealCarPlay: () -> Void
    @Environment(\.activeMainTab) private var activeMainTab
    @State private var showingCarPlay = false
    @State private var projectionConflict = false
    private var instrumentVisible: Bool { activeMainTab == .mirror && !showingCarPlay }

    var body: some View {
        ZStack(alignment: .top) {
            if instrumentMounted {
                FullInstrumentRuntimeLink(hostVisible: instrumentVisible) {
                    guard ProjectionSessionGate.shared.owner == nil ||
                          ProjectionSessionGate.shared.owner == .carPlay else {
                        projectionConflict = true
                        return
                    }
                    showingCarPlay = true
                }
                .padding(.bottom, 76)
                .opacity(showingCarPlay ? 0 : 1)
                .allowsHitTesting(!showingCarPlay)
                .accessibilityHidden(showingCarPlay)
            }

            // Retain exactly one original MirrorView, even before the first
            // instrument visit, to preserve its auto-start and scene observers.
            VStack(spacing: 0) {
                HStack {
                    Button {
                        showingCarPlay = false
                    } label: {
                        Label("仪表", systemImage: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, BentoTokens.pageInset)
                MirrorView(onRevealCarPlay: {
                    showingCarPlay = true
                    onRevealCarPlay()
                })
            }
            .background(BentoTokens.canvas)
            .opacity(showingCarPlay ? 1 : 0)
            .allowsHitTesting(showingCarPlay)
            .accessibilityHidden(!showingCarPlay)
        }
        .onChange(of: instrumentVisible, initial: true) { _, visible in
            AppDelegate.setInstrumentRotationAllowed(visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Polaris.host.openInstrumentThemes"))) { _ in
            showingCarPlay = false
        }
        .alert("请先停止原生仪表投屏", isPresented: $projectionConflict) {
            Button("确定", role: .cancel) {}
        } message: {
            Text("等待当前投屏连接释放后再进入 CarPlay。")
        }
    }
}
#endif
