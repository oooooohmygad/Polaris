#!/usr/bin/env python3
"""Check product identity in reviewed first-party surfaces, not upstream identifiers."""
import json
import plistlib
import re
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent.parent

def read(path):
    return (root / path).read_text(encoding="utf-8")

def require(condition, message):
    if not condition:
        raise SystemExit("Polaris identity check failed: " + message)

# Reject tracked accessory identity resources, even when locally ignored.
tracked = subprocess.check_output(
    ["git", "-C", str(root), "ls-files", "-z", "--", "Polaris/Resources/Identity/", "Jihe" + "Drive/Resources/Identity/"],
    text=True,
)
require(not tracked, "tracked accessory credentials; never publish repository history")

app = plistlib.loads((root / "Polaris/Info.plist").read_bytes())
widget = plistlib.loads((root / "PolarisWidget/Info.plist").read_bytes())
require(app["CFBundleDisplayName"] == widget["CFBundleDisplayName"] == "POLARIS", "display names")
for info, package_type in ((app, "APPL"), (widget, "XPC!")):
    require(info.get("CFBundleExecutable") == "$(EXECUTABLE_NAME)", package_type + " executable binding")
    require(info.get("CFBundlePackageType") == package_type, package_type + " bundle package type")
    require(info.get("CFBundleInfoDictionaryVersion") == "6.0", package_type + " bundle info dictionary version")
for key in ("CFBundleShortVersionString", "CFBundleVersion"):
    require(app[key] == widget[key], "app/widget " + key)
require(re.fullmatch(r"\d+\.[0-9]\.[0-9]", app["CFBundleShortVersionString"]) is not None, "three-segment base-10 version (minor/patch 0-9)")
project = read("project.yml")
for marker in ("name: Polaris\n", "  Polaris:\n", "  PolarisWidget:\n", "PRODUCT_NAME: Polaris\n", "PRODUCT_NAME: PolarisWidget\n", "        Polaris: all", "        PolarisWidget: all"):
    require(marker in project, marker)
