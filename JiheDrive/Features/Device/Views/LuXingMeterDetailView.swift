import SwiftUI

/// 陆行计量的专属子页：主界面已用保护板版式显示电量，这里只放轮询状态和通信记录。
/// 陆行是 FC03 直读，没有校准/写操作概念。
struct LuXingMeterDetailView: View {
    @ObservedObject var store: LuXingMeterStore

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                AppleCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("轮询状态")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        Text(statusText)
                            .font(.system(size: 14))
                            .foregroundStyle(store.snapshot != nil && store.lastError == nil ? Theme.green : Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let error = store.lastError, !error.isEmpty {
                            Text(error)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                AppleCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("通信记录")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        if store.logs.isEmpty {
                            Text("打开调试后，这里显示块轮询和读数记录。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                        } else {
                            ForEach(store.logs.indices, id: \.self) { index in
                                Text(store.logs[index])
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(Theme.groupedBackground)
        .navigationTitle("陆行通信诊断")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var statusText: String {
        if let snap = store.snapshot, !snap.isStale {
            return "FC03 轮询中，实时数据 \(snap.statusText)（0.3 秒节拍，4 块轮转）"
        }
        if let error = store.lastError, !error.isEmpty { return error }
        return store.isPolling ? "正在轮询寄存器块（一次一条请求，3 秒超时跳块）" : "轮询已暂停"
    }
}
