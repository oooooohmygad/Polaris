import SwiftUI

/// 续航自学习完整状态卡片（用于电池详情页与独立详情弹窗）。
/// 清晰呈现：启用状态、进度百分比、样本数、已学里程、当前生效来源（实测 / 官方回落）及 5 档速度桶明细。
struct RangeLearningStatusCard: View {
    @ObservedObject private var service = RangeLearningService.shared
    @ObservedObject private var keepAlive = RideLearningKeepAlive.shared
    /// 可选传入当前页的官方表显续航（km），未传时读取服务内缓存的车辆首页官方续航
    var officialRangeKmOverride: Int? = nil

    @State private var showBuckets = false
    @State private var confirmReset = false

    private var progress: RangeLearner.LearningProgress { service.progress }
    private var officialKm: Int { officialRangeKmOverride ?? service.officialRangeKm }
    private var hasAnySample: Bool {
        progress.totalSampleCount > 0 || progress.learnedEnergyKm > 0.05 || progress.learnedSOCKm > 0.05
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            progressBlock
            statsRow
            backgroundLearningRow
            bucketsDisclosure
            if hasAnySample {
                resetRow
            }
        }
        .padding(EdgeInsets(top: 15, leading: 16, bottom: 14, trailing: 16))
        .appleProCardSurface(radius: Theme.cardRadius)
        .confirmationDialog("重置当前车辆续航学习记录？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("清空并重新学习", role: .destructive) {
                service.resetCurrentVehicleLearning()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除该车辆已累计的速度桶能耗与里程样本，样本重新攒够前会自动使用官方续航。")
        }
    }

    // MARK: - 顶栏状态

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(progress.isReady ? Theme.green : Theme.brand)
                )
            VStack(alignment: .leading, spacing: 1) {
                Text("续航自学习")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.label)
                Text(progress.isReady ? progress.activeTrackTitle : "样本不足时自动使用官方续航")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
            }
            Spacer(minLength: 6)
            Text(progress.isReady ? "已启用实测" : "暂用官方")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(progress.isReady ? Theme.green : Theme.brand)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    (progress.isReady ? Theme.green : Theme.brand).opacity(0.12),
                    in: Capsule()
                )
        }
    }

    // MARK: - 进度条与百分比

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(progress.isReady ? "启用进度" : "学习进度")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Text("\(progress.progressPercent)%")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(progress.isReady ? Theme.green : Theme.brand)
                Text(progressDetailText)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.tertiary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Theme.surfaceAlt)
                    Capsule()
                        .fill(progress.isReady ? Theme.green : Theme.brand)
                        .frame(width: max(progress.progressRatio > 0 ? 6 : 0, geo.size.width * min(1, max(0, progress.progressRatio))))
                        .animation(.easeOut(duration: 0.25), value: progress.progressRatio)
                }
            }
            .frame(height: 6)
        }
    }

    private var progressDetailText: String {
        if progress.isReady {
            let totalKm = max(progress.learnedEnergyKm, progress.learnedSOCKm)
            return String(format: "· 累计 %.1f km", totalKm)
        }
        return String(format: "· %.1f / %.1f km（还差 %.1f km）",
                      min(progress.effectiveLearnedKm, progress.requiredKm),
                      progress.requiredKm,
                      progress.remainingKmToReady)
    }

    // MARK: - 三列样本指标

    private var statsRow: some View {
        HStack(spacing: 0) {
            statCell(
                title: "学习样本",
                value: "\(progress.totalSampleCount) 段",
                sub: sampleBreakdownText
            )
            Rectangle().fill(Theme.separator).frame(width: 1, height: 28)
            statCell(
                title: "已学里程",
                value: String(format: "%.1f km", max(progress.learnedEnergyKm, progress.learnedSOCKm)),
                sub: "\(progress.readyBucketCount)/\(progress.totalBucketCount) 速段就绪"
            )
            Rectangle().fill(Theme.separator).frame(width: 1, height: 28)
            statCell(
                title: progress.isReady ? "综合电耗" : "当前续航",
                value: rightMetricValue,
                sub: rightMetricSub
            )
        }
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var sampleBreakdownText: String {
        if progress.liveSampleCount > 0 && progress.cloudRideCount > 0 {
            return "实时\(progress.liveSampleCount) · 云端\(progress.cloudRideCount)"
        }
        if progress.liveSampleCount > 0 { return "实时采集 \(progress.liveSampleCount)" }
        if progress.cloudRideCount > 0 { return "云端行程 \(progress.cloudRideCount)" }
        return "骑行中自动采集"
    }

    private var rightMetricValue: String {
        if let wh = progress.effectiveWhPerKm {
            return String(format: "%.1f Wh", wh)
        }
        if let kpp = progress.effectiveKmPerPercent {
            return String(format: "%.2f km/%%", kpp)
        }
        if let km = service.displayRangeKm, km > 0 {
            return String(format: "%.0f km", km)
        }
        if officialKm > 0 {
            return "\(officialKm) km"
        }
        return "--"
    }

    private var rightMetricSub: String {
        if let full = progress.totalRangeKm, full > 0 {
            return String(format: "满电约 %.0f km", full)
        }
        if officialKm > 0 {
            return "官方表显兜底"
        }
        return "等待数据"
    }

    private func statCell(title: String, value: String, sub: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.tertiary)
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.label)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(sub)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 后台持续学习开关

    private var backgroundLearningRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("后台持续学习")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    if keepAlive.isRunning {
                        Text("采集中")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.green.opacity(0.12), in: Capsule())
                    }
                }
                Text(backgroundLearningSubtitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(keepAlive.isEnabled && keepAlive.isAuthorizationDenied ? Theme.orange : Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $keepAlive.isEnabled)
                .labelsHidden()
                .tint(Theme.brand)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(Theme.surfaceAlt.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var backgroundLearningSubtitle: String {
        if !keepAlive.isEnabled {
            return "仅前台采集，切后台后暂停实时积分"
        }
        if keepAlive.isAuthorizationDenied {
            return "需在系统设置允许「使用 App 期间」定位权限以维持后台采集"
        }
        if keepAlive.isRunning {
            return "后台保活运行中 · 切后台或锁屏将继续积分，静置 10 分钟自动释放"
        }
        return "连上控制器或 BMS/计量模块后，切后台或锁屏继续采集，静置 10 分钟释放"
    }

    // MARK: - 5 档速度桶明细

    private var bucketsDisclosure: some View {
        DisclosureGroup(isExpanded: $showBuckets) {
            VStack(spacing: 7) {
                ForEach(progress.buckets) { bucket in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(bucket.isReady ? Theme.green : Theme.tertiary.opacity(0.45))
                            .frame(width: 6, height: 6)
                        Text("\(bucket.label) km/h")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.label)
                            .frame(width: 84, alignment: .leading)
                        Text(String(format: "%.1f km", max(bucket.energyKm, bucket.socKm)))
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondary)
                        Spacer(minLength: 4)
                        Text(bucketMetricText(bucket))
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(bucket.isReady ? Theme.label : Theme.tertiary)
                    }
                    .padding(.vertical, 2)
                }
                if let packWh = progress.estimatedPackWh {
                    HStack {
                        Text("估算电池包能量")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.tertiary)
                        Spacer()
                        Text(String(format: "%.0f Wh", packWh))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.secondary)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.top, 8)
        } label: {
            Text("各速度区间样本明细（\(progress.readyBucketCount)/\(progress.totalBucketCount) 档已就绪）")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.secondary)
        }
        .tint(Theme.secondary)
    }

    private func bucketMetricText(_ bucket: RangeLearner.BucketStatus) -> String {
        if let wh = bucket.whPerKm {
            return String(format: "%.1f Wh/km", wh)
        }
        if let kpp = bucket.kmPerPercent {
            return String(format: "%.2f km/%%", kpp)
        }
        return "待采集"
    }

    private var resetRow: some View {
        HStack {
            Text("换电池或电耗异常时可重置重新学习")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
            Spacer()
            Button("重置样本") {
                confirmReset = true
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.red)
        }
        .padding(.top, 2)
    }
}

