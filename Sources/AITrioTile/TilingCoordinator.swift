import AITileCore
import AppKit
import Combine
import Foundation

@MainActor
final class TilingCoordinator: ObservableObject {
    @Published var config: AppConfig
    @Published private(set) var screens: [ScreenDescriptor] = []
    @Published private(set) var axTrusted: Bool = false
    @Published private(set) var stageManagerEnabled: Bool = false
    @Published private(set) var isTiling: Bool = false
    @Published private(set) var lastReport: TilingRunReport?
    @Published private(set) var hotkeyError: String?
    @Published private(set) var loginItemEnabled: Bool = false
    @Published private(set) var loginItemStatusText: String = ""
    @Published private(set) var runningBundleIDs: Set<String> = []
    @Published private(set) var statusBannerMessage: String?

    let store: ConfigFileStore
    let hotkeyManager: GlobalHotkeyManager

    private let tilingQueue = DispatchQueue(label: "io.github.hongtang-me.ai-trio-tile.tiling", qos: .userInitiated)
    private var screenChangeWorkItem: DispatchWorkItem?
    private var appLaunchWorkItems: [String: DispatchWorkItem] = [:]
    private var lastTopologySignature: String = ""
    private var axPollTimer: Timer?
    private var saveWorkItem: DispatchWorkItem?
    private var lockedPreviewAXTrusted: Bool?

    var onActivePresetChanged: ((TilePreset) -> Void)?

    init(store: ConfigFileStore = ConfigFileStore(), registerHotkeys: Bool = true) {
        self.store = store
        self.hotkeyManager = GlobalHotkeyManager()
        let loaded = store.load()
        self.config = loaded.config

        refreshSystemState()
        lastTopologySignature = DisplayResolver.topologySignature(for: screens)

        if registerHotkeys {
            applyHotkeys()
            startAXPollTimerIfNeeded()
        }
    }

    func shutdown() {
        axPollTimer?.invalidate()
        axPollTimer = nil
        screenChangeWorkItem?.cancel()
        screenChangeWorkItem = nil
        saveWorkItem?.cancel()
        saveWorkItem = nil
        for item in appLaunchWorkItems.values {
            item.cancel()
        }
        appLaunchWorkItems.removeAll()
        persistConfig(immediate: true)
        hotkeyManager.unregisterAll()
    }

    // MARK: - Computed Helpers

    var activePreset: TilePreset {
        config.activePreset
    }

    func resolvedDisplay(for preset: TilePreset, cliOverride: String? = nil) -> ResolvedDisplay? {
        DisplayResolver.resolve(
            screens: screens,
            preference: preset.displayPreference,
            cliDisplayQuery: cliOverride
        )
    }

    var activeResolvedDisplay: ResolvedDisplay? {
        resolvedDisplay(for: activePreset)
    }

    func isAppRunning(_ bundleID: String) -> Bool {
        runningBundleIDs.contains(bundleID)
    }

    // MARK: - System State Refresh

    func refreshSystemState() {
        screens = ScreenInspector.currentScreens()
        axTrusted = lockedPreviewAXTrusted ?? AccessibilityEngine.isTrusted(prompt: false)
        stageManagerEnabled = AccessibilityEngine.isStageManagerEnabled()
        loginItemEnabled = LoginItemManager.isEnabled
        loginItemStatusText = LoginItemManager.statusDescription
        refreshRunningApps()

        if axTrusted {
            axPollTimer?.invalidate()
            axPollTimer = nil
        } else {
            startAXPollTimerIfNeeded()
        }
    }

    func injectPreviewState(axTrusted: Bool, lastReport: TilingRunReport?) {
        self.lockedPreviewAXTrusted = axTrusted
        self.axTrusted = axTrusted
        self.lastReport = lastReport
    }

    func refreshRunningApps() {
        let ids = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        runningBundleIDs = Set(ids)
    }

