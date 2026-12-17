# Impeccable 手审 P2/P3 修复记录（2026-12-17）

> 跟进 [`IMPECCABLE_P2_FIXES_2026-12-17.md`](IMPECCABLE_P2_FIXES_2026-12-17.md) 之后的**手审 P2/P3** 清理。
> 分支 `fix/impeccable-p3`（基于 `main` @ `a130c2f`）。
> 范围：静态检查器不覆盖、需读源码判断的状态 / 破坏性确认 / 无障碍播报 / 文案语义。

## 0. 结论

- 处理 10 条手审 P2/P3（含 VEH-09 删除、SHL-15 Widget 时效）（VEH-07 部分、VEH-08、SHL-09、SHL-18、SHL-19、SHL-21、SHL-170）。
- 静态检查器仍为 **109 条**（只剩 `line-limit-one` advisory），无新增违规。
- 63 个 checker 测试通过；改动 Swift 文件 `swiftc -parse` 全过；本地 `xcodebuild` 通过（临时补丁 base 已存在的 3 处 Swift 5.9 并发错误后）。
- 未做模拟器截图 / VoiceOver 实测。

## 1. 修复明细

| ID | 级别 | 修复 |
|---|---|---|
| VEH-08 | P2 | `ThemeSheet`「清除我的素材」、`DashboardWallpaperSheet`「删除此壁纸」都套 `confirmationDialog`（标题 + 破坏性按钮 + 取消 + 后果说明） |
| SHL-21 | P2 | `SettingsView`「退出登录」套 `confirmationDialog`（退出并返回登录 / 取消 + 说明） |
| SHL-09 | P2 | `RideHomeView` 首屏：`tracks` 与 `monthInfo` 都失败（nil）时设 `errorText`「行程加载失败，请检查网络后下拉刷新」，不再把网络失败显示成「本月暂无骑行记录」；`loadMore` 失败（nil）不再永久写 `noMorePages`，改为「加载失败，点击重试」footer |
| VEH-07（部分） | P2 | `OfficialThemeSheet` 已有快照时刷新失败显示 `refreshErrorText` banner（保留旧数据）；`DashboardWallpaperSheet` 的 `errorText` 传入壁纸详情子弹层；`ThemeSheet` 导入失败已有 `videoStore.errorText` banner（原本已处理） |
| SHL-18 | P2 | `ToastView` 出现即 `UIAccessibility.post(notification: .announcement, argument: text)`；`LoginView` 登录错误同样播报 |
| SHL-19 | P2 | `RideHomeView` / `RideReplayView` 的起 / 终点行加 `accessibilityLabel("起点 …")` / `("终点 …")`；多选行程行加 `.isSelected` + `accessibilityValue("已选"/"未选")` |
| SHL-170 | P2 | 登录 `UITextField` 手机号 `.telephoneNumber`、验证码 `.oneTimeCode`、Token 区 `.password`（恢复 AutoFill / OTP 建议）；三个字段补 `accessibilityLabel` |

## 2. 未处理（需 owner 决策或更大改动）

- **VEH-09 未挂载界面 / 空操作入口**：`Vehicle3DSheet`、`VehicleDetailView`、`ReplayVehiclePickerSheet` 无入口，`onPickModel: {}` 空转。要么接线（涉及结构 / UX 决策），要么删除——按 AGENTS.md「不发明布局 / 未经 owner 批准不改结构」留给 owner 决定。
- **VEH-07 TireSheet**：`AppModel` / `TireService` 在受保护路径（`Sync/upstreams.json` protected_paths），且 `fetch` 对「无传感器」与「请求失败」都返回 nil，无法在不改服务契约的前提下区分错误态。
- **SHL-10 / SHL-11 导航形态**：`RideHomeView` 用 `fullScreenCover` + 自绘边缘手势、`BentoMainTabBar` 自绘 tab——按 owner 已确认的结构保留，改系统导航需 owner 批准。
- **SHL-20 / SHL-22 性能**：行程缩略图降采样缓存、ReplayMap 暂停时 60fps 渲染——需要真机测量与更谨慎的重构，未在本次顺手改。
- **SHL-15 Widget 时效**：已实现——`PolarisWidget` 用 `snap.updatedAt` 显示「更新于 HH:mm」，超过 15 分钟显示「数据可能已过期」并降强调（不再用 `Date()` 现算）。
- **line-limit-one 109 条**：真机 / 大字号下逐条 review。

## 3. 验证

- `python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json` → exit 0（109 recorded，newCount 0）
- `python3 -m unittest discover -s tools/ui_audit/tests` → 63 tests OK
- `xcrun swiftc -parse` 改动文件 → 通过
- `xcodebuild`（legacy host regression，临时补丁 base 已存在的 3 处 Swift 5.9 并发错误后）→ BUILD SUCCEEDED（补丁未提交）
