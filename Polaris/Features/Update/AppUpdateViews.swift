import SwiftUI
import UIKit

// MARK: - 设置页入口行（并入「我的」页分组卡，不再自带卡片壳）

struct UpdateEntryCard: View {
    @ObservedObject private var updater = AppUpdateService.shared
    let onOpen: () -> Void

    private var subtitle: String {
        switch updater.phase {
        case .available(let manifest):
            return "发现新版本 · 构建号 \(manifest.build)"
        case .downloading(_, let received, let total):
            return "下载中 \(ByteCountFormatter.string(fromByteCount: received, countStyle: .file))/\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        case .downloaded:
            return "已下载，待安装"
        case .checking:
            return "正在检查更新…"
        case .failed(let reason):
            return "检查失败：\(reason)"
        case .upToDate:
            return "已是最新版本"
        case .idle:
            return "当前构建号 \(AppUpdateService.installedBuild) · 点按检查"
        }
    }

    private var hasNew: Bool {
        if case .available = updater.phase { return true }
        if case .downloaded = updater.phase { return true }
        return false
    }

    var body: some View {
        Button {
            onOpen()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: hasNew ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(hasNew ? AppleProColors.charge : AppleProColors.action)
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("版本更新")
                        .scaledFont(17)
                        .foregroundStyle(Theme.label)
                    Text(subtitle)
                        .scaledFont(12)
                        .foregroundStyle(hasNew ? AppleProColors.charge : Theme.secondary)
                }
                Spacer(minLength: 4)
                if hasNew {
                    Text("NEW")
                        .scaledFont(11, weight: .bold, design: .rounded)
                        .foregroundStyle(AppleProColors.charge)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(AppleProColors.charge.opacity(0.12)))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 14)
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
        // 进入「我的」页自动检查一次（5 分钟节流；发现新版本/下载中不打断）
        .task { await updater.cardAutoCheckIfNeeded() }
    }
}

// MARK: - 更新页（设置页/全局弹窗共用）

/// GitHub 发布时间是 ISO8601（如 2026-12-01T13:37:59Z），裸显很难看；
/// 转本地时区「yyyy-MM-dd HH:mm」，解析不了就原样返回（兼容旧格式）。
func prettyReleaseDate(_ raw: String) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime]
    if let date = parser.date(from: raw) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
    return raw
}

/// 更新说明排版：把服务器清单里的纯文本渲染成「标题 / 圆点列表 / 提示块」，
/// 而不是一整团带换行的正文。服务器 notes 约定：
/// `·` 或 `-` 开头 = 条目；`提示`/`注意` 开头 = 提示块；`…：` 结尾 = 小标题。
struct UpdateNotesView: View {
    let notes: String
    var fontSize: CGFloat = 14
    /// 历史版本列表用紧凑模式：只放前 4 段
    var compact: Bool = false

    private enum Block {
        case title(String)
        case bullet(String)
        case hint(String)
        case body(String)
    }

    private var allBlocks: [Block] {
        notes
            .split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { raw -> Block? in
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { return nil }
                if let first = line.first, "·•-*".contains(first) {
                    let text = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                    return text.isEmpty ? nil : .bullet(text)
                }
                if line.hasPrefix("提示") || line.hasPrefix("注意") {
                    return .hint(line)
                }
                if line.hasSuffix("：") || line.hasSuffix(":") {
                    return .title(line)
                }
                return .body(line)
            }
    }

    private var blocks: [Block] {
        compact ? Array(allBlocks.prefix(4)) : allBlocks
    }

