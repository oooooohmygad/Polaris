# Impeccable 性能修复记录（2026-12-17）

> 跟进 [`IMPECCABLE_P3_FIXES_2026-12-17.md`](IMPECCABLE_P3_FIXES_2026-12-17.md)。
> 分支 `fix/impeccable-perf`（基于 `main` @ `646000e`）。
> 范围：静态检查器不覆盖的性能项（SHL-20、SHL-22）。

## 0. 结论

- 处理 2 条性能 P2；静态检查器仍为 **109 条**（`line-limit-one` advisory），无新增违规。
- 63 个 checker 测试通过；改动 Swift 文件 `swiftc -parse` 通过；本地 `xcodebuild` 通过。
- 未做真机帧率测量（本机模拟器无真机 GPU 基准），改动均为安全、可回退的性能优化。

## 1. 修复明细

| ID | 修复 |
|---|---|
| SHL-20 | `RideHomeView` 行程缩略图：新增 `ThumbnailPoints`——按 `track.id` 缓存**降采样到 ≤120 点**的轨迹（首尾保留、均匀步长），滚动时不再每行 Canvas 重复 O(n) 映射；`RouteThumbnail` 的 `Canvas` 改为 `rendersAsynchronously: true`，绘制离开主线程 |
| SHL-22 | `ReplayMap` 3D 车模：`sceneView.rendersContinuously` 与 `sceneView.isPlaying` 改为跟随 `playing`——暂停时不再 60fps 连续渲染（GLB Web 路径已有 `jhSetPaused` 暂停） |

## 2. 验证

- `python3 tools/ui_audit/impeccable_ui_check.py --baseline tools/ui_audit/baseline.json` → exit 0（109 recorded，newCount 0）
- `python3 -m unittest discover -s tools/ui_audit/tests` → 63 tests OK
- `xcrun swiftc -parse` 改动文件 → 通过
- `xcodebuild`（legacy host regression，临时补丁 base 已存在的 3 处 Swift 5.9 并发错误后）→ BUILD SUCCEEDED（补丁未提交）

## 3. 说明

- 缩略图降采样在首次绘制后缓存（最多 60 条行程），长时间使用内存有界。
- 3D 车模暂停时不再连续渲染；若用户在暂停态拖动车模，SceneKit 不再实时跟手（静态显示），换取暂停时的零 GPU 占用。如需暂停态可交互，需另加交互检测。
- 真机帧率前后对比仍建议在完整运行时做（模拟器无代表性）。
