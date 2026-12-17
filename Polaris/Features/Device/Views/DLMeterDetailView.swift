import SwiftUI

/// 达锂计量的专属页：主界面已经用保护板版式显示电量，这里只放握手进度和通信记录。
struct DLMeterDetailView: View {
    @ObservedObject var store: DLMeterStore

    var body: some View {
        ScrollView(showsIndicators: false) {
            AppleProDeviceDetailStack(bottom: 48) {
                AppleProDeviceSection(title: "连接配置")
                DLMeterTokenEditor(store: store)
                AppleCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("连接进度")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        Text(phaseText)
                            .scaledFont(14)
                            .foregroundStyle(store.phase == .ready ? AppleProColors.charge : Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let error = store.lastError, store.phase != .ready {
                            Text(error)
                                .font(Theme.caption)
                                .foregroundStyle(AppleProColors.danger)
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
                            Text("打开调试后，这里显示握手和读数记录。")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.tertiary)
                        } else {
                            ForEach(store.logs.indices, id: \.self) { index in
                                Text(store.logs[index])
                                    .scaledFont(11, design: .monospaced)
                                    .foregroundStyle(Theme.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
        .background(Theme.groupedBackground)
        .navigationTitle("达锂计量")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var phaseText: String {
        switch store.phase {
        case .idle: return "还没开始协商"
        case .handshaking: return "正在和服务器交换密钥，通过后才读电量"
        case .ready: return "密钥已就绪，正在读取实时数据"
        case .failed(let text): return text
        }
    }
}

/// 抓包得到的请求头登录 token。保存后立刻重新向达锂服务器换密钥。
struct DLMeterTokenEditor: View {
    @ObservedObject var store: DLMeterStore
    @State private var draft = DLMeterProtocol.token

    var body: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("达锂登录 token")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                Text("把抓包工具里请求头的 token 粘贴到这里。换连接密钥时会带上，只保存在本机。")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("粘贴 token", text: $draft)
                    .scaledFont(13, design: .monospaced)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(Theme.surfaceAlt, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack(spacing: 10) {
                    Button {
                        if let text = UIPasteboard.general.string {
                            draft = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Text("粘贴")
                            .scaledFont(13, weight: .semibold)
                            .foregroundStyle(Theme.label)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Theme.surfaceAlt, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    Button {
                        store.useToken(draft)
                    } label: {
                        Text("保存并重试")
                            .scaledFont(13, weight: .bold)
                            .foregroundStyle(AppleProColors.onAction)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Theme.brand, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer(minLength: 0)
                    if store.hasToken {
                        Button {
                            draft = ""
                            store.useToken("")
                        } label: {
                            Text("清除")
                                .scaledFont(13, weight: .semibold)
                                .foregroundStyle(AppleProColors.danger)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    }
                }
            }
        }
    }
}