    var body: some View {
        let items = blocks
        let truncated = allBlocks.count > items.count
        VStack(alignment: .leading, spacing: compact ? 4 : 7) {
            ForEach(items.indices, id: \.self) { index in
                row(items[index], isFirst: index == 0)
            }
            if truncated {
                Text("更多见更新页")
                    .scaledFont(max(fontSize - 2, 11))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.top, 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func row(_ block: Block, isFirst: Bool) -> some View {
        switch block {
        case .title(let text):
            Text(text)
                .scaledFont(fontSize + 0.5, weight: .semibold)
                .foregroundStyle(Theme.label)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, isFirst ? 0 : 4)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle()
                    .fill(Theme.brand.opacity(0.65))
                    .frame(width: 4.5, height: 4.5)
                    .offset(y: -fontSize * 0.28)
                Text(text)
                    .scaledFont(fontSize)
                    .foregroundStyle(Theme.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 2)
        case .hint(let text):
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: fontSize - 1.5))
                    .foregroundStyle(AppleProColors.warning)
                    .offset(y: 1)
                Text(text)
                    .scaledFont(fontSize - 0.5)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppleProColors.warning.opacity(0.09))
            )
            .padding(.top, 2)
        case .body(let text):
            Text(text)
                .scaledFont(fontSize)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct UpdateSheet: View {
    @ObservedObject private var updater = AppUpdateService.shared
    /// 自动弹出的更新页带「稍后再说 / 忽略此版本」
    var automatic = false
    var close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var fileMissingHint = false

    /// 清单在检查到新版后全程保留（下载/下载完成阶段也展示版本信息）
    private var manifest: AppUpdateManifest? { updater.currentManifest }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    statusHeader
                    if let manifest { notesSection(manifest) }
                    actionSection
                    serverSection
                    historySection
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.groupedBackground)
            .navigationTitle(automatic ? "版本更新" : "检查更新")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        if automatic { AppUpdatePolicy().snooze() }
                        if let close { close() } else { dismiss() }
                    }
                }
            }
            .task { await updater.loadHistory() }
        }
    }

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            statusLabel
            // 对外版本号 v1.x 由 ship.py 每次发版自动递增，与构建号一一对应
            Text("当前安装 v\(AppUpdateService.installedVersion)（构建号 \(AppUpdateService.installedBuild)）")
                .scaledFont(13)
                .foregroundStyle(Theme.secondary)
            if let manifest {
                Text("最新版本 v\(manifest.version)（构建号 \(manifest.build)）· \(ByteCountFormatter.string(fromByteCount: manifest.size, countStyle: .file))")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(hasNew ? AppleProColors.charge : Theme.secondary)
            }
            if let date = manifest?.publishedAt, !date.isEmpty {
                Text("发布时间：\(prettyReleaseDate(date))")
                    .scaledFont(12)
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }

    private var hasNew: Bool {
        switch updater.phase {
        case .available, .downloading, .downloaded: return true
        default: return false
        }
    }

    private var statusLabel: some View {
        Group {
            switch updater.phase {
            case .idle:
                Label("点下方按钮检查更新", systemImage: "info.circle")
            case .checking:
                Label("正在检查更新…", systemImage: "hourglass")
            case .upToDate(let local, let remote):
                Label(local >= remote ? "已是最新版本" : "清单版本异常", systemImage: "checkmark.seal.fill")
            case .available(let manifest):
                Label(manifest.build > AppUpdateService.installedBuild ? "发现新版本" : "版本信息",
                      systemImage: "arrow.down.circle.fill")
            case .downloading(let progress, _, _):
                Label("正在下载 \(Int(progress * 100))%", systemImage: "arrow.down.circle")
            case .downloaded:
                Label("下载完成 · 校验通过", systemImage: "checkmark.circle.fill")
            case .failed:
                Label("检查失败", systemImage: "exclamationmark.triangle.fill")
            }
        }
        .scaledFont(15, weight: .semibold)
        .foregroundStyle(updater.phase.isFailure ? AppleProColors.warning : AppleProColors.action)
    }

    @ViewBuilder
    private func notesSection(_ manifest: AppUpdateManifest) -> some View {
        AppleCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.brand)
                    Text("更新说明")
                        .scaledFont(13, weight: .bold)
                        .foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                }
                UpdateNotesView(notes: manifest.notes, fontSize: 14)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        VStack(spacing: 10) {
            switch updater.phase {
            case .idle, .upToDate:
                Button { Task { await updater.manualCheck() } } label: {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                }
                .buttonStyle(UpdatePrimaryStyle())
            case .checking:
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
            case .available(let manifest):
                Button { updater.startDownload() } label: {
                    Label("下载更新 · \(ByteCountFormatter.string(fromByteCount: manifest.size, countStyle: .file))",
                          systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                }
                .buttonStyle(UpdatePrimaryStyle())
                // 服务器随时可能再发新版：发现新版本状态下也要能重新检测
                Button { Task { await updater.manualCheck() } } label: {
                    Label("重新检测", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(UpdateSecondaryStyle())
            case .downloading(let progress, _, _):
                VStack(spacing: 8) {
                    ProgressView(value: progress)
                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(Double(progress) * Double(currentSize)), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: currentSize, countStyle: .file))")
                        .scaledFont(12, design: .rounded)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondary)
                }
                .padding(.vertical, 6)
                Button("取消下载", role: .cancel) { updater.cancelDownload() }
                    .buttonStyle(UpdateSecondaryStyle())
            case .downloaded(let fileURL, _):
                Button {
                    guard FileManager.default.fileExists(atPath: fileURL.path) else {
                        fileMissingHint = true
                        return
                    }
                    SystemSheetPresenter.share([fileURL])
                } label: {
                    Label("打开或分享 IPA", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                }
                .buttonStyle(UpdatePrimaryStyle())
                Button {
                    guard FileManager.default.fileExists(atPath: fileURL.path) else {
                        fileMissingHint = true
                        return
                    }
                    fileMissingHint = false
                    SystemSheetPresenter.exportFile(at: fileURL)
                } label: {
                    Label("保存到文件", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(UpdateSecondaryStyle())
                if fileMissingHint {
                    // 下载件落在 tmp/，系统随时可能清理；没了就别弹空白 sheet，明说原因
                    Text("下载文件已被系统清理，点「重新检测」重新下载即可。")
                        .scaledFont(12)
                        .foregroundStyle(AppleProColors.danger)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                // 已下载状态下服务器又发了新版：重新检测后按新构建号重新下载
                Button { Task { await updater.manualCheck() } } label: {
                    Label("重新检测", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(UpdateSecondaryStyle())
                Text("IPA 未签名，请分享给签名工具（爱思助手/SideStore 等）签名安装。")
                    .scaledFont(12)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            case .failed(let reason):
                Text(reason)
                    .scaledFont(13)
                    .foregroundStyle(AppleProColors.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { Task { await updater.manualCheck() } } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                }
                .buttonStyle(UpdatePrimaryStyle())
            }
            if automatic {
                Button("下次再说") {
                    AppUpdatePolicy().snooze()
                    finish()
                }
                .buttonStyle(UpdateSecondaryStyle())
                Button("此版本不再提醒") {
                    if let build = manifest?.build { AppUpdatePolicy().ignore(build: build) }
                    finish()
                }
                .buttonStyle(UpdateSecondaryStyle())
            }
        }
    }

    private var currentSize: Int64 {
        switch updater.phase {
        case .downloading(_, _, let total): return max(1, total)
        case .available(let m): return m.size
        default: return 1
        }
    }

    /// 历史版本与更新内容（服务器 history.json；拉不到时整段不显示）
    @ViewBuilder
    private var historySection: some View {
        if !updater.history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("历史版本")
                    .scaledFont(13, weight: .bold)
                    .foregroundStyle(Theme.secondary)
                AppleCard(padding: EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14)) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(updater.history, id: \.build) { entry in
                            historyRow(entry)
                            if entry.build != updater.history.last?.build {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func historyRow(_ entry: AppUpdateManifest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("v\(entry.version)")
                    .scaledFont(15, weight: .bold, design: .rounded)
                    .foregroundStyle(Theme.label)
                Text("构建号 \(entry.build)")
                    .scaledFont(12, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
                if entry.build == AppUpdateService.installedBuild {
                    Text("当前")
                        .scaledFont(11, weight: .bold)
                        .foregroundStyle(Theme.brand)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Theme.brand.opacity(0.12)))
                }
                if entry.build == manifest?.build {
                    Text("最新")
                        .scaledFont(11, weight: .bold)
                        .foregroundStyle(AppleProColors.charge)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AppleProColors.charge.opacity(0.12)))
                }
                Spacer(minLength: 0)
                if let date = entry.publishedAt, !date.isEmpty {
                    Text(prettyReleaseDate(date))
                        .scaledFont(11)
                        .foregroundStyle(Theme.tertiary)
                }
            }
            UpdateNotesView(notes: entry.notes, fontSize: 12.5, compact: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("更新源")
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(Theme.secondary)
            Link("GitHub · Polaris Releases", destination: URL(string: "https://github.com/oooooohmygad/Polaris/releases")!)
                .scaledFont(13, weight: .semibold)
                .foregroundStyle(Theme.brand)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
        }
        .padding(.top, 6)
    }

    private func finish() {
        if let close { close() } else { dismiss() }
    }
}

extension AppUpdateService.Phase {
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }
}

// MARK: - 按钮样式

struct UpdatePrimaryStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(15, weight: .bold)
            .foregroundStyle(AppleProColors.onAction)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.brand.opacity(configuration.isPressed ? 0.8 : 1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct UpdateSecondaryStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaledFont(14, weight: .semibold)
            .foregroundStyle(Theme.brand)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.brand.opacity(0.1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

// MARK: - 系统分享 / 导出（命令式 present）

/// iOS 26 起，SwiftUI `.sheet` 里嵌 UIActivityViewController /
/// UIDocumentPickerViewController 会整块白屏：系统把分享/文档面板改成
/// 锚定 popover（iPhone 上也一样），SwiftUI 的 sheet 桥接层接不住这类 VC
/// （「保存到文件」「分享 IPA」双双白屏的实测根因）。
/// 改成拿 key window 最顶层 UIViewController 直接 present，各系统版本通用。
@MainActor
enum SystemSheetPresenter {
    /// 分享任意内容（文件 URL / 图片等）
    static func share(_ items: [Any]) {
        present(UIActivityViewController(activityItems: items, applicationActivities: nil))
    }

    /// 「保存到文件」导出面板（asCopy: 用户选哪儿就复制到哪儿）
    static func exportFile(at url: URL) {
        present(UIDocumentPickerViewController(forExporting: [url], asCopy: true))
    }

    private static func present(_ controller: UIViewController) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              var top = window.rootViewController else { return }
        // 更新页/捐赠页本身是弹出的 sheet：一路走到最顶层再 present，面板才会盖在它上面
        while let next = top.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        // iOS 26 在 iPhone 上也给分享面板配 popover 锚点：锚到最顶层视图中心
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY,
                                        width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }
}
