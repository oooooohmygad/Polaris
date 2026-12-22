import SwiftUI

/// 电岭计量的通信诊断页，显示连接进度和通信记录。
/// 官方协议是服务器中介密钥交换，token 不可省（vendor.js 逆向 + 401 实测双实锤）。
struct DLMeterDetailView: View {
    @ObservedObject var store: DLMeterStore

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                AppleCard(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("连接进度")
                            .font(Theme.headline)
                            .foregroundStyle(Theme.label)
                        Text(phaseText)
                            .font(.system(size: 14))
                            .foregroundStyle(store.phase == .ready ? Theme.green : Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let error = store.lastError, !error.isEmpty {
                            Text(error)
                                .font(Theme.caption)
                                // 就绪状态下仍显示错误：实时数据解析失败这类「连上但无数据」的情况
                                // 之前被 phase != .ready 条件吞掉，用户只看到没数据不知道为什么
                                .foregroundStyle(store.phase == .ready ? Theme.secondary : Theme.red)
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
        .navigationTitle("电岭通信诊断")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var phaseText: String {
        switch store.phase {
        case .idle: return "还没开始协商"
        case .handshaking: return "正在与电岭服务器协商密钥"
        case .ready: return "密钥已就绪，正在读取实时数据"
        case .failed(let text): return text
        }
    }
}

/// 抓包得到的请求头登录 token。保存后立刻重新向电岭服务器换密钥。
/// 这是电岭官方协议的硬性要求：密钥交换必须由电岭服务器中介（设备 fc00 应答只有服务器能解）。
/// 内置获取引导：没保存过 token 时默认展开分步说明，抓包全程手机完成（Stream），不依赖电脑。
struct DLMeterTokenEditor: View {
    @ObservedObject var store: DLMeterStore
    @State private var draft = DLMeterProtocol.token
    @State private var showGuide = DLMeterProtocol.token.isEmpty

    private let guideSteps: [(String, String)] = [
        ("装抓包应用", "App Store 免费安装「Reqable」或「Stream」"),
        ("开始抓包", "首次按提示安装 CA 证书，并到 设置→通用→关于本机→证书信任设置 打开完全信任"),
        ("触发通信", "打开微信，进电岭小程序的设备页面"),
        ("复制 token", "回抓包工具停止抓包，找 bmssoc2.p.hiiyun.com 的请求，复制「请求头」里 token 的值"),
        ("粘贴保存", "回到本页粘贴，点「保存并重试」"),
    ]

    var body: some View {
        AppleCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("电岭登录 token")
                    .font(Theme.headline)
                    .foregroundStyle(Theme.label)
                TextField("粘贴 token", text: $draft)
                    .font(.system(size: 13, design: .monospaced))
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
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.label)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Theme.surfaceAlt, in: Capsule())
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    Button {
                        store.useToken(draft)
                        showGuide = false
                    } label: {
                        Text("保存并重试")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Theme.brand, in: Capsule())
                    }
                    .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer(minLength: 0)
                    if store.hasToken {
                        Button {
                            draft = ""
                            store.useToken("")
                            showGuide = true
                        } label: {
                            Text("清除")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.red)
                        }
                        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
                    }
                }
                guideSection
            }
        }
    }

    /// 获取引导：细边框区块，纯文字步骤，无装饰。
    @ViewBuilder
    private var guideSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showGuide.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("怎么获取 token")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Image(systemName: showGuide ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                    Spacer(minLength: 0)
                    if store.hasToken {
                        Text("已保存，报「请登录」时重抓")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showGuide {
                Text("手机上就能完成，不需要电脑。token 在请求头里，不在页面内容里。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .padding(.top, 10)
                ForEach(guideSteps.indices, id: \.self) { index in
                    let step = guideSteps[index]
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 20, height: 20)
                            .background(Theme.surfaceAlt, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.0)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.label)
                            Text(step.1)
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 12)
                }
                Text("token 绑定官方小程序的账号（设备也要绑在同一个账号下）；哪天电岭报「请登录/401」，重新抓一次贴进来即可。token 只保存在本机。")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
            }
        }
        .padding(.top, 12)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.separator)
                .frame(height: 1)
        }
    }
}
