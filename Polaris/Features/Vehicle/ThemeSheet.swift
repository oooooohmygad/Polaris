import PhotosUI
import SwiftUI
import UIKit

/// 打开面板时优先定位到哪一段
enum ThemeFocus {
    case none
    case theme
}

struct ThemeSheet: View {
    @State private var clearConfirm = false
    var focus: ThemeFocus = .none

    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var wallpaperStore: WallpaperStore
    @EnvironmentObject private var videoStore: VideoBackdropStore
    @Environment(\.dismiss) private var dismiss

    @State private var videoItem: PhotosPickerItem?
    @State private var photoItem: PhotosPickerItem?
    @State private var working: String?

    /// 两列固定比例，避免三列 + scaledToFill 把格子撑乱
    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        SheetShell(title: "车辆背景", onClose: { dismiss() }) {
            ScrollViewReader { reader in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    SectionHeader("我的")
                    mineCard

                    SectionHeader("动态视频主题")
                        .id("theme")
                    LazyVGrid(columns: columns, spacing: 12) {
                        defaultThemeCell
                        ForEach(VehicleThemeCatalog.videoThemes) { theme in
                            videoThemeCell(theme)
                        }
                    }

                    if let error = videoStore.errorText {
                        SoftBanner(text: error, icon: "exclamationmark.triangle.fill", tone: AppleProColors.warning)
                            .padding(.top, 14)
                    }
                }
                .padding(.horizontal, Theme.page)
                .padding(.bottom, 32)
            }
            .onAppear {
                guard focus == .theme else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    withAnimation(Motion.gated(Motion.spring)) {
                        reader.scrollTo("theme", anchor: .top)
                    }
                }
            }
            }
        }
        .sheetChrome()
    }

    // MARK: - 我的

    private var mineCard: some View {
        VStack(spacing: 0) {
            PhotosPicker(selection: $videoItem, matching: .videos, photoLibrary: .shared()) {
                mediaRow(
                    icon: "video.fill",
                    title: "我的视频",
                    detail: videoStore.hasVideo ? "已设置" : "未设置",
                    active: themeStore.selectedID == ThemeStore.videoID,
                    busy: working == "video"
                )
            }
            .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))

            HairLine(inset: 54)

            PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                mediaRow(
                    icon: "photo.fill",
                    title: "我的照片",
                    detail: wallpaperStore.hasWallpaper ? "已设置" : "未设置",
                    active: themeStore.selectedID == ThemeStore.photoID,
                    busy: working == "photo"
                )
            }
            .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))

            if videoStore.hasVideo || wallpaperStore.hasWallpaper {
                HairLine(inset: 54)

                Button {
                    clearConfirm = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "trash")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(AppleProColors.danger)
                            .frame(width: 22)
                        Text("清除我的素材")
                            .scaledFont(15)
                            .foregroundStyle(AppleProColors.danger)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.99, brightness: 0))
                .confirmationDialog(
                    "清除我的素材？",
                    isPresented: $clearConfirm,
                    titleVisibility: .visible
                ) {
                    Button("清除视频和照片", role: .destructive) {
                        videoStore.clear()
                        wallpaperStore.clear()
                        if themeStore.selectedID == ThemeStore.videoID || themeStore.selectedID == ThemeStore.photoID {
                            themeStore.select("")
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("会删除本机导入的车辆背景视频与照片，且无法恢复。")
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(Theme.surface)
        )
        .onChange(of: videoItem) { _, item in
            guard let item else { return }
            Task { await importVideo(item) }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await importPhoto(item) }
        }
    }

    private func mediaRow(icon: String, title: String, detail: String, active: Bool, busy: Bool) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Theme.brand.opacity(0.12))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.brand)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .scaledFont(15, weight: .medium)
                    .foregroundStyle(Theme.label)
                Text(detail)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            if busy {
                ProgressView().scaleEffect(0.7)
            } else if active {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 19))
                    .foregroundStyle(Theme.brand)
            } else {
                Text("选择")
                    .scaledFont(13, weight: .medium)
                    .foregroundStyle(Theme.brand)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 60)
        .contentShape(Rectangle())
    }

    // MARK: - 动态视频主题

    private var defaultThemeCell: some View {
        let selected = themeStore.selectedID.isEmpty
        return Button {
            withAnimation(Motion.gated(Motion.quick)) { themeStore.select("") }
            dismiss()
        } label: {
            themeTile(selected: selected, name: "默认") {
                ZStack {
                    Theme.surfaceAlt
                    Image(systemName: "circle.slash")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func videoThemeCell(_ theme: VehicleTheme) -> some View {
        let selected = themeStore.selectedID == theme.id
        return Button {
            withAnimation(Motion.gated(Motion.quick)) { themeStore.select(theme.id) }
        } label: {
            themeTile(selected: selected, name: theme.name, badge: "play.circle.fill") {
                ZStack {
                    LinearGradient(colors: theme.colors, startPoint: .top, endPoint: .bottom)
                    if let poster = theme.posterURL {
                        CachedRemoteImage(url: poster, contentMode: .fill)
                    }
                }
            }
        }
        .buttonStyle(PressableStyle(scale: 0.96, brightness: 0))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 封面放在固定比例盒子里再裁切，防止 LazyVGrid 被图片理想尺寸撑歪
    private func themeTile<Content: View>(
        selected: Bool,
        name: String,
        badge: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 6) {
            Color.clear
                .aspectRatio(1.24, contentMode: .fit)
                .overlay {
                    content()
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? Theme.brand : Color.clear, lineWidth: 2.4)
                )
                .overlay(alignment: .bottomLeading) {
                    if let badge {
                        Image(systemName: badge)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(AppleProColors.onAction, Theme.brand)
                            .padding(6)
                    }
                }

            Text(name)
                .scaledFont(12, weight: .medium)
                .foregroundStyle(selected ? Theme.brand : Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 导入

    private func importVideo(_ item: PhotosPickerItem) async {
        working = "video"
        defer { working = nil }
        do {
            guard let transfer = try await item.loadTransferable(type: VideoTransfer.self) else {
                videoStore.errorText = "读取视频失败，换一个试试"
                return
            }
            try await videoStore.save(from: transfer.url)
            try? FileManager.default.removeItem(at: transfer.url)
            withAnimation(Motion.gated(Motion.quick)) { themeStore.select(ThemeStore.videoID) }
        } catch {
            videoStore.errorText = error.localizedDescription
        }
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        working = "photo"
        defer { working = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else {
            return
        }
        wallpaperStore.save(image)
        withAnimation(Motion.gated(Motion.quick)) { themeStore.select(ThemeStore.photoID) }
    }
}
