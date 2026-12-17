#if canImport(NinebotDashCore)
import SwiftUI
import NinebotDashCore

/// Original navigation sheet entry; no additional application tab.
@MainActor
struct DashboardNavigationSheet: View {
    @StateObject private var model = DashboardNavigationStore()
    @ObservedObject private var selectedRoute = DashboardSelectedRoute.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var key = ""
    @State private var query = ""
    @State private var selected = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: BentoTokens.spacing) {
                    if let route = selectedRoute.route {
                        DashboardReferenceGroup(title: "当前导航预览") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(route.destinationName).font(.subheadline.weight(.medium))
                                Button("结束导航预览", role: .destructive) { selectedRoute.clear() }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(BentoTokens.cardInset)
                        }
                    }
                    DashboardReferenceGroup(title: "目的地") {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("搜索目的地", text: $query).textFieldStyle(.roundedBorder)
                                .submitLabel(.search).onSubmit { model.search(query) }
                            Button("搜索") { model.search(query) }
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                                .disabled(!model.keyConfigured || model.busy || model.locating)
                            Text(model.status).font(.caption).foregroundStyle(BentoTokens.secondary)
                            if model.busy || model.locating { ProgressView() }
                            ForEach(model.results) { poi in
                                Button { model.select(poi); selected = 0 } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(poi.name).font(.subheadline.weight(.medium))
                                        Text(poi.subtitle).font(.caption).foregroundStyle(BentoTokens.secondary)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(model.busy || model.locating)
                            }
                            if let dest = model.destination {
                                Divider()
                                Text("目的地：\(dest.name)").font(.subheadline.weight(.semibold))
                                Button(model.originReady ? "重新获取起点" : "获取当前位置作为起点") { model.requestOrigin() }
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                    .disabled(model.busy || model.locating)
                                Text("仅在主动获取后使用定位；规划时起点会发送给高德。").font(.caption)
                                Button("规划路线") { selected = 0; model.plan() }
                                    .buttonStyle(.borderedProminent).tint(BentoTokens.accentFill)
                                    .foregroundStyle(BentoTokens.coloredInk)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                    .disabled(!model.originReady || model.busy || model.locating || !model.keyConfigured)
                            }
                        }.padding(BentoTokens.cardInset)
                    }
                    if !model.routes.isEmpty {
                        DashboardReferenceGroup(title: "路线方案") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Array(model.routes.enumerated()), id: \.offset) { i, route in
                                    Button { selected = i } label: {
                                        HStack {
                                            Image(systemName: selected == i ? "checkmark.circle.fill" : "circle")
                                            VStack(alignment: .leading) {
                                                Text(String(format: "方案 %d · %.1f km", i+1, route.totalDistanceMeters / 1000))
                                                Text(String(format: "预计 %.0f 分钟", route.totalDurationSeconds / 60))
                                                    .font(.caption).foregroundStyle(BentoTokens.secondary)
                                                Text(route.viaRoadsSummary).font(.caption).lineLimit(2)
                                            }
                                            Spacer()
                                        }.foregroundStyle(BentoTokens.text).padding(6)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selected == i ? .isSelected : [])
                                }
                                let route = model.routes[min(selected, model.routes.count - 1)]
                                Text("路线预览").font(.subheadline.weight(.semibold))
                                ForEach(Array(route.steps.prefix(80).enumerated()), id: \.offset) { _, step in
                                    Text(step.instruction).font(.caption)
                                }
                                Button("应用路线到手机预览") {
                                    selectedRoute.select(route)
                                    dismiss()
                                }.buttonStyle(.borderedProminent).tint(BentoTokens.accentFill)
                                    .foregroundStyle(BentoTokens.coloredInk)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                Text("在主题页选择高德导航查看实时定位匹配。仅开发验证，不作为正式骑行导航；偏航需重新规划，不支持车机导航投屏。").font(.caption)
                                    .foregroundStyle(BentoTokens.secondary)
                            }.padding(BentoTokens.cardInset)
                        }
                    }
                    DashboardReferenceGroup(title: "出行偏好") {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("骑行方式", selection: $model.mode) {
                                ForEach(NavigationTravelMode.allCases) { mode in Text(mode.shortLabel).tag(mode) }
                            }.pickerStyle(.segmented).disabled(model.busy || model.locating)
                            if model.mode == .motorcycle {
                                Text("上游采用避高速驾车算路近似摩托车路线，不保证适合摩托车通行，请遵守当地限行规定。")
                                    .font(.caption).foregroundStyle(BentoTokens.secondary)
                            }
                        }.padding(BentoTokens.cardInset)
                    }
                    DashboardReferenceGroup(title: "高德地图 Key") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(model.keyConfigured ? "已配置个人 Web 服务 Key" : "请配置自己的高德 Web 服务 Key")
                                .font(.subheadline)
                            SecureField("Web 服务 Key", text: $key)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.roundedBorder)
                            Button("验证并保存") { model.validateAndSave(key); key = "" }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .disabled(key.isEmpty || model.busy || model.locating)
                            if model.keyConfigured {
                                Button("清除 Key", role: .destructive) { model.clearKey() }.disabled(model.busy || model.locating)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            Text("验证会调用高德地点搜索和测试路线服务。Key 仅存本机 Keychain，不写入日志或仓库。")
                                .font(.caption).foregroundStyle(BentoTokens.secondary)
                        }.padding(BentoTokens.cardInset)
                    }
                }.padding(BentoTokens.pageInset)
            }
            .background(BentoTokens.canvas)
            .foregroundStyle(BentoTokens.text)
            .tint(BentoTokens.actionInk)
            .navigationTitle("高德骑行导航").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .onChange(of: model.mode) { _, _ in model.clearRoutes(); selected = 0 }
        .onChange(of: scene) { _, value in if value == .background { model.cancel(); selectedRoute.clear(); key = "" } }
        .onDisappear { model.cancel(); key = "" }
    }
}
#endif