    private func startAXPollTimerIfNeeded() {
        guard !axTrusted, axPollTimer == nil else { return }
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nowTrusted = AccessibilityEngine.isTrusted(prompt: false)
                if nowTrusted != self.axTrusted {
                    self.axTrusted = nowTrusted
                    if nowTrusted {
                        self.axPollTimer?.invalidate()
                        self.axPollTimer = nil
                    }
                }
            }
        }
    }

    func requestAccessibilityPermission() {
        _ = AccessibilityEngine.isTrusted(prompt: true)
        AccessibilityEngine.openAccessibilitySettings()
        refreshSystemState()
    }

    // MARK: - Persistence & Hotkey Sync

    func persistConfig(immediate: Bool = false) {
        let normalized = config.normalized()
        if normalized != config {
            config = normalized
        }
        saveWorkItem?.cancel()
        if immediate {
            try? store.save(config)
        } else {
            let snapshot = config
            let item = DispatchWorkItem { [store] in
                try? store.save(snapshot)
            }
            saveWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
        }
    }

    func applyHotkeys() {
        let presetCombos: [(UUID, HotkeyCombo)] = config.presets.compactMap { preset in
            guard let combo = preset.hotkey else { return nil }
            return (preset.id, combo)
        }
        hotkeyManager.register(
            globalHotkey: config.globalHotkey,
            onGlobalTrigger: { [weak self] in
                self?.tileActivePreset()
            },
            presetHotkeys: presetCombos,
            onPresetTrigger: { [weak self] presetID in
                guard let self,
                      let preset = self.config.presets.first(where: { $0.id == presetID }) else { return }
                self.selectPreset(preset.id)
                self.tilePreset(preset)
            }
        )
        hotkeyError = hotkeyManager.lastRegistrationError
    }

    func setGlobalHotkey(_ combo: HotkeyCombo?) {
        config.globalHotkey = combo
        persistConfig(immediate: true)
        applyHotkeys()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let result = LoginItemManager.setEnabled(enabled)
        loginItemEnabled = LoginItemManager.isEnabled
        loginItemStatusText = LoginItemManager.statusDescription
        config.launchAtLogin = loginItemEnabled
        persistConfig(immediate: true)
        if case .failure(let error) = result {
            statusBannerMessage = "开机自启设置失败：\(error.localizedDescription)"
        } else {
            statusBannerMessage = nil
        }
    }

    // MARK: - Preset Management CRUD

    func selectPreset(_ id: UUID) {
        guard config.presets.contains(where: { $0.id == id }) else { return }
        config.activePresetID = id
        persistConfig(immediate: true)
        onActivePresetChanged?(activePreset)
    }

    @discardableResult
    func addPreset(mode: LayoutMode = .quad2x2) -> TilePreset {
        let baseName: String
        switch mode {
        case .quad2x2: baseName = "自定义四分屏"
        case .threeColumns: baseName = "自定义三等分"
        case .twoColumns: baseName = "自定义两等分"
        }
        var name = baseName
        var suffix = 2
        while config.presets.contains(where: { $0.name == name }) {
            name = "\(baseName) \(suffix)"
            suffix += 1
        }
        let slots = mode.orderedRoles.map { SlotAssignment(role: $0, app: nil) }
        let preset = TilePreset(
            name: name,
            layoutMode: mode,
            split: .balanced,
            slots: slots,
            displayPreference: .autoExternal,
            isBuiltIn: false
        )
        config.presets.append(preset)
        config.activePresetID = preset.id
        persistConfig(immediate: true)
        onActivePresetChanged?(preset)
        return preset
    }

    @discardableResult
    func duplicatePreset(_ id: UUID) -> TilePreset? {
        guard let original = config.presets.first(where: { $0.id == id }) else { return nil }
        var copy = original
        copy.id = UUID()
        copy.isBuiltIn = false
        copy.hotkey = nil
        var candidateName = "\(original.name) 副本"
        var suffix = 2
        while config.presets.contains(where: { $0.name == candidateName }) {
            candidateName = "\(original.name) 副本 \(suffix)"
            suffix += 1
        }
        copy.name = candidateName
        config.presets.append(copy)
        config.activePresetID = copy.id
        persistConfig(immediate: true)
        onActivePresetChanged?(copy)
        return copy
    }

    func deletePreset(_ id: UUID) {
        guard config.presets.count > 1 else { return }
        config.presets.removeAll { $0.id == id }
        if config.activePresetID == id {
            config.activePresetID = config.presets[0].id
        }
        persistConfig(immediate: true)
        applyHotkeys()
        onActivePresetChanged?(activePreset)
    }

    func updatePreset(_ updated: TilePreset, reRegisterHotkeys: Bool = false) {
        guard let idx = config.presets.firstIndex(where: { $0.id == updated.id }) else { return }
        config.presets[idx] = updated.normalized()
        persistConfig(immediate: reRegisterHotkeys)
        if reRegisterHotkeys {
            applyHotkeys()
        }
        if updated.id == config.activePresetID {
            onActivePresetChanged?(config.presets[idx])
        }
    }

    func updateSplit(_ split: SplitConfiguration, for presetID: UUID) {
        guard let idx = config.presets.firstIndex(where: { $0.id == presetID }) else { return }
        config.presets[idx].split = split.clamped()
        persistConfig(immediate: false)
    }

    func resetSplit(for presetID: UUID) {
        guard let idx = config.presets.firstIndex(where: { $0.id == presetID }) else { return }
        config.presets[idx].split.horizontalRatio = 0.5
        config.presets[idx].split.verticalRatio = 0.5
        persistConfig(immediate: true)
    }

    func resetAllDefaults() {
        config = .defaultConfig
        persistConfig(immediate: true)
        applyHotkeys()
        onActivePresetChanged?(activePreset)
    }

    // MARK: - Display Change & App Launch Automation

    func handleScreenParametersChanged() {
        screens = ScreenInspector.currentScreens()
        let newSignature = DisplayResolver.topologySignature(for: screens)
        guard newSignature != lastTopologySignature else { return }
        lastTopologySignature = newSignature

        guard config.autoTileOnDisplayChange else { return }
        axTrusted = AccessibilityEngine.isTrusted(prompt: false)
        guard axTrusted else { return }

        screenChangeWorkItem?.cancel()
        let delay = config.displayChangeDebounceSeconds
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.config.autoTileOnDisplayChange else { return }
                // Non-intrusive re-tile on display change: only tile already running windows, never auto-launch closed apps
                self.tileActivePreset(allowAutoLaunch: false)
            }
        }
        screenChangeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func handleApplicationLaunched(bundleID: String) {
        refreshRunningApps()
        guard config.autoTileOnAppLaunch else { return }
        guard activePreset.slots.contains(where: { $0.app?.bundleID == bundleID }) else { return }
        axTrusted = AccessibilityEngine.isTrusted(prompt: false)
        guard axTrusted else { return }

        appLaunchWorkItems[bundleID]?.cancel()
        let presetSnapshot = activePreset
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.config.autoTileOnAppLaunch else { return }
                self.tilePreset(
                    presetSnapshot,
                    allowAutoLaunch: false,
                    onlyBundleID: bundleID
                )
            }
        }
        appLaunchWorkItems[bundleID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    func handleApplicationTerminated() {
        refreshRunningApps()
    }

    // MARK: - Asynchronous Non-Blocking Tiling

    func tileActivePreset(
        allowAutoLaunch: Bool? = nil,
        cliDisplayOverride: String? = nil,
        dryRun: Bool = false
    ) {
        tilePreset(
            activePreset,
            allowAutoLaunch: allowAutoLaunch,
            cliDisplayOverride: cliDisplayOverride,
            dryRun: dryRun
        )
    }

    func tilePreset(
        _ preset: TilePreset,
        allowAutoLaunch: Bool? = nil,
        cliDisplayOverride: String? = nil,
        dryRun: Bool = false,
        onlyBundleID: String? = nil
    ) {
        guard !isTiling else { return }
        refreshSystemState()

        let shouldAutoLaunch = allowAutoLaunch ?? config.autoLaunchMissingApps
        let raiseWindows = config.raiseTiledWindows
        let screensSnapshot = screens
        let stageOn = stageManagerEnabled

        isTiling = true
        tilingQueue.async { [weak self] in
            let report = Self.executeTilingSynchronously(
                preset: preset,
                screens: screensSnapshot,
                allowAutoLaunch: shouldAutoLaunch,
                raiseTiledWindows: raiseWindows,
                stageManagerEnabled: stageOn,
                cliDisplayOverride: cliDisplayOverride,
                dryRun: dryRun,
                onlyBundleID: onlyBundleID,
                verbose: false
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTiling = false
                self.lastReport = report
                self.axTrusted = report.axTrusted
                self.refreshRunningApps()
            }
        }
    }

    // MARK: - Core Synchronous Tiling Engine (Used by Both Background Queue & One-Shot CLI)

    nonisolated static func executeTilingSynchronously(
        preset: TilePreset,
        screens: [ScreenDescriptor],
        allowAutoLaunch: Bool,
        raiseTiledWindows: Bool,
        stageManagerEnabled: Bool,
        cliDisplayOverride: String? = nil,
        dryRun: Bool = false,
        onlyBundleID: String? = nil,
        verbose: Bool = false
    ) -> TilingRunReport {
        let trusted = AccessibilityEngine.isTrusted(prompt: false)
        let resolved = DisplayResolver.resolve(
            screens: screens,
            preference: preset.displayPreference,
            cliDisplayQuery: cliDisplayOverride
        )

        guard let display = resolved else {
            return TilingRunReport(
                timestamp: Date(),
                presetID: preset.id,
                presetName: preset.name,
                resolvedDisplay: nil,
                axTrusted: trusted,
                stageManagerEnabled: stageManagerEnabled,
                results: [],
                errorMessage: "未检测到可用显示器"
            )
        }

        let slotRects = GeometryEngine.computeSlotRects(
            for: preset.layoutMode,
            split: preset.split,
            in: display.axVisibleRect
        )

        let activeAssignments: [(SlotRole, AppBinding, CGRect)] = preset.slots.compactMap { slot in
            guard let app = slot.app, let rect = slotRects[slot.role] else { return nil }
            if let only = onlyBundleID, app.bundleID != only { return nil }
            return (slot.role, app, rect)
        }

        if verbose {
            print("Preset: \(preset.name) [\(preset.layoutMode.rawValue)]")
            print("Display: \(display.screen.name) (\(display.matchReason)) AX visible=\(display.axVisibleRect)")
            print("AXTrusted: \(trusted) | StageManager: \(stageManagerEnabled) | AutoLaunch: \(allowAutoLaunch)")
        }

        if !trusted && !dryRun {
            let deniedResults = activeAssignments.map { role, app, rect in
                WindowPlacementResult(
                    role: role,
                    app: app,
                    targetRect: rect,
                    beforeRect: nil,
                    actualRect: nil,
                    status: .axDenied,
                    attempts: 0,
                    crossDisplayMoved: false,
                    note: "需在「系统设置 → 隐私与安全性 → 辅助功能」中授权"
                )
            }
            return TilingRunReport(
                timestamp: Date(),
                presetID: preset.id,
                presetName: preset.name,
                resolvedDisplay: display,
                axTrusted: false,
                stageManagerEnabled: stageManagerEnabled,
                results: deniedResults,
                errorMessage: "未获得辅助功能权限"
            )
        }

        // Dry run: only inspect current windows without moving anything
        if dryRun {
            let previewResults = activeAssignments.map { role, app, rect -> WindowPlacementResult in
                guard let running = AccessibilityEngine.runningApplication(for: app) else {
                    let installedURL = AccessibilityEngine.resolvedAppURL(for: app)
                    return WindowPlacementResult(
                        role: role,
                        app: app,
                        targetRect: rect,
                        beforeRect: nil,
                        actualRect: nil,
                        status: installedURL != nil ? .notRunning : .appNotInstalled,
                        attempts: 0,
                        crossDisplayMoved: false,
                        note: installedURL != nil ? "未运行（path=\(installedURL!.path)）" : "未找到应用"
                    )
                }
                let win = trusted ? AccessibilityEngine.bestStandardWindow(for: running) : nil
                let frame = win.flatMap { AccessibilityEngine.axFrame($0) }
                let pathStr = running.bundleURL?.path ?? app.fallbackPath
                let note: String
                if !trusted {
                    note = "running pid=\(running.processIdentifier) path=\(pathStr) (需辅助功能权限读取窗口)"
                } else if win == nil {
                    note = "running pid=\(running.processIdentifier) path=\(pathStr) (无可见标准窗口)"
                } else {
                    note = "running pid=\(running.processIdentifier) path=\(pathStr)"
                }
                return WindowPlacementResult(
                    role: role,
                    app: app,
                    targetRect: rect,
                    beforeRect: frame,
                    actualRect: frame,
                    status: .dryRun,
                    attempts: 0,
                    crossDisplayMoved: false,
                    note: note
                )
            }
            if verbose {
                for r in previewResults {
                    let targetStr = "(\(Int(r.targetRect.minX)),\(Int(r.targetRect.minY))) \(Int(r.targetRect.width))×\(Int(r.targetRect.height))"
                    let actualStr = r.actualRect.map { "(\(Int($0.minX)),\(Int($0.minY))) \(Int($0.width))×\(Int($0.height))" } ?? "n/a"
                    print("  [\(r.role.displayName)] \(r.app.label) (\(r.app.bundleID)) | \(r.status.rawValue) | target=\(targetStr) current=\(actualStr) | \(r.note ?? "")")
                }
            }
            return TilingRunReport(
                timestamp: Date(),
                presetID: preset.id,
                presetName: preset.name,
                resolvedDisplay: display,
                axTrusted: trusted,
                stageManagerEnabled: stageManagerEnabled,
                results: previewResults,
                errorMessage: nil
            )
        }

        // Hide excluded apps (e.g. hide Gemini when switching to classic 2-column preset)
        if onlyBundleID == nil && !preset.hiddenBundleIDs.isEmpty {
            var didHideAny = false
            for hideID in preset.hiddenBundleIDs {
                for running in NSRunningApplication.runningApplications(withBundleIdentifier: hideID) {
                    if !running.isHidden {
                        running.hide()
                        didHideAny = true
                    }
                }
            }
            if didHideAny {
                Thread.sleep(forTimeInterval: 0.15)
            }
        }

        // Phase 1: Unhide running apps and optionally launch missing / windowless apps
        var waitingBundleIDs = Set<String>()
        var didUnhide = false

        for (_, appBinding, _) in activeAssignments {
            if let running = AccessibilityEngine.runningApplication(for: appBinding) {
                if running.isHidden {
                    running.unhide()
                    didUnhide = true
                }
                if AccessibilityEngine.bestStandardWindow(for: running) == nil {
                    if allowAutoLaunch {
                        if verbose { print("Reopening window for running app: \(appBinding.label)") }
                        _ = AccessibilityEngine.launchOrReopen(appBinding, activates: false)
                        waitingBundleIDs.insert(appBinding.bundleID)
                    } else if onlyBundleID != nil {
                        // Newly launched app may still be constructing its main window
                        waitingBundleIDs.insert(appBinding.bundleID)
                    }
                }
            } else if allowAutoLaunch {
                if AccessibilityEngine.resolvedAppURL(for: appBinding) != nil {
                    if verbose { print("Launching app: \(appBinding.label) (\(appBinding.bundleID))") }
                    _ = AccessibilityEngine.launchOrReopen(appBinding, activates: false)
                    waitingBundleIDs.insert(appBinding.bundleID)
                }
            }
        }

        if didUnhide {
            Thread.sleep(forTimeInterval: 0.22)
        }

        // Phase 2: Tile already-ready windows immediately so desktop responds briskly,
        // then wait for newly-launched apps' main windows asynchronously on this background thread!
        var resultsByRole: [SlotRole: WindowPlacementResult] = [:]
        var readyForStageAndRaise: [(AppBinding, NSRunningApplication, AXUIElement, CGRect)] = []
        var pendingAssignments: [(SlotRole, AppBinding, CGRect)] = []

        func prepareReadyItem(_ role: SlotRole, _ appBinding: AppBinding, _ targetRect: CGRect) -> (NSRunningApplication, AXUIElement, Bool)? {
            guard let running = AccessibilityEngine.runningApplication(for: appBinding),
                  let win = AccessibilityEngine.bestStandardWindow(for: running) else {
                return nil
            }
            let exitedFS = AccessibilityEngine.restoreWindowIfNeeded(running, window: win)
            return (running, win, exitedFS)
        }

        var exitedAnyFS = false
        var immediateReady: [(SlotRole, AppBinding, NSRunningApplication, AXUIElement, CGRect)] = []

        for (role, appBinding, targetRect) in activeAssignments {
            if let (running, win, exitedFS) = prepareReadyItem(role, appBinding, targetRect) {
                exitedAnyFS = exitedAnyFS || exitedFS
                immediateReady.append((role, appBinding, running, win, targetRect))
            } else if waitingBundleIDs.contains(appBinding.bundleID) {
                pendingAssignments.append((role, appBinding, targetRect))
            } else {
                let isRunning = AccessibilityEngine.runningApplication(for: appBinding) != nil
                let isInstalled = AccessibilityEngine.resolvedAppURL(for: appBinding) != nil
                let status: WindowPlacementStatus = isRunning ? .noWindow : (isInstalled ? .notRunning : .appNotInstalled)
                resultsByRole[role] = WindowPlacementResult(
                    role: role,
                    app: appBinding,
                    targetRect: targetRect,
                    beforeRect: nil,
                    actualRect: nil,
                    status: status,
                    attempts: 0,
                    crossDisplayMoved: false,
                    note: isRunning ? "应用运行中但无可用标准窗口" : (isInstalled ? "应用未运行（未开启自动拉起）" : "未找到应用安装包")
                )
            }
        }

        if exitedAnyFS {
            Thread.sleep(forTimeInterval: 0.75)
        }

        // Wait for pending launched apps before Stage Manager merge so all windows merge cleanly together
        if !pendingAssignments.isEmpty {
            let deadline = Date().addingTimeInterval(12.0)
            var activatedRetryDone = false
            var remaining = pendingAssignments

            while !remaining.isEmpty && Date() < deadline {
                var nextRemaining: [(SlotRole, AppBinding, CGRect)] = []
                for item in remaining {
                    if let (running, win, exitedFS) = prepareReadyItem(item.0, item.1, item.2) {
                        if exitedFS { Thread.sleep(forTimeInterval: 0.75) }
                        immediateReady.append((item.0, item.1, running, win, item.2))
                    } else {
                        nextRemaining.append(item)
                    }
                }
                remaining = nextRemaining
                if remaining.isEmpty { break }

                if !activatedRetryDone && Date().addingTimeInterval(8.5) > deadline {
                    activatedRetryDone = true
                    for item in remaining {
                        if let running = AccessibilityEngine.runningApplication(for: item.1),
                           AccessibilityEngine.bestStandardWindow(for: running) == nil {
                            _ = AccessibilityEngine.launchOrReopen(item.1, activates: true)
                        }
                    }
                }
                Thread.sleep(forTimeInterval: 0.2)
            }

            // Record any apps that timed out waiting for a window
            for (role, appBinding, targetRect) in remaining {
                let isRunning = AccessibilityEngine.runningApplication(for: appBinding) != nil
                resultsByRole[role] = WindowPlacementResult(
                    role: role,
                    app: appBinding,
                    targetRect: targetRect,
                    beforeRect: nil,
                    actualRect: nil,
                    status: isRunning ? .noWindow : .notRunning,
                    attempts: 0,
                    crossDisplayMoved: false,
                    note: "等待应用主窗口超时"
                )
            }
        }

        // Stage Manager group merge when Stage Manager is active and multiple windows are tiled
        if stageManagerEnabled && immediateReady.count > 1 && onlyBundleID == nil {
            let stageItems = immediateReady.map { ($0.1, $0.2, $0.3, $0.4) }
            AccessibilityEngine.mergeStageManagerGroup(ready: stageItems, in: display.axVisibleRect)
        }

        // Place each ready window with 2-pass verification
        for (role, appBinding, running, win, targetRect) in immediateReady {
            let result = AccessibilityEngine.placeWindow(
                win,
                role: role,
                appBinding: appBinding,
                to: targetRect,
                in: display.axVisibleRect,
                verbose: verbose
            )
            resultsByRole[role] = result
            readyForStageAndRaise.append((appBinding, running, win, targetRect))
        }

        // Raise placed windows cleanly so all tiled quadrants are visible
        if raiseTiledWindows && !readyForStageAndRaise.isEmpty {
            if !stageManagerEnabled {
                for (_, running, win, _) in readyForStageAndRaise {
                    AccessibilityEngine.bringAppToFront(running, window: win)
                }
            } else {
                for (_, _, win, _) in readyForStageAndRaise {
                    AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                }
            }
        }

        let orderedResults = activeAssignments.compactMap { resultsByRole[$0.0] }

        if verbose {
            for r in orderedResults {
                let targetStr = "(\(Int(r.targetRect.minX)),\(Int(r.targetRect.minY))) \(Int(r.targetRect.width))×\(Int(r.targetRect.height))"
                let actualStr = r.actualRect.map { "(\(Int($0.minX)),\(Int($0.minY))) \(Int($0.width))×\(Int($0.height))" } ?? "n/a"
                let deltaStr = r.maxDelta.map { "Δ=\(Int(round($0)))pt" } ?? ""
                print("  [\(r.role.displayName)] \(r.app.label) (\(r.app.bundleID)) | \(r.status.rawValue) \(deltaStr) | target=\(targetStr) actual=\(actualStr) \(r.note ?? "")")
            }
        }

        return TilingRunReport(
            timestamp: Date(),
            presetID: preset.id,
            presetName: preset.name,
            resolvedDisplay: display,
            axTrusted: trusted,
            stageManagerEnabled: stageManagerEnabled,
            results: orderedResults,
            errorMessage: nil
        )
    }
}
