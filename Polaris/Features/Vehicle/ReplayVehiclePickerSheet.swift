import SwiftUI
import UIKit

/// 3D 车模选择面板。
///
/// 官方接口只给部分车型返回 3D 地址，其余车型（例如 AE4i Pro+）只有静态立绘。
/// 这里让用户直接挑一个官方车模来展示：选择结果同时作用于车辆首页主视觉和骑行回放 3D，
/// 两处共用同一份本地缓存文件。
struct ReplayVehiclePickerSheet: View {
    /// 当前选中的车模 id
    @Binding var selection: String
    let selectedPhotoID: String
    let onSelectPhoto: (String) -> Void
    let onReset: () -> Void
    /// 选中 3D 车模后立即通知外层，避免只写 UserDefaults 而首页状态不刷新
    let onSelectModel: (ReplayVehicleCatalog.Model) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var pendingID: String?
    @State private var downloadFailed = false

    var body: some View {
        NavigationStack {
            List {
                Button("使用当前车辆默认外观") {
                    onReset()
                    dismiss()
                }
                Section("2D 车图") {
                    if OfflineVehicleAssets.photos.isEmpty {
                        Text("可将车图素材包放入「文件」App 的 POLARIS / OfflineVehicleModels，再重开 App。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                    ForEach(OfflineVehicleAssets.photos) { asset in
                        Button {
                            onSelectPhoto(asset.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                if let image = UIImage(contentsOfFile: asset.file.path) {
                                    Image(uiImage: image).resizable().scaledToFit().frame(width: 54, height: 38)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    // 名称优先用清单里的 name，缺失时退回文件名，
                                    // 保证任何情况下都不会出现「有图无字」的行。
                                    Text(asset.name.isEmpty
                                         ? asset.file.deletingPathExtension().lastPathComponent
                                         : asset.name)
                                        .scaledFont(15, weight: .semibold)
                                        .foregroundStyle(Theme.label)
                                    if let note = asset.note, !note.isEmpty {
                                        Text(note)
                                            .scaledFont(12)
                                            .foregroundStyle(Theme.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                if asset.id == selectedPhotoID {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.brand)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(asset.id == selectedPhotoID ? .isSelected : [])
                    }
                }
                Section {
                    if downloadFailed {
                        Text("车模未能下载，请重试或选择本地车模。")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                    ForEach(ReplayVehicleCatalog.models) { model in
                        row(model)
                    }
                } header: {
                    Text("3D 车模")
                } footer: {
                    Text("优先使用本地素材。所选 3D 车模同时用于车辆首页与骑行回放。")
                }
            }
            .navigationTitle("车辆外观")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func row(_ model: ReplayVehicleCatalog.Model) -> some View {
        Button {
            choose(model)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.name)
                        .scaledFont(15, weight: .semibold)
                        .foregroundStyle(Theme.label)
                    Text("\(model.series) · \(model.finish) · \(model.sizeText)")
                        .scaledFont(12)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
                status(for: model)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == model.id ? .isSelected : [])
        .disabled(pendingID != nil)
    }

    @ViewBuilder
    private func status(for model: ReplayVehicleCatalog.Model) -> some View {
        if pendingID == model.id {
            ProgressView()
        } else if selection == model.id {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Theme.brand)
        } else if ReplayVehicleStore.cachedFile(for: model) != nil {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 16))
                .foregroundStyle(Theme.tertiary)
        } else {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 16))
                .foregroundStyle(Theme.tertiary)
        }
    }

    private func choose(_ model: ReplayVehicleCatalog.Model) {
        downloadFailed = false
        if ReplayVehicleStore.cachedFile(for: model) != nil {
            select(model)
            return
        }
        pendingID = model.id
        Task {
            let file = await ReplayVehicleStore.file(for: model)
            pendingID = nil
            if file != nil {
                select(model)
            } else {
                downloadFailed = true
            }
        }
    }

    private func select(_ model: ReplayVehicleCatalog.Model) {
        ReplayVehicleStore.select(model)
        selection = model.id
        onSelectModel(model)
        dismiss()
    }
}
