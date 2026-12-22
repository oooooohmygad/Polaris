import SwiftUI
import UIKit

/// 捐赠 / 合作配置。
/// - alipayURL：支付宝收款码解码 URL，点击直跳转账页。
/// - douyinURL：抖音主页分享链接（v.douyin.com/… 或 www.douyin.com/user/…），
///   填入后「合作伙伴」点击直达主页；留空则复制抖音号并提示搜索。
/// - 微信赞赏 / 抖音合作码均无公开跳转协议，页内展示二维码，保存后到对应 App 扫码识别。
enum DonateConfig {
    static let alipayURL = "https://qr.alipay.com/fkx11615ev4yznfkzz6fff4"
    static let douyinURL = "https://v.douyin.com/eJGlfLIYxQw/?utm_campaign=client_share&app=aweme&utm_medium=ios&tt_from=more&utm_source=more"
    static let douyinID = "JBTing_"
    static let douyinName = "蒋不听_"
}

// MARK: - 我的页入口卡

/// 我的页赞赏入口卡：点击跳转到赞赏/合作页。
struct DonateEntryCard: View {
    let onOpen: () -> Void

    var body: some View {
        Button {
            onOpen()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "heart.circle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(hex: 0xF97316))
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("请开发者喝杯咖啡")
                        .font(.system(size: 17))
                        .foregroundStyle(Theme.label)
                    Text("施舍作者，加加油~")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 14)
        }
        .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
    }
}

// MARK: - 捐赠页