require("PRODUCT_NAME: " + "Jihe" + "Drive" not in project, "legacy product name")
require("INFOPLIST_FILE: PolarisWidget/Info.plist" in project and not re.search(r"(?m)^\s*info:\s*$", project), "tracked plists must not be overwritten by XcodeGen")
require(widget["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension", "widget extension point")
require(not re.search(r"(?m)^\s*entitlements:\s*$", project), "tracked entitlements must not be overwritten by XcodeGen")
for ent_path in ("Polaris/Polaris.entitlements", "PolarisWidget/PolarisWidget.entitlements"):
    require("CODE_SIGN_ENTITLEMENTS: " + ent_path in project, ent_path + " signing binding")
full_workflow = read(".github/workflows/polaris-full-runtime-compile.yml")
require("bash PolarisIntegration/validate_full_runtime.sh --acknowledge-private-evaluation" in full_workflow, "canonical full runtime validation")
require("POLARIS_FULL_RUNTIME" in read("PolarisIntegration/prepare_full_runtime.py"), "integrated build flag")
require("POLARIS_REGRESSION_BUILD" in read("PolarisIntegration/prepare_native_preview.py"), "explicit preview regression")
require("#if !POLARIS_FULL_RUNTIME && !POLARIS_REGRESSION_BUILD" in read("Polaris/App/MainTabView.swift"), "reject accidental incomplete product")
for regression in (".github/workflows/polaris-ios-validation.yml", ".github/workflows/polaris-native-ios-compile.yml"):
    require("on:\n  workflow_dispatch:\npermissions:" in read(regression), "manual regression only " + regression)
for path in (".github/workflows/polaris-ios-validation.yml", ".github/workflows/polaris-native-ios-compile.yml"):
    require("-project Polaris.xcodeproj -scheme Polaris" in read(path), path)
for path in ("Polaris/Features/Login/LoginView.swift", "PolarisWidget/PolarisWidget.swift",
             "Polaris/Features/Settings/DisclaimerSheet.swift", "DISCLAIMER.md", "branding/README.md"):
    require(not re.search(r"ride智行|极核智行", read(path), re.I), path)
updater = read("Polaris/Features/Update/AppUpdateService.swift")
require("jihe-drive" not in updater.lower() and ("Jihe" + "Drive") not in updater, "legacy update identity")
require('product == "Polaris"' in updater and 'product: "Polaris"' in updater and "hasDigest else" in updater, "update manifest")
require("private static let productUpdatesEnabled = true" in updater, "own repository updater enabled")
require('private static let githubRepo = "oooooohmygad/Polaris"' in updater and "asset.browserDownloadURL == expectedURL" in updater and "giteeAPIBase" not in updater, "pinned independent release source")
preflight = read(".github/workflows/ios-unsigned.yml")
require("uses: ./.github/workflows/polaris-ios-release-candidate.yml" in preflight and "refs/heads/main" in preflight, "manual Main release entry")
cfg = json.loads(read("Sync/upstreams.json"))
require(cfg["identity"]["product"] == cfg["product"] == "Polaris", "maintenance identity")
require(cfg["identity"]["project_repository"] == "oooooohmygad/Polaris", "independent repository identity")
secrets = cfg["identity"]["build_secrets"]
require(secrets["repository"] == cfg["identity"]["project_repository"], "secret repository")
require(secrets["ios_mfi"] == ["AXILANE_MFI_CERTIFICATE_P7B_B64","AXILANE_MFI_LEAF_CER_B64","AXILANE_MFI_PRIVATE_X963_B64"], "MFi secret names")
require(secrets["android_signing"] == ["AXILANE_ANDROID_KEYSTORE_B64","AXILANE_ANDROID_KEY_PASSWORD","AXILANE_ANDROID_STORE_PASSWORD"], "Android secret names")
secret_preflight = read(".github/workflows/polaris-mfi-secret-preflight.yml")
require("needs: policy" in secret_preflight and "No MFi secrets accessed. Validation blocked, not passed." in secret_preflight, "explicit MFi policy failure")
require("refs/heads/polaris/bootstrap" not in secret_preflight and "github.ref == 'refs/heads/main'" in secret_preflight, "trusted main MFi scope")
for name in secrets["ios_mfi"]:
    require("secrets." + name in secret_preflight, "MFi preflight binding " + name)
for name in secrets["android_signing"]:
    require("secrets." + name not in secret_preflight, "Android secret isolation " + name)

cloud = read(".github/workflows/polaris-ios-release-candidate.yml")
for name in secrets["ios_mfi"]:
    require("secrets." + name in cloud, "cloud MFi binding " + name)
for name in secrets["android_signing"]:
    require("secrets." + name not in cloud, "cloud Android isolation " + name)
require("prepare_full_runtime.py" in cloud and "generic/platform=iOS" in cloud, "full device build")
require("actions/upload-artifact@v4" in cloud and "publish_unsigned_release.py" in cloud and "needs: device-build" in cloud, "verified release pipeline")
require("polaris/1.0.3-unified-candidate" in cloud, "unified candidate device-build entry")
require("id: mfi_pairing" in cloud and "mfi_validated: ${{ steps.mfi_pairing.outputs.validated }}" in cloud
        and "echo 'validated=true'" in cloud, "successful MFi self-test output")
require(cloud.count("steps.mfi_pairing.outputs.validated == 'true'") == 2, "gate IPA retention and transfer on actual MFi result")
require("Enforce publication prerequisites before artifact transfer" in cloud
        and "${{ needs.device-build.outputs.mfi_validated }}" in cloud, "publication fail-closed preflight")
publisher = read("PolarisIntegration/publish_unsigned_release.py")
for key in ("POLARIS_MFI_VALIDATED", "POLARIS_MFI_REMEDIATED", "POLARIS_DISTRIBUTION_AUTHORIZED"):
    require(key in cloud and key in publisher, "required publication condition " + key)
require("POLARIS_REPOSITORY_PRIVATE" not in cloud and "POLARIS_REPOSITORY_PRIVATE" not in publisher,
        "publication must run on a public repository without a private-context gate")
require("--allow-mfi" in cloud and "--expected-mfi" in cloud, "bundled identity gating in layout validation")
require("validate_ipa_layout.py" in cloud and "TemporaryDirectory" in read("PolarisIntegration/validate_ipa_layout.py"), "transient IPA layout validation")
candidate = cfg["identity"]["release_candidate"]
version = app["CFBundleShortVersionString"]
require(candidate["version"] == version and str(candidate["build"]) == app["CFBundleVersion"], "release candidate version/build")
require(candidate["tag"] == "v" + version and candidate["name"] == "Polaris v" + version and candidate["ipa"] == "Polaris-" + version + ".ipa", "release naming")
require(cfg["identity"]["release_repository"] == "oooooohmygad/Polaris" and cfg["identity"]["release_enabled"] and cfg["identity"]["updates_enabled"], "unsigned release configuration and own repository updater")
require(cfg["sources"]["jihe"]["release_repo"] == "SerendipityBro/jihe-drive-releases", "real upstream release provenance")
require(cfg["sources"]["jihe"]["source_repo"] == "SerendipityBro/jihe-drive-ios", "real upstream source provenance")
require(cfg["interval_hours"] == 6, "six-hour cadence")
identity = cfg["identity"]
bundle = "com.hanlin.polaris"
group = "group." + bundle
keychain = "$(AppIdentifierPrefix)" + bundle
require(identity["bundle_identifier"] == bundle and identity["widget_bundle_identifier"] == bundle + ".widget", "bundle identity config")
require(identity["app_group"] == group and identity["keychain_access_group"] == keychain, "shared identity config")
require("bundleIdPrefix: com.hanlin" in project, "bundle prefix")
require("PRODUCT_BUNDLE_IDENTIFIER: " + bundle + "\n" in project and
        "PRODUCT_BUNDLE_IDENTIFIER: " + bundle + ".widget\n" in project, "bundle IDs")
for filename in ("Polaris/Polaris.entitlements", "PolarisWidget/PolarisWidget.entitlements"):
    ent = plistlib.loads((root / filename).read_bytes())
    require(ent["com.apple.security.application-groups"] == [group], filename + " app group")
    require(ent["keychain-access-groups"] == [keychain], filename + " keychain")
for info in (app, widget):
    require(info["PolarisKeychainAccessGroup"] == keychain, "keychain group expansion")
for filename in ("Polaris/Core/KeychainStore.swift", "Polaris/Core/WidgetSnapshot.swift",
                 "Polaris/Core/CarPlayMirror/CPIdentity.swift", "Polaris/Core/ZeehoMirror/ZeehoMirrorIdentity.swift",
                 "PolarisIntegration/prepare_native_preview.py"):
    require(bundle in read(filename), filename + " namespace")
require('static let kind = "PolarisWidget"' in read("Polaris/Core/WidgetSnapshot.swift"), "widget kind")
require('let kind = "PolarisWidget"' in read("PolarisWidget/PolarisWidget.swift"), "extension widget kind")
# Scan tracked first-party source/config, not credential files or historical docs.
# Construct old string so this check cannot match itself.
legacy = "com.qianxu." + "jihe" + "drive"
residual_paths = []
for directory in ("Polaris", "PolarisWidget"):
    for file in (root / directory).rglob("*"):
        if file.suffix in (".swift", ".plist", ".entitlements") and "Identity" not in file.parts:
            if legacy in file.read_text(encoding="utf-8").lower():
                residual_paths.append(str(file.relative_to(root)))
require(not residual_paths, "legacy namespace in: " + ", ".join(sorted(residual_paths)))
require(legacy not in project.lower(), "legacy project namespace")
require(cfg["sources"]["jihe"]["sync_enabled"] is False, "private upstream pause")
require(app.get("UIFileSharingEnabled") is True and app.get("LSSupportsOpeningDocumentsInPlace") is True, "Files app identity import")
require("CPAccessoryIdentity.importInstructions" in read("Polaris/Core/CarPlayMirror/CPMirrorDiagnostics.swift"), "shared identity prompt")
require("CPAccessoryIdentity.prepareImportDirectory()" in read("Polaris/App/PolarisApp.swift"), "identity directory on startup")
require(not (root / "Polaris/Features/Settings/DonateView.swift").exists(), "donation view removed")
require(not list((root / "Polaris/Assets.xcassets").glob("Donate*QR.imageset")), "donation and partner QR resources removed")
require("DonateEntryCard" not in read("Polaris/Features/Settings/SettingsView.swift"), "legacy donation entry removed")
reward = read("Polaris/Customizations/Settings/AuthorRewardContent.swift")
require('typealias AuthorRewardSheet = PolarisAuthorRewardContent' in read("Polaris/Features/Settings/AuthorRewardSheet.swift"), "isolated owner reward compatibility name")
require('UIImage(named: "AuthorWeChatReward")' in reward and '微信赞赏码暂不可用' in reward
        and '支付宝' not in reward and 'Alipay' not in reward, "WeChat-only owner reward with honest missing-image state")
require('case .authorReward:' in read("Polaris/Features/Settings/SettingsView.swift"), "owner reward entry")
reward_dir = root / "Polaris/Assets.xcassets/AuthorWeChatReward.imageset"
if reward_dir.exists():
    import hashlib
    image = reward_dir / "AuthorWeChatReward.png"
    require(image.is_file() and hashlib.sha256(image.read_bytes()).hexdigest() == "ec1ee67fdd71bd102a9131e444f553cf994e2492715273e0c4c5165a1ddba1d0", "exact owner-supplied reward pixels")
    require(json.loads((reward_dir / "Contents.json").read_text())["images"][0]["filename"] == image.name, "reward asset catalog")
require(not (root / ("Jihe" + "Drive")).exists() and not (root / ("Jihe" + "DriveWidget")).exists(), "no legacy source directories")
require('group("关于")' not in read("Polaris/Features/Dashboard/NativeDashboardSettings.swift"), "preview instrument About removed")
dashboard_contract = json.loads(read("PolarisIntegration/NinebotDashContract.json"))
def settings_orders(value):
    if isinstance(value, dict):
        for key, item in value.items():
            if key == "settings_order":
                yield item
            else:
                yield from settings_orders(item)
    elif isinstance(value, list):
        for item in value:
            yield from settings_orders(item)
for config in (cfg, dashboard_contract):
    orders = list(settings_orders(config))
    require(orders and all(order == ["功能", "仪表与投屏", "测速与表盘", "网页预览服务"] for order in orders), "instrument settings order")
print("Polaris product identity, bundle groups, update isolation and upstream provenance verified.")

device_view = read('Polaris/Features/Device/Views/DeviceTabView.swift')
device_scan = read('Polaris/Features/Device/Views/DeviceSharedViews.swift')
device_sheets = read('Polaris/Customizations/Device/DeviceSheets.swift')
device_lifecycle = read('Polaris/Customizations/Device/DeviceConnectionLifecycle.swift')
device_types = read('Polaris/Features/Device/BLE/DeviceTypes.swift')
device_icons = read('Polaris/Customizations/Device/DeviceIconCatalog.swift')
device_icon_views = read('Polaris/Customizations/Device/DeviceIconViews.swift')
require('PolarisDeviceIconCatalog.symbol(for: self)' in device_types
        and 'static let controllerIcon = PolarisDeviceIconCatalog.controller' in device_types
        and 'PolarisDeviceCardIcon(kind: kind)' in device_view
        and 'private func dashcamGlyph' not in device_view
        and 'private func bentoDeviceAccent' not in device_view
        and 'PolarisDeviceIconCatalog.meterGroup' in device_view
        and 'PolarisDeviceIconCatalog.meterGroup' in device_scan
        and 'headlight.low.beam' in device_icons
        and 'headlight.daytime' in device_icons
        and 'Image(systemName: kind.icon)' in device_icon_views
        and '.symbolRenderingMode(.monochrome)' in device_icon_views,
        'isolated device icon catalogue and card artwork')
require('PolarisDeviceConnectionLifecycle(' in device_view
        and 'deviceLifecycle.syncListPolling()' in device_view
        and 'deviceLifecycle.leaveDeviceTab()' in device_view
        and 'deviceLifecycle.clearAllBleCaches {' in device_view
        and 'private func pauseStores()' not in device_view
        and 'forgetNativeDevices()' in device_lifecycle
        and 'ble.disconnectAndClearAll()' in device_lifecycle
        and 'dashcamStore.stopLive()' in device_lifecycle,
        'isolated device connection and polling lifecycle')
require('.modifier(PolarisDeviceSheets(' in device_view
        and 'struct DeviceSheets: ViewModifier' not in device_view
        and '.sheet(isPresented: $showScan, onDismiss:' in device_sheets
        and 'DispatchQueue.main.asyncAfter(deadline: .now() + 0.6)' in device_sheets
        and 'onConnectedKind(device.kind)' in device_sheets
        and 'onOpenController?()' in device_sheets
        and 'onOpenCompatibleBattery?()' in device_sheets,
        'isolated device sheet lifecycle and dismissal handoff')
controller_views = read('Polaris/Customizations/Device/ControllerDeviceViews.swift')
require('PolarisControllerOverview(session: session, scanOnEntry: route == .controllerScan)' in device_view,
        'controller device destination and scanner route')
require('onOpenController: controllerScanAction' in device_view
        and 'showInstrumentControllerSettings = true' in device_view
        and 'PolarisControllerDeviceDetail(session: session, scanOnEntry: false)' in device_view
        and 'onOpenController()' in device_scan
        and 'instrumentRuntime.session?.stopControllerDiscovery()' in device_scan, 'controller protocol direct settings handoff')
require('filterChip(.controller, title: "控制器"' in device_scan
        and 'PolarisControllerDiscoveryPanel(scanning: $controllerScanActive' in device_scan
        and 'PolarisControllerProtocolEntry(disabled: handingOff, onSelect: handoffController)' in device_scan
        and 'PolarisControllerScanPanel(session: session' in controller_views
        and 'PolarisControllerDeviceCard(onOpenSettings:' in device_view
        and 'PolarisControllerScanEntry(visible:' in device_scan
        and 'instrumentRuntime.session?.stopControllerDiscovery()' in device_scan
        and 'scanReady = false\n            controllerScanActive = false\n            ble.stopScan()' in device_scan
        and 'instrumentRuntime.session?.stopControllerDiscovery()\n            #endif\n            scanReady = true\n            ble.startScan()' in device_scan,
        'unified controller filter and mutually exclusive scanner lifecycle')
require('requestScan(filter: nil, controllerOnly: true)' in device_view
        and 'if controllerOnly && onOpenController != nil:' not in device_scan
        and 'if controllerOnly && onOpenController != nil {' in device_scan
        and 'var controllerOnly: Bool = false' in device_scan,
        'disconnected controller enters unified scan directly')
battery_views = read('Polaris/Customizations/Device/BatteryDeviceViews.swift')
require('PolarisBatteryDeviceViews.session(instrumentRuntime.session, forMeter: forMeter)' in device_view
        and 'PolarisBatterySettingsLink(forMeter: forMeter' in device_view
        and 'PolarisCompatibleBatteryScanEntry(disabled:' in device_scan
        and 'session.nativeBatteryIsMeter == forMeter' in battery_views
        and 'session.nativeBatteryReadings(now: now)' in battery_views
        and 'session.disconnectBattery()' in battery_views,
        'isolated native battery presentation and shared source settings')
runtime_adapter = read('PolarisIntegration/prepare_full_runtime.py')
require('selectExternalControllerDevice(device)' in runtime_adapter
        and 'controller.connectSelectedHostController(device)' in runtime_adapter
        and 'connectExternalController(disableDemoImmediately: false)' in runtime_adapter
        and 'scan.snapshot.matchingDevices' in runtime_adapter
        and 'filter { !$0.isNinebotCandidate }' in runtime_adapter,
        'native controller brand matching and immediate connection')
require('savedControllerName(from: controllerMemory)' in device_view
        and 'forgetControllerConnection()' in device_view,
        'controller connection memory uses the native record')
mine = read('Polaris/Features/Settings/SettingsView.swift')
require('modelSection\n                #if POLARIS_FULL_RUNTIME\n                HairLine()\n                diagnosticLogsSection' in mine
        and 'PolarisDiagnosticLogsEntry {' in mine
        and 'instrumentRuntime.ensureSession()' in mine
        and 'PolarisDiagnosticLogsSheet { pageSheet = nil }' in mine,
        'diagnostic log migration below seat linkage')
settings_entries = read('Polaris/Customizations/Settings/SettingsCustomEntries.swift')
require('PolarisInstrumentDiagnosticLogs(session: session)' in settings_entries
        and 'Button("关闭") { onClose() }' in settings_entries
        and 'PolarisAuthorRewardEntry { pageSheet = .authorReward }' in mine
        and 'subtitle: "自愿支持 · 微信赞赏"' in settings_entries
        and mine.count('.sheet(item: $pageSheet)') == 1
        and 'disclaimerSection\n                HairLine()\n                authorRewardSection' in mine,
        'isolated settings entries, single sheet router and reviewed row order')
vehicle_view = read('Polaris/Features/Vehicle/VehicleView.swift')
vehicle_settings = read('Polaris/Features/Vehicle/VehicleSettingsView.swift')
vehicle_controls = read('Polaris/Customizations/Vehicle/VehicleActionControls.swift')
vehicle_section_header = read('Polaris/Customizations/Vehicle/VehicleSettingsSectionHeader.swift')
require('PolarisVehicleSideActionCard(' in vehicle_view
        and 'PolarisVehiclePowerButton(' in vehicle_view
        and 'try await model.toggleLock(vehicle)' in vehicle_view
        and 'try await model.findVehicle(vehicle)' in vehicle_view
        and 'try await model.loudFindVehicle(vehicle)' in vehicle_view
        and 'if vehicle.isCarMaster {' in vehicle_view
        and 'disabled: busy != nil' in vehicle_view
        and vehicle_controls.count('.disabled(disabled)') == 2
        and 'model.toggleLock' not in vehicle_controls and 'model.findVehicle' not in vehicle_controls
        and 'PolarisVehicleSettingsSectionHeader(title: title)' in vehicle_settings
        and 'private func sectionIcon' not in vehicle_settings
        and 'private func sectionIcon' in vehicle_section_header,
        'vehicle presentation isolated without moving vehicle commands or permission checks')
require('PolarisControllerDeviceDetail(session: session, scanOnEntry: scanSettings)' in read('Polaris/Customizations/Device/ControllerDeviceDetail.swift')
        and 'session.controllerReadings(now: timeline.date)' in read('Polaris/Customizations/Device/ControllerDeviceDetail.swift'),
        'controller overview retains original configuration and telemetry')
require('.presentationDetents([.large])' in settings_entries and '.frame(minHeight: 240, maxHeight: .infinity)' in runtime_adapter,
        'dedicated full-height diagnostic log viewport')
charge_model = read('Polaris/Core/AppModel.swift')
require('chargeRefresh.refresh(vin: vin)' in charge_model and 'extra.merged(with: base)' in charge_model
        and 'freshBattery == battery' in charge_model and 'chargeIslandTask' not in charge_model
        and '.modifier(PolarisChargeRefreshModifier(model: model))' in read('Polaris/App/RootView.swift')
        and 'context.isStale' in read('PolarisWidget/ChargeLiveActivity.swift')
        and 'addingTimeInterval(' in read('Polaris/Customizations/Charging/ChargeActivitySync.swift'),
        'root-scoped single-flight charging and stale presentation')
require('fresh: true' in charge_model and 'PolarisChargeBatteryFusion.activitySample(observed)' in charge_model
        and '.reloadIgnoringLocalCacheData' in read('Polaris/Core/ZeehoClient.swift')
        and 'lastObservationMarker' in read('Polaris/Customizations/Charging/ChargeActivitySync.swift'),
        'fresh charging requests and source-only activity updates')
require('SharedInstrumentDeviceRuntime' in read('Polaris/App/MainTabView.swift'), 'shared instrument session')
main_tab = read('Polaris/App/MainTabView.swift')
tab_bar = read('Polaris/Customizations/Design/BentoMainTabBar.swift')
tab_icons = read('Polaris/Customizations/Design/MainTabIconCatalog.swift')
phone_theme = read('Polaris/Customizations/Design/BentoPhoneTheme.swift')
theme_bridge = read('Polaris/Core/Theme.swift')
require('BentoMainTabBar(tab: tab) { tab = $0 }' in main_tab
        and 'struct BentoMainTabBar: View' not in main_tab
        and 'PolarisMainTabIconCatalog.normal(for: self)' in main_tab
        and 'PolarisMainTabIconCatalog.selected(for: self)' in main_tab
        and 'enum PolarisMainTabIconCatalog' in tab_icons
        and 'if !(detailActive && tab == .device)' in main_tab
        and '.glassEffect(' in tab_bar and 'if #available(iOS 26.0, *)' in tab_bar
        and '#if compiler(>=6.2)' in tab_bar and 'private var legacyLens' in tab_bar
        and 'accessibilityReduceMotion' in tab_bar and 'accessibilityReduceTransparency' in tab_bar,
        'isolated phone navigation chrome with compatible accessibility and native glass fallback')
require(all('static let ' + name + ' = BentoPhoneTheme.' + name in theme_bridge
            for name in ["groupedBackground","surface","surfaceAlt","elevated","canvasTop","label","secondary","ink","page","cardRadius","buttonRadius","tap","cardShadow","softShadow","largeTitle","title2","headline","callout","footnote","caption","captionStrong"])
        and 'enum BentoPhoneTheme' in phone_theme
        and 'static let brand = AppleProColors.action' in theme_bridge,
        'isolated phone theme values and host semantic color bridge')
require('AppleProColors.canvas' in phone_theme and 'AppleProColors.selectionFill' in tab_bar
        and 'native_phone_colors(ROOT)' in runtime_adapter
        and 'Polaris/Customizations/Design/AppleProPalette.swift' in project
        and 'Polaris/Customizations/Design/AppleProColors.swift' in project
        and 'AppleProColors.canvas, AppleProColors.surface' in read('PolarisWidget/PolarisWidget.swift')
        and 'appleProCardSurface' in read('Polaris/Core/Design/AppleUI.swift')
        and 'appleProCardSurface' in read('Polaris/Features/Device/Views/DeviceSharedViews.swift'),
        'Apple Pro shared phone, widget and native phone chrome design')
require('AppleProSettingsGroup(title: "车辆与诊断")' in mine
        and 'AppleProSettingsGroup(title: "应用与支持")' in mine
        and 'AppleProSettingsRow(title: "坐垫联动"' in mine
        and 'Toggle("", isOn: seatLinkBinding)' in mine
        and 'AppleProHeaderButton(symbol: icon, label: label' in device_view
        and 'AppleProSectionLabel(title: "车辆控制")' in vehicle_view
        and 'AppleProSettingsLink(title: "诊断日志"' in settings_entries,
        'Apple Pro page layout preserves settings routing and vehicle bindings')
require('acquireBattery' in read('PolarisIntegration/PolarisBLEHooks.swift'), 'battery conflict guard')
require('DashboardTelemetryAdapter.projectionSnapshot()' in read('Polaris/Customizations/Projection/BMSOverlayBurnIn.swift')
        and 'controller: projectionController(now: now)' in read('Polaris/Features/Dashboard/DashboardTelemetryAdapter.swift'),
        'CarPlay reads shared controller and battery snapshot')

# Overlay refresh must not keep a timer running when disabled, or resurrect an old HUD.
overlay = read("Polaris/Customizations/Projection/BMSOverlayBurnIn.swift")
mirror = read("Polaris/Customizations/Projection/MirrorView.swift")
require("refreshTimer?.invalidate()" in overlay and "refreshTimer = nil" in overlay
        and "guard BMSOverlayConfig.enabled else {\n            stopAutoRefresh()" in overlay
        and "BMSOverlayConfig.enabled = value\n                overlaySource.synchronizeEnabled()" in mirror,
        "CarPlay overlay enable/disable timer lifecycle")

# The shared CI context and immutable two-canvas placement cache avoid per-frame setup.
transcoder = read("Polaris/Customizations/Projection/CPVideoTranscoder.swift")
render_resources = read("Polaris/Customizations/Projection/ProjectionRenderResources.swift")
require("static let compositor = CIContext(" in render_resources
        and "PolarisProjectionRenderResources.compositor" in transcoder
        and "private lazy var compositor" not in transcoder
        and transcoder.count("colorSpace: PolarisProjectionRenderResources.colorSpace") == 2
        and "placements.count == 2" in read("Polaris/Customizations/Projection/OverlayPlacementCache.swift")
        and "PolarisOverlayPlacementCache" in overlay
        and "placedOverlay(canvasWidth: canvasWidth, canvasHeight: canvasHeight).composited(over: base)" in overlay,
        "bounded immutable CarPlay overlay placement cache")

# A late codec callback may not complete a later submission; wait without polling.
require("private let encodeLock = NSCondition()" in transcoder
        and "encodeSubmissionLock.try()" in transcoder
        and "encodeLock.wait(until: deadline)" in transcoder
        and "sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: ticket)" in transcoder
        and "guard encodeTickets.accepts(ticket), encodedResult == nil else" in transcoder
        and transcoder.count("encodeTickets.cancel()") == 4
        and "Thread.sleep(forTimeInterval: 0.005)" not in transcoder,
        "CarPlay encoder callback identity and wakeup")

# Queue admission and reset ordering are guarded; old callbacks cannot publish into new sessions.
require("DashboardDecodeBacklog(limit: 45)" in transcoder
        and "self.decodeBacklog.finish()" in transcoder
        and "self.isDecodeGenerationCurrent(generation)" in transcoder
        and "decodeBacklog.reset()" in transcoder
        and "guard decodeBacklog.accepts(generation)" in transcoder
        and "backlogCount = 0" not in transcoder,
        "bounded CarPlay decode backlog and generation isolation")

# Retirement must follow the actual encoder-use critical section, not a guessed timer.
# Pixel buffer reuse must be owned by Core Video and bounded separately per consumer.
require("encoderRetirementQueue.async { [self] in" in transcoder
        and "encodeSubmissionLock.lock()" in transcoder
        and "defer { encodeSubmissionLock.unlock() }" in transcoder
        and "asyncAfter(deadline: .now() + 0.5)" not in transcoder
        and "CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(" in render_resources
        and "kCVPixelBufferPoolAllocationThresholdKey: 4" in render_resources
        and "private let scaledPool = PolarisRenderBufferPool()" in transcoder
        and "private let overlayPool = PolarisRenderBufferPool()" in transcoder
        and "CPError" not in render_resources
        and "scaledSlots" not in transcoder
        and "scaled = try fittedBuffer(image, width: targetWidth, height: targetHeight" in transcoder,
        "CarPlay encoder retirement and bounded render buffer ownership")

# Validate source ownership, base drift and the exact active XcodeGen replacement set.
from customization_overlay import validate_overlay
try:
    validate_overlay(root, json.loads(read("PolarisIntegration/CustomizationOverlay.json")), cfg, project)
except ValueError as exc:
    require(False, str(exc))
print("Polaris physical customization boundaries verified.")

# Apple Pro device detail composition covers every host device route, including
# the three manufacturer-specific meter pages reached from the shared battery panel.
for path in ["Polaris/Features/Device/Views/BMSDetailView.swift","Polaris/Features/Device/Views/BlueBabeMeterDetailView.swift","Polaris/Features/Device/Views/ChargerDetailView.swift","Polaris/Features/Device/Views/DLMeterDetailView.swift","Polaris/Features/Device/Views/DianjingDetailView.swift","Polaris/Features/Device/Views/HeadlightDetailView.swift","Polaris/Features/Device/Views/LampDetailView.swift","Polaris/Features/Device/Views/ZxMeterDetailView.swift","Polaris/Customizations/Device/ControllerDeviceDetail.swift","Polaris/Features/Device/Dashcam/DashcamDetailView.swift"]:
    require("AppleProDeviceDetailStack" in read(path), "shared device detail layout: " + path)
    require("AppleProDeviceSection(" in read(path), "device detail hierarchy: " + path)
require("AppleProColors.selectionInk" in read("Polaris/Features/Dashboard/DashboardEntryView.swift"), "fallback dashboard chrome")

require("native_gallery_layout().items()" in runtime_adapter
        and "appleProSelection(style == value)" in read("Polaris/Features/Dashboard/NativeThemeGallery.swift")
        and "AppleProSectionLabel(title: \"连接与投屏\")" in read("Polaris/Customizations/Projection/MirrorView+Settings.swift")
        and "appleProSelection(filter == option)" in read("Polaris/Features/Device/Dashcam/DashcamFilesView.swift")
        and "AppleProPalette.accentDark" in read("Polaris/Branding/StartupAnimation.swift"),
        "Apple Pro instrument, auxiliary settings and launch chrome")

charge_widget = read("PolarisWidget/ChargeLiveActivity.swift")
require('AppleProWidgetStyle.chargeTint(stale: context.isStale)' in charge_widget
        and 'AppleProWidgetStyle.chargeTint(stale: stale)' in charge_widget
        and '上次更新 ' in charge_widget
        and 'Text(stale ? "--"' not in charge_widget
        and 'TimelineView(' not in charge_widget
        and 'AppleProWidgetStyle.islandAccent' in read("PolarisWidget/CastLiveActivity.swift")
        and 'AppleProWidgetStyle.chargeBadgeInk' in read("PolarisWidget/PolarisWidget.swift"),
        "Apple Pro widget style and consistent stale charge display")

require("AppleProBatteryStyle.barGradient" in read("Polaris/Features/Vehicle/BatterySheet.swift")
        and "heroPulse" not in read("Polaris/Features/Vehicle/BatterySheet.swift")
        and "appleProSelection(on)" in read("Polaris/Features/Vehicle/TireSheet.swift")
        and "AppleProHeaderControl(symbol: icon" in read("Polaris/Features/Vehicle/MessageInboxView.swift")
        and "AppleProColors.selectionFill" in read("Polaris/Features/Vehicle/VehiclePickerSheet.swift"),
        "Apple Pro vehicle auxiliary surfaces and native device symbols")

subprocess.run(["python3", str(root / "branding/make_icon.py"), "--check"], check=True)

controller_scan_bridge = runtime_adapter.split("public struct PolarisControllerScanPanel<", 1)[1].split("public struct PolarisInstrumentDiagnosticLogs", 1)[0]
require('Label("控制器设置"' not in controller_scan_bridge
        and 'emptyContent()' in controller_scan_bridge
        and '.task(id: refreshID)' in controller_scan_bridge
        and '15_000_000_000' in controller_scan_bridge
        and 'controllerRefreshID = UUID()' in device_scan
        and 'scanIsActive' in device_scan
        and 'Text("品牌协议")' in controller_views,
        'single controller protocol entry, common scan status and timed native scanner')
