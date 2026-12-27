#!/usr/bin/env bash
# Pure Swift host-boundary checks; works on Linux/macOS, no upstream fetch,
# Apple frameworks, credentials, signing, hardware or release.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
sources=(
  Polaris/Features/Dashboard/DashboardTelemetry.swift
  Polaris/Customizations/Projection/ProjectionPerformanceContracts.swift
  Polaris/Customizations/Dashboard/BatteryRelay.swift
  Polaris/Features/Dashboard/ProjectionSessionGate.swift
  Polaris/Features/Dashboard/InstrumentPeripheralOwnership.swift
  PolarisIntegration/Tests/DashboardContractsTests.swift
)
python3 PolarisIntegration/test_customization_overlay.py
python3 PolarisIntegration/test_bump_version.py
python3 PolarisIntegration/test_polaris_themes.py
swiftc --version
for source in "${sources[@]}"; do
  printf '%s %s\n' "$(git hash-object "$source")" "$source"
done
swiftc -swift-version 5 "${sources[@]}" -o "$WORK/contracts"
"$WORK/contracts"

# Golden lithium captured-frame regression; no CoreBluetooth or hardware required.
swiftc -swift-version 5 Polaris/Customizations/Device/HuangjinProtocol.swift Polaris/Customizations/Device/HuangjinDiscovery.swift PolarisIntegration/Tests/HuangjinProtocolTests.swift -o "$WORK/huangjin"
"$WORK/huangjin"

# Exercise the actual host device coordinator against deterministic store/transport stand-ins.
swiftc -swift-version 5 Polaris/Customizations/Device/DeviceIconCatalog.swift Polaris/Customizations/Device/DeviceConnectionLifecycle.swift PolarisIntegration/Tests/DeviceConnectionLifecycleTests.swift -o "$WORK/device_lifecycle"
"$WORK/device_lifecycle"

# Phone navigation symbol identities remain stable across design refactors.
swiftc -swift-version 5 Polaris/Customizations/Design/MainTabIconCatalog.swift PolarisIntegration/Tests/MainTabIconCatalogTests.swift -o "$WORK/tab_icons"
"$WORK/tab_icons"

# Foreground charging request single-flight and vehicle-switch cancellation.
swiftc -swift-version 5 Polaris/Customizations/Charging/ChargeRefreshCoordinator.swift PolarisIntegration/Tests/ChargeRefreshTests.swift -o "$WORK/charge_refresh"
"$WORK/charge_refresh"

# Real battery parser and live-SOC source precedence (no cloud credentials).
swiftc -swift-version 5 Polaris/Core/BatteryInfo.swift Polaris/Customizations/Charging/ChargeBatteryFusion.swift PolarisIntegration/Tests/ChargeBatteryFusionTests.swift -o "$WORK/charge_battery"
"$WORK/charge_battery"

# Apple Pro shared design palette contrast, independent of iOS framework rendering.
swiftc -swift-version 5 Polaris/Customizations/Design/AppleProPalette.swift PolarisIntegration/Tests/AppleProPaletteTests.swift -o "$WORK/apple_pro_palette"
"$WORK/apple_pro_palette"

# Non-destructive one-time polaris.* -> polaris.* UserDefaults migration.
swiftc -swift-version 5 Polaris/Branding/PolarisStorageMigration.swift PolarisIntegration/Tests/PolarisStorageMigrationTests.swift -o "$WORK/polaris_migration"
"$WORK/polaris_migration"

# Reject invalid or truncated GLB downloads and prevent chase windows crossing ride breaks.
swiftc -swift-version 5 Polaris/Features/Vehicle/GLBContainer.swift Polaris/Features/Ride/ReplayRouteWindow.swift Polaris/Features/Ride/ReplayProgressPrediction.swift PolarisIntegration/Tests/ReplayRenderingContractsTests.swift -o "$WORK/replay-rendering"
"$WORK/replay-rendering"

# Dual-track battery range self-learning (Wh/km priority, SOC fallback, soft weights, decay, legacy decode).
swiftc -swift-version 5 Polaris/Core/Range/RangeLearner.swift PolarisIntegration/Tests/RangeLearnerTests.swift -o "$WORK/range-learner"
"$WORK/range-learner"

# Multi-brand read-only charger protocols (Benfu, LXY, MLC-B, Yingmeng, HW Smart, CAN_v133).
swiftc -swift-version 5 Polaris/Features/Device/BLE/MultiBrandChargerProtocols.swift PolarisIntegration/Tests/MultiBrandChargerTests.swift -o "$WORK/multi-brand-charger"
"$WORK/multi-brand-charger"

# Panlv water cooler Modbus RTU protocol (BLE FFE0/FFE1, CRC16-LE, 4 modes, fixed speed).
swiftc -swift-version 5 Polaris/Features/Device/BLE/PanlvWaterCoolerProtocol.swift PolarisIntegration/Tests/PanlvWaterCoolerTests.swift -o "$WORK/panlv-water-cooler"
"$WORK/panlv-water-cooler"

# 3-scenario projection auto-resume policy (10930 probe backoff, 90s short-away grace, 4h persisted intent).
swiftc -swift-version 5 Polaris/Features/Dashboard/ProjectionResumePolicy.swift PolarisIntegration/Tests/ProjectionResumePolicyTests.swift -o "$WORK/projection-resume-policy"
"$WORK/projection-resume-policy"

# BMS protocol fragmentation, CRC guard, bogus header resync and cell-merge contracts.
swiftc -swift-version 5 Polaris/Features/Device/BLE/YanyangProtocol.swift Polaris/Features/Device/BLE/DalyProtocol.swift Polaris/Features/Device/BLE/JbdProtocol.swift PolarisIntegration/Tests/BMSProtocolRecoveryTests.swift -o "$WORK/bms-protocol-recovery"
"$WORK/bms-protocol-recovery"

# CarWithin lockscreen keyframe recovery, VideoToolbox cooldown and instrument touch clamping contracts.
swiftc -swift-version 5 Polaris/Customizations/Projection/KeyframeRecovery.swift Polaris/Customizations/Projection/InstrumentTouch.swift PolarisIntegration/Tests/CarWithinRecoveryTests.swift -o "$WORK/carwithin-recovery"
"$WORK/carwithin-recovery"

# Vehicle cloud platform abstraction (Zeeho / NIU placeholder / local-only mode) contracts.
swiftc -swift-version 5 Polaris/Core/Platform/VehiclePlatformProvider.swift PolarisIntegration/Tests/VehiclePlatformTests.swift -o "$WORK/vehicle-platform"
"$WORK/vehicle-platform"

# NIU dashboard Wi-Fi H.264 protocol (TCP 11119, CRC-16 0xE32A, 3 framing dialects, 8 presets).
swiftc -swift-version 5 Polaris/Core/CarPlayMirror/NiuMirrorProtocol.swift PolarisIntegration/Tests/NiuMirrorProtocolTests.swift -o "$WORK/niu-mirror-protocol"
"$WORK/niu-mirror-protocol"
