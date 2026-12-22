import SwiftUI
import UIKit

// MARK: - 设备详情页通用工具栏与弹层（本富充电器 / 速牛计量共用）

extension View {
    func deviceDetailActions<Actions: View>(
        isVisible: Bool = true,
        @ViewBuilder _ actions: @escaping () -> Actions
    ) -> some View {
        toolbar {
            if isVisible {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        actions()
                    } label: {
                        Label("设备操作", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .menuOrder(.fixed)
                    .accessibilityLabel("设备操作")
                }
            }
        }
    }
}

struct DevicePollingAction: View {
    let isPolling: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(
                isPolling ? "暂停刷新" : "恢复刷新",
                systemImage: isPolling ? "pause.circle" : "play.circle"
            )
        }
    }
}

struct DeviceCommunicationLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    let logs: [String]

    var body: some View {
        NavigationStack {
            Group {
                if logs.isEmpty {
                    ContentUnavailableView("暂无通信记录", systemImage: "doc.text.magnifyingglass")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(logs.indices, id: \.self) { index in
                                Text(logs[index])
                                    .scaledFont(11, design: .monospaced)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.page)
                    }
                }
            }
            .background(Theme.groupedBackground)
            .navigationTitle("通信日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = logs.joined(separator: "\n")
                        copied = true
                    }
                    .disabled(logs.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: logs) { _, _ in copied = false }
        }
    }
}
