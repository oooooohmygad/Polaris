import SwiftUI
#if POLARIS_FULL_RUNTIME
import PolarisInstrumentRuntime
#endif

/// Polaris-owned entry rows. The host retains the single sheet route and its order.
struct PolarisAuthorRewardEntry: View {
    let onOpen: () -> Void

    var body: some View {
        AppleProSettingsLink(title: "赞赏作者", subtitle: "自愿支持 · 微信赞赏",
                             symbol: "heart", accent: AppleProColors.action, action: onOpen)
    }
}

#if POLARIS_FULL_RUNTIME
struct PolarisDiagnosticLogsEntry: View {
    let onOpen: () -> Void

    var body: some View {
        AppleProSettingsLink(title: "诊断日志", subtitle: "全软件运行日志 · 查看、脱敏与导出",
                             symbol: "doc.text.magnifyingglass", action: onOpen)
    }
}

struct PolarisDiagnosticLogsSheet: View {
    @EnvironmentObject private var instrumentRuntime: SharedInstrumentDeviceRuntime
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            if let session = instrumentRuntime.session {
                PolarisInstrumentDiagnosticLogs(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { onClose() }
                    } }
            }
        }
        .presentationDetents([.large])
    }
}
#endif