/// 紧凑型续航自学习状态入口行（用于 CarPlay 叠画设置、BMS 设置、仪表电池设置）。
/// 一眼可见进度%、样本数与当前续航来源（实测 / 暂用官方），点击弹出完整明细页。
struct RangeLearningSummaryRow: View {
    @ObservedObject private var service = RangeLearningService.shared
    @State private var showDetail = false

    private var progress: RangeLearner.LearningProgress { service.progress }

    var body: some View {
        Button {
            showDetail = true
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(progress.isReady ? Theme.green : Theme.brand)
                    Text("续航自学习")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.label)
                    Spacer(minLength: 4)
                    Text(badgeText)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(progress.isReady ? Theme.green : Theme.brand)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (progress.isReady ? Theme.green : Theme.brand).opacity(0.12),
                            in: Capsule()
                        )
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.surfaceAlt)
                        Capsule()
                            .fill(progress.isReady ? Theme.green : Theme.brand)
                            .frame(width: max(progress.progressRatio > 0 ? 5 : 0, geo.size.width * min(1, max(0, progress.progressRatio))))
                    }
                }
                .frame(height: 4)

                Text(summaryText)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(11)
            .background(Theme.surfaceAlt.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
        .sheet(isPresented: $showDetail) {
            RangeLearningDetailSheet()
        }
    }

    private var badgeText: String {
        progress.isReady ? "实测中 · 100%" : "学习中 · \(progress.progressPercent)%"
    }

    private var summaryText: String {
        let learnedKm = max(progress.learnedEnergyKm, progress.learnedSOCKm)
        if progress.isReady {
            let rangePart = service.displayRangeKm.map { String(format: "当前实测 %.0f km", $0) } ?? "已启用实测续航"
            return String(format: "已学 %.1f km · %d 个样本（%d/%d 速段）· %@",
                          learnedKm, progress.totalSampleCount, progress.readyBucketCount, progress.totalBucketCount, rangePart)
        }
        let fallbackPart: String = {
            if let km = service.displayRangeKm, km > 0 {
                return String(format: "暂用官方续航 %.0f km", km)
            }
            if service.officialRangeKm > 0 {
                return "暂用官方续航 \(service.officialRangeKm) km"
            }
            return "样本不足时暂用车辆官方续航"
        }()
        return String(format: "已学 %.1f / %.1f km · %d 个样本 · %@",
                      min(progress.effectiveLearnedKm, progress.requiredKm),
                      progress.requiredKm,
                      progress.totalSampleCount,
                      fallbackPart)
    }
}

/// 续航自学习详情弹窗（从各设置页点入，查看完整进度、样本数与各速度桶实测电耗）
struct RangeLearningDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    RangeLearningStatusCard()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("学习与回落说明")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.label)
                        Text("• 样本不足（未满 100%）时，车辆首页、仪表与 CarPlay BMS 叠画会自动使用车辆官方续航；")
                        Text("• 骑行中连接 BMS / 计量模块 / 控制器即可实时采集（开启「后台持续学习」后切后台或锁屏同样持续积分，未连控制器时用手机 GPS 车速兜底）；")
                        Text("• 优先按真实物理能耗（Wh/km）学习，无电流数据时自动降级为大窗口电量（km/%）按均速分桶学习。")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .appleProCardSurface(radius: Theme.cardRadius)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("续航自学习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