struct DonateView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var alipayReady: Bool {
        let url = DonateConfig.alipayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.lowercased().hasPrefix("http")
    }
    private var douyinReady: Bool {
        let url = DonateConfig.douyinURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.lowercased().hasPrefix("http")
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    heroCard
                    supportSlogan
                    qrGrid
                    partnerSection
                    thanksFooter
                }
                .padding(.horizontal, Theme.page)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("赞赏作者")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    // MARK: Hero 头卡（品牌渐变 + 装饰）

    private var heroCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(hex: 0xF97316), Color(hex: 0xC2410C)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            // 装饰：右上大圆 + 左下小圆，半透明玻璃感
            Circle()
                .fill(Color.white.opacity(0.10))
                .frame(width: 150, height: 150)
                .offset(x: 120, y: -60)
            Circle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 90, height: 90)
                .offset(x: -130, y: 70)
            Circle()
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
                .frame(width: 60, height: 60)
                .offset(x: 90, y: 60)

            VStack(spacing: 10) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Color.white.opacity(0.16), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                Text("请开发者喝杯咖啡吧")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)
                Text("心意随意，感谢你的支持")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
            }
            .padding(.vertical, 22)
        }
        .frame(maxWidth: .infinity)
        .shadow(color: Color(hex: 0xF97316).opacity(0.30), radius: 14, y: 6)
    }

    // MARK: 支持标语（头卡下方一句话）

    private var supportSlogan: some View {
        Text("如果它帮到了你，觉得效果不错，自愿打赏 请作者喝杯咖啡吧。")
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }

    // MARK: 两码一排（点按弹保存/分享；支付宝另带直跳按钮）

    private var qrGrid: some View {
        HStack(spacing: 12) {
            qrCard(
                title: "微信赞赏码",
                tint: Color(hex: 0x22C55E),
                icon: "weixin",
                qrName: "DonateWechatQR",
                foot: AnyView(
                    Text("点按保存 / 分享")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x22C55E))
                )
            )
            qrCard(
                title: "支付宝",
                tint: Color(hex: 0x1677FF),
                icon: "b.circle.fill",
                qrName: "DonateAlipayQR",
                foot: AnyView(
                    Button {
                        openAlipay()
                    } label: {
                        Label("立即转账", systemImage: "arrow.up.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color(hex: 0x1677FF)))
                    }
                    .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                    .accessibilityLabel("打开支付宝转账")
                )
            )
        }
    }

    private func qrCard(title: String, tint: Color, icon: String,
                        qrName: String, foot: AnyView) -> some View {
        AppleCard(padding: 12) {
            VStack(spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(title)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 0)
                }
                Button {
                    if let image = UIImage(named: qrName) {
                        SystemSheetPresenter.share([image])
                    }
                } label: {
                    Image(qrName)
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(width: 132, height: 132)
                        .padding(7)
                        .background(Color.white, in: qrTile)
                        .overlay(qrTile.strokeBorder(Color.black.opacity(0.07), lineWidth: 0.8))
                }
                .buttonStyle(PressableStyle(scale: 0.94, brightness: 0))
                .accessibilityLabel("\(title)二维码，点按保存或分享")
                foot
                    .frame(height: 22)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var qrTile: RoundedRectangle {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
    }

    // MARK: 合作 / 共创伙伴（抖音霓虹风卡片）

    /// 点击 = 复制抖音号 + 跳转抖音；不再放 42pt 二维码缩略图（太小扫不出也看不清）。
    private var partnerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("车友 · 合作伙伴")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 4)

            Button {
                openDouyin()
            } label: {
                HStack(spacing: 14) {
                    // 抖音霓虹徽标：音符 glyph 青/红错位（抖音品牌色），黑底圆
                    ZStack {
                        Circle()
                            .fill(Color(hex: 0x16161A))
                        Circle()
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        Image(systemName: "music.note")
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(Color(hex: 0x25F4EE))
                            .offset(x: -1.5, y: -1.5)
                        Image(systemName: "music.note")
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(Color(hex: 0xFE2857))
                            .offset(x: 1.5, y: 1.5)
                        Image(systemName: "music.note")
                            .font(.system(size: 23, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 56, height: 56)
                    .shadow(color: Color(hex: 0x25F4EE).opacity(0.25), radius: 8)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("抖音 · @\(DonateConfig.douyinName)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("关注")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(Color(hex: 0xFE2857)))
                        }
                        Text(douyinReady
                             ? "合作共创内容 · 点按直达主页并复制抖音号"
                             : "点按复制抖音号并跳转抖音搜索")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: copied ? "checkmark.circle.fill" : "arrow.up.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(copied ? AnyShapeStyle(Theme.green) : AnyShapeStyle(Color.white.opacity(0.55)))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [Color(hex: 0x121216), Color(hex: 0x0A0A0D)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                )
            }
            .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
        }
    }

    // MARK: 底部致谢

    private var thanksFooter: some View {
        Text("谢谢每一位支持的朋友，这是我继续更新的动力。")
            .font(.system(size: 11))
            .foregroundStyle(Theme.tertiary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
    }

    // MARK: 动作

    private func openAlipay() {
        let url = DonateConfig.alipayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard alipayReady, let link = URL(string: url) else { return }
        // 收款码 universal link：装了支付宝直跳转账页，没装进浏览器
        UIApplication.shared.open(link)
    }

    /// 点击 = 复制抖音号 → 跳转抖音：
    /// 1. 先复制抖音号（抖音启动会读剪贴板，弹出搜索提示即可一键搜到）；
    /// 2. 配置了主页链接用链接直达；否则拉抖音 App 搜索页（snssdk1233://search）；
    /// 3. 未装抖音回退网页搜索。
    private func openDouyin() {
        UIPasteboard.general.string = DonateConfig.douyinID
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }

        let id = DonateConfig.douyinID
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? id
        if douyinReady {
            let url = DonateConfig.douyinURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if let link = URL(string: url) {
                UIApplication.shared.open(link)
                return
            }
        }
        let appURL = URL(string: "snssdk1233://search?keyword=\(encoded)")
        let webURL = URL(string: "https://www.douyin.com/search/\(encoded)")
        if let appURL {
            // open() 对未注册 scheme 安全失败（completion ok=false），不需要 LSApplicationQueriesSchemes
            UIApplication.shared.open(appURL) { ok in
                if !ok, let webURL {
                    UIApplication.shared.open(webURL)
                }
            }
        } else if let webURL {
            UIApplication.shared.open(webURL)
        }
    }

}
