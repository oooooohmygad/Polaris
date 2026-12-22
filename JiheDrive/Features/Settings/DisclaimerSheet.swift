import SwiftUI

/// 免责声明展示页：登录页与「我的」页均可打开。
/// 内容与仓库根目录 DISCLAIMER.md 保持一致，改声明时两边同步。
/// 版式：全文一体（单卡承载，章节间只用细分隔线），不再一章一块卡片。
struct DisclaimerSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetShell(
            title: "免责声明",
            subtitle: "使用前必读",
            onClose: { dismiss() }
        ) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    AppleCard(padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                        VStack(alignment: .leading, spacing: 0) {
                            introBlock
                            ForEach(DisclaimerContent.sections) { section in
                                HairLine()
                                    .padding(.vertical, 14)
                                sectionBlock(section)
                            }
                        }
                    }

                    Text("最后更新：2026-12-03")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 4)
                .padding(.bottom, 32)
            }
        }
        .sheetChrome(detents: [.large])
    }

    // MARK: - 一体化内容块

    private var introBlock: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "book.pages.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.brand)
                .padding(.top, 2)
            markdownText(DisclaimerContent.intro)
                .font(.system(size: 13))
                .foregroundStyle(Theme.label)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sectionBlock(_ section: DisclaimerContent.Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: section.highlight ? "exclamationmark.shield.fill" : "checkmark.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(section.highlight ? Theme.orange : Theme.brand)
                Text(section.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(section.highlight ? Theme.orange : Theme.label)
            }

            ForEach(section.lines, id: \.self) { line in
                markdownText(line)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 支持 **加粗** 行内标记，其余按纯文本渲染
    private func markdownText(_ raw: String) -> Text {
        if let attr = try? AttributedString(
            markdown: raw,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(raw)
    }
}

/// 声明内容（与 DISCLAIMER.md 同源）
private enum DisclaimerContent {
    struct Section: Identifiable {
        let title: String
        let highlight: Bool
        let lines: [String]
        var id: String { title }
    }

    static let intro = """
        在下载、安装或以任何方式使用「ride智行」（以下简称"本应用"或"本项目"）之前，请仔细阅读并充分理解本声明。**您一旦下载、安装或使用本应用，即视为已阅读、理解并同意接受本声明全部内容。**如您不同意本声明的任何条款，请立即停止使用并删除本应用。
        """

    static let sections: [Section] = [
        Section(
            title: "一、项目性质",
            highlight: false,
            lines: [
                "1. 本项目为**个人开发、仅供学习交流的非官方第三方工具**，与任何第三方服务平台的官方运营方及其关联公司（以下简称\"官方\"）**无任何隶属、合作、授权或认可关系**。",
                "2. 本项目不参与官方任何业务的运营，不代官方提供服务，亦不代表官方立场。"
            ]
        ),
        Section(
            title: "二、账号与封号风险（重点）",
            highlight: true,
            lines: [
                "1. 使用本应用需要登录您本人的官方账号。**通过非官方方式访问官方服务，存在被平台风控、限制功能、清除积分、奖励失效乃至封禁账号的潜在风险。**",
                "2. **上述一切风险及由此产生的任何后果，均由使用者本人自行承担，与开发者无关。**开发者不具备也无法协助任何形式的申诉、恢复或赔偿。",
                "3. 开启\"自动签到与社区任务\"等自动化功能前，应用会进行二次确认；确认开启即表示您已知晓并接受上述风险。"
            ]
        ),
        Section(
            title: "三、不提供任何担保",
            highlight: false,
            lines: [
                "1. 本应用按\"现状\"提供，**不作任何明示或默示的担保**，包括但不限于可用性、准确性、稳定性、适销性及不侵权担保。",
                "2. 在法律允许的最大范围内，**对于因使用或无法使用本应用而产生的任何直接、间接、附带或后果性损失**（包括但不限于数据丢失、账号损失、设备故障、时间损失等），开发者均不承担责任。"
            ]
        ),
        Section(
            title: "四、数据与隐私",
            highlight: false,
            lines: [
                "1. 本项目不设自有服务器。登录凭据与个人数据仅保存在您本人设备的本地（Keychain / UserDefaults / App Group），**不会上传至开发者或任何第三方**。",
                "2. 请妥善保管设备与账号凭据；因设备丢失、越狱、自行重签安装包等原因导致的凭据泄露，由使用者自行负责。"
            ]
        ),
        Section(
            title: "五、使用规范",
            highlight: false,
            lines: [
                "1. 本应用仅供个人学习交流，**禁止用于商业用途，禁止二次分发牟利**。",
                "2. 严禁将本应用用于任何违反法律法规、平台用户协议或损害他人权益的用途；由此产生的一切责任由使用者自行承担。",
                "3. 骑行时请遵守交通法规，专注驾驶，勿在骑行中操作手机。"
            ]
        ),
        Section(
            title: "六、侵权处理",
            highlight: false,
            lines: [
                "本项目尊重官方的知识产权。若官方认为本项目的某些实现侵犯其权益，请通过仓库 Issue 或其他渠道联系，**核实后将第一时间下线相关功能或删除本项目**。"
            ]
        ),
        Section(
            title: "七、其他",
            highlight: false,
            lines: [
                "1. 本声明未尽事宜，参照中华人民共和国相关法律法规执行。",
                "2. 开发者保留随时更新本声明的权利，更新后在本仓库发布，不另行通知；继续使用视为接受更新后的内容。"
            ]
        )
    ]
}
