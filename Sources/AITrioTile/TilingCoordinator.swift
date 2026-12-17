import AITileCore
import AppKit
import Combine
import Foundation

struct SlotRecommendationItem: Identifiable, Hashable, Sendable {
    var id: String { binding.bundleID }
    let binding: AppBinding
    let reason: String
    let isRunning: Bool
    let confidence: Double
}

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
    @Published private(set) var currentRecommendation: LayoutRecommendation?
    @Published private(set) var habitSampleCount: Int = 0
    @Published private(set) var habitGoldenRatioCount: Int = 0

    let store: ConfigFileStore
    let habitStore: HabitFileStore
    let hotkeyManager: GlobalHotkeyManager

    private struct AcceptedRecommendationContext {
        let recommendation: LayoutRecommendation
        let previousPresetID: UUID
        let acceptedAt: Date
        let displayKey: String
    }

    private let tilingQueue = DispatchQueue(label: "io.github.hongtang-me.ai-trio-tile.tiling", qos: .userInitiated)
    private let persistQueue = DispatchQueue(label: "io.github.hongtang-me.ai-trio-tile.persist", qos: .utility)
    private let liveResizeController = LiveResizeController()
    private var screenChangeWorkItem: DispatchWorkItem?
    private var appLaunchWorkItems: [String: DispatchWorkItem] = [:]
    private var lastTopologySignature: String = ""
    private var axPollTimer: Timer?
    private var saveWorkItem: DispatchWorkItem?
    private var habitSaveWorkItem: DispatchWorkItem?
    private var passiveObserveWorkItem: DispatchWorkItem?
    private var lastPassiveObservationTime: CFAbsoluteTime = 0
    private var lastActiveTileTime: CFAbsoluteTime = 0
    private var lockedPreviewAXTrusted: Bool?
    private var habitEngine = HabitEngine()
    private var habitsLoadedFromDisk = false
    private var lastAcceptedRecommendation: AcceptedRecommendationContext?

    var onActivePresetChanged: ((TilePreset) -> Void)?

    init(
        store: ConfigFileStore = ConfigFileStore(),
        habitStore: HabitFileStore = HabitFileStore(),
        registerHotkeys: Bool = true
    ) {
        self.store = store
        self.habitStore = habitStore
        self.hotkeyManager = GlobalHotkeyManager()
        let loaded = store.load()
        self.config = loaded.config
        self.loginItemEnabled = loaded.config.launchAtLogin
        self.loginItemStatusText = loaded.config.launchAtLogin ? "已开启开机自启" : "未开启"

        refreshLightweightState()
        lastTopologySignature = DisplayResolver.topologySignature(for: screens)

        // Load habits.json strictly off the main thread so startup & status bar init stay 0 ms I/O
        let habitStoreRef = habitStore
        persistQueue.async { [weak self] in
            let loadedSnapshot = habitStoreRef.load()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.habitsLoadedFromDisk else { return }
                    self.habitsLoadedFromDisk = true
                    var merged = HabitEngine(snapshot: loadedSnapshot)
                    for earlyEvent in self.habitEngine.events {
                        merged.recordEvent(earlyEvent)
                    }
                    self.habitEngine = merged
                    self.syncHabitDerivedState()
                }
            }
        }

        if registerHotkeys {
            applyHotkeys()
            startAXPollTimerIfNeeded()
        }
    }

    func shutdown() {
        liveResizeController.cancelSession()
        axPollTimer?.invalidate()
        axPollTimer = nil
        screenChangeWorkItem?.cancel()
        screenChangeWorkItem = nil
        saveWorkItem?.cancel()
        saveWorkItem = nil
        habitSaveWorkItem?.cancel()
        habitSaveWorkItem = nil
        passiveObserveWorkItem?.cancel()
        passiveObserveWorkItem = nil
        for item in appLaunchWorkItems.values {
            item.cancel()
        }
        appLaunchWorkItems.removeAll()

        let finalSnapshot = config
        let storeRef = store
        let finalHabits = habitEngine.snapshot
        let habitStoreRef = habitStore
        let shouldFlushHabits = habitsLoadedFromDisk || !finalHabits.events.isEmpty
        Self.flushPersistSynchronously(
            snapshot: finalSnapshot,
            to: storeRef,
            habitsSnapshot: shouldFlushHabits ? finalHabits : nil,
            to: habitStoreRef,
            on: persistQueue
        )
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

    func ratioBounds(for preset: TilePreset, cliOverride: String? = nil) -> GeometryEngine.QuadRatioBounds {
        guard config.enforceMinSizeBounds,
              let disp = resolvedDisplay(for: preset, cliOverride: cliOverride) else {
            return .unconstrained
        }
        switch preset.layoutMode {
        case .quad2x2:
            return GeometryEngine.computeQuadRatioBounds(
                for: preset,
                in: disp.axVisibleRect,
                minSizes: config.effectiveMinSizes
            )
        case .twoColumns:
            return GeometryEngine.computeTwoColumnRatioBounds(
                for: preset,
                in: disp.axVisibleRect,
                minSizes: config.effectiveMinSizes
            )
        case .threeColumns:
            return .unconstrained
        }
    }

    func threeColumnBounds(for preset: TilePreset, cliOverride: String? = nil) -> GeometryEngine.ThreeColumnRatioBounds {
        guard config.enforceMinSizeBounds,
              preset.layoutMode == .threeColumns,
              let disp = resolvedDisplay(for: preset, cliOverride: cliOverride) else {
            return .unconstrained
        }
        return GeometryEngine.computeThreeColumnRatioBounds(
            for: preset,
            in: disp.axVisibleRect,
            minSizes: config.effectiveMinSizes
        )
    }

    func effectiveSplit(for preset: TilePreset, cliOverride: String? = nil) -> SplitConfiguration {
        guard config.enforceMinSizeBounds else {
            return preset.split.clamped()
        }
        switch preset.layoutMode {
        case .quad2x2, .twoColumns:
            return ratioBounds(for: preset, cliOverride: cliOverride).clamp(preset.split)
        case .threeColumns:
            return threeColumnBounds(for: preset, cliOverride: cliOverride).clamp(preset.split)
        }
    }

    func clearLearnedMinSizes() {
        guard !config.learnedMinSizes.isEmpty else { return }
        config.learnedMinSizes.removeAll()
        persistConfig(immediate: true)
    }

    func isAppRunning(_ bundleID: String) -> Bool {
        runningBundleIDs.contains(bundleID)
    }

    // MARK: - System State Refresh

    /// Lightweight main-thread state refresh for status bar popover open, context menu, and pre-tile.
    /// Never invokes `SMAppService.mainApp.status` XPC and guards every `@Published` property against
    /// redundant `objectWillChange` broadcasts.
    func refreshLightweightState() {
        let newScreens = ScreenInspector.currentScreens()
        if screens != newScreens {
            screens = newScreens
        }
        let newTrusted = lockedPreviewAXTrusted ?? AccessibilityEngine.isTrusted(prompt: false)
        if axTrusted != newTrusted {
            axTrusted = newTrusted
        }
        let newStage = AccessibilityEngine.isStageManagerEnabled()
        if stageManagerEnabled != newStage {
            stageManagerEnabled = newStage
        }
        refreshRunningApps()
        refreshHabitRecommendation()

        if axTrusted {
            axPollTimer?.invalidate()
            axPollTimer = nil
        } else {
            startAXPollTimerIfNeeded()
        }
    }

    /// Queries `SMAppService.mainApp.status` once on a background queue so Settings Tab 3 stays
    /// accurate without ever stalling the main thread.
    func refreshLoginItemStatusAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snap = LoginItemManager.currentSnapshot()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.loginItemEnabled != snap.isEnabled {
                        self.loginItemEnabled = snap.isEnabled
                    }
                    if self.loginItemStatusText != snap.statusDescription {
                        self.loginItemStatusText = snap.statusDescription
                    }
                }
            }
        }
    }

    func refreshSystemState() {
        refreshLightweightState()
        refreshLoginItemStatusAsync()
    }

    func injectPreviewState(axTrusted: Bool, lastReport: TilingRunReport?) {
        self.lockedPreviewAXTrusted = axTrusted
        self.axTrusted = axTrusted
        self.lastReport = lastReport
        if axTrusted {
            axPollTimer?.invalidate()
            axPollTimer = nil
        }
    }

    func injectPreviewHabits(
        _ engine: HabitEngine,
        runningBundleIDsOverride: Set<String>? = nil,
        referenceDate: Date = Date()
    ) {
        self.habitsLoadedFromDisk = true
        self.habitEngine = engine
        if let override = runningBundleIDsOverride {
            self.runningBundleIDs = override
        }
        syncHabitDerivedState(now: referenceDate)
    }

    func refreshRunningApps() {
        let ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if runningBundleIDs != ids {
            runningBundleIDs = ids
        }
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

    private nonisolated static func makePersistWorkItem(
        snapshot: AppConfig,
        store: ConfigFileStore
    ) -> DispatchWorkItem {
        DispatchWorkItem {
            try? store.save(snapshot)
        }
    }

    private nonisolated static func makeHabitPersistWorkItem(
        snapshot: HabitSnapshot,
        store: HabitFileStore
    ) -> DispatchWorkItem {
        DispatchWorkItem {
            try? store.save(snapshot)
        }
    }

    private nonisolated static func flushPersistSynchronously(
        snapshot: AppConfig,
        to store: ConfigFileStore,
        habitsSnapshot: HabitSnapshot?,
        to habitStore: HabitFileStore,
        on queue: DispatchQueue
    ) {
        queue.sync {
            try? store.save(snapshot)
            if let habitsSnapshot {
                try? habitStore.save(habitsSnapshot)
            }
        }
    }

    /// Persists an immutable value snapshot of `config` strictly off the main thread on `persistQueue`.
    /// Normalization, JSON encoding, and `.atomic` file replacement never block UI frames.
    func persistConfig(immediate: Bool = false) {
        saveWorkItem?.cancel()
        saveWorkItem = nil

        let item = Self.makePersistWorkItem(snapshot: config, store: store)
        if immediate {
            persistQueue.async(execute: item)
        } else {
            saveWorkItem = item
            persistQueue.asyncAfter(deadline: .now() + 0.25, execute: item)
        }
    }

    /// Persists an immutable value snapshot of `habits.json` strictly off the main thread on `persistQueue`.
    func persistHabits(immediate: Bool = false) {
        habitSaveWorkItem?.cancel()
        habitSaveWorkItem = nil

        let item = Self.makeHabitPersistWorkItem(snapshot: habitEngine.snapshot, store: habitStore)
        if immediate {
            persistQueue.async(execute: item)
        } else {
            habitSaveWorkItem = item
            persistQueue.asyncAfter(deadline: .now() + 0.35, execute: item)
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
        let newErr = hotkeyManager.lastRegistrationError
        if hotkeyError != newErr {
            hotkeyError = newErr
        }
    }

    func setGlobalHotkey(_ combo: HotkeyCombo?) {
        guard config.globalHotkey != combo else { return }
        config.globalHotkey = combo
        persistConfig(immediate: true)
        applyHotkeys()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = LoginItemManager.setEnabled(enabled)
            let snap: LoginItemSnapshot
            let errorMessage: String?
            switch result {
            case .success(let updated):
                snap = updated
                errorMessage = nil
            case .failure(let error):
                snap = LoginItemManager.currentSnapshot()
                errorMessage = "开机自启设置失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.loginItemEnabled != snap.isEnabled {
                        self.loginItemEnabled = snap.isEnabled
                    }
                    if self.loginItemStatusText != snap.statusDescription {
                        self.loginItemStatusText = snap.statusDescription
                    }
                    if self.config.launchAtLogin != snap.isEnabled {
                        self.config.launchAtLogin = snap.isEnabled
                        self.persistConfig(immediate: true)
                    }
                    if self.statusBannerMessage != errorMessage {
                        self.statusBannerMessage = errorMessage
                    }
                }
            }
        }
    }

    // MARK: - Preset Management CRUD

    func selectPreset(_ id: UUID) {
        guard config.activePresetID != id,
              config.presets.contains(where: { $0.id == id }) else { return }

        // Detect quick undo / switch-back within 60s of accepting a recommendation
        if config.habitLearningEnabled,
           let ctx = lastAcceptedRecommendation,
           Date().timeIntervalSince(ctx.acceptedAt) <= 60.0,
           id == ctx.previousPresetID {
            habitEngine.recordRecommendationRejected(
                mode: ctx.recommendation.layoutMode,
                slots: ctx.recommendation.slots,
                displayKey: ctx.displayKey,
                weight: -0.55
            )
            if let restoredPreset = config.presets.first(where: { $0.id == id }) {
                habitEngine.recordActiveTile(
                    mode: restoredPreset.layoutMode,
                    slots: HabitEngine.slotEntries(from: restoredPreset.slots),
                    displayKey: ctx.displayKey,
                    split: restoredPreset.split,
                    weight: 0.50
                )
            }
            lastAcceptedRecommendation = nil
            persistHabits(immediate: false)
        }

        config.activePresetID = id
        persistConfig(immediate: true)
        onActivePresetChanged?(activePreset)
        syncHabitDerivedState()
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

    func setPresetHotkey(_ combo: HotkeyCombo?, for presetID: UUID) {
        guard let idx = config.presets.firstIndex(where: { $0.id == presetID }) else { return }
        guard config.presets[idx].hotkey != combo else { return }
        config.presets[idx].hotkey = combo
        persistConfig(immediate: true)
        applyHotkeys()
    }

    func updatePreset(_ updated: TilePreset, reRegisterHotkeys: Bool = false) {
        guard let idx = config.presets.firstIndex(where: { $0.id == updated.id }) else { return }
        let normalized = updated.normalized()
        guard config.presets[idx] != normalized || reRegisterHotkeys else { return }
        if config.presets[idx] != normalized {
            config.presets[idx] = normalized
        }
        persistConfig(immediate: reRegisterHotkeys)
        if reRegisterHotkeys {
            applyHotkeys()
        }
        if updated.id == config.activePresetID {
            onActivePresetChanged?(config.presets[idx])
            refreshHabitRecommendation()
        }
    }

    /// Assigns an app to a slot (optionally swapping with any sibling slot already holding that app)
    /// and records positive/negative habit feedback without blocking the UI thread.
    func assignAppToSlot(
        presetID: UUID,
        role: SlotRole,
        app: AppBinding?,
        swapExisting: Bool = true
    ) {
        guard let idx = config.presets.firstIndex(where: { $0.id == presetID }) else { return }
        var updated = config.presets[idx]
        let previousApp = updated.app(for: role)
        if swapExisting, let app,
           let existing = updated.slots.first(where: { $0.role != role && $0.app?.bundleID == app.bundleID }) {
            updated.setApp(previousApp, for: existing.role)
        }
        updated.setApp(app, for: role)
        updatePreset(updated)

        guard config.habitLearningEnabled else { return }
        let dispKey = HabitEngine.displayKey(for: resolvedDisplay(for: updated)?.screen)
        let now = Date()

        // If user replaced a slot within 60s of accepting a recommendation, record targeted feedback
        if let ctx = lastAcceptedRecommendation,
           now.timeIntervalSince(ctx.acceptedAt) <= 60.0,
           presetID == config.activePresetID,
           let recSlot = ctx.recommendation.slots.first(where: { $0.role == role }),
           recSlot.bundleID == previousApp?.bundleID,
           recSlot.bundleID != app?.bundleID {
            habitEngine.recordSlotOverrideFeedback(
                mode: updated.layoutMode,
                role: role,
                rejectedBundleID: recSlot.bundleID,
                chosenBundleID: app?.bundleID,
                displayKey: dispKey,
                at: now
            )
            persistHabits(immediate: false)
            syncHabitDerivedState(now: now)
        } else if let app {
            habitEngine.recordSlotAssign(
                mode: updated.layoutMode,
                role: role,
                bundleID: app.bundleID,
                displayKey: dispKey,
                at: now
            )
            persistHabits(immediate: false)
            syncHabitDerivedState(now: now)
        }
    }

    /// Enqueues a live desktop window resize during drag WITHOUT mutating `@Published var config`
    /// or scheduling disk writes. Only active when `config.liveResizeWhileDragging` is enabled.
    func previewLiveSplit(_ split: SplitConfiguration, for presetID: UUID) {
        guard config.liveResizeWhileDragging,
              axTrusted,
              !isTiling,
              presetID == config.activePresetID,
              let preset = config.presets.first(where: { $0.id == presetID }) else {
            return
        }
        var candidate = preset
        candidate.split = split.clamped()
        let effective = effectiveSplit(for: candidate)
        applyLiveSplit(for: preset, splitOverride: effective, settle: false)
    }

    /// Commits a finished drag/slider split change once to `config`, schedules background persistence,
    /// and (when `applyToWindows` is true) immediately snaps the active preset's windows into place.
    func commitSplit(_ split: SplitConfiguration, for presetID: UUID, applyToWindows: Bool = true) {
        guard let idx = config.presets.firstIndex(where: { $0.id == presetID }) else { return }
        let previousSplit = config.presets[idx].split
        var candidate = config.presets[idx]
        candidate.split = split.clamped()
        candidate.split = effectiveSplit(for: candidate)
        if previousSplit != candidate.split {
            config.presets[idx].split = candidate.split
            persistConfig(immediate: false)
        }
        let ratioChanged = abs(previousSplit.horizontalRatio - candidate.split.horizontalRatio) >= 0.0005
            || abs(previousSplit.verticalRatio - candidate.split.verticalRatio) >= 0.0005
        if config.habitLearningEnabled && candidate.layoutMode == .quad2x2 && ratioChanged {
            let dispKey = HabitEngine.displayKey(for: resolvedDisplay(for: candidate)?.screen)
            habitEngine.recordRatioCommit(
                mode: candidate.layoutMode,
                slots: HabitEngine.slotEntries(from: candidate.slots),
                displayKey: dispKey,
                horizontalRatio: candidate.split.horizontalRatio,
                verticalRatio: candidate.split.verticalRatio
            )
            persistHabits(immediate: false)
            syncHabitDerivedState()
        }
        if applyToWindows {
            applyLiveSplit(for: config.presets[idx], splitOverride: candidate.split, settle: true)
        }
    }

    func updateSplit(_ split: SplitConfiguration, for presetID: UUID, liveApply: Bool = false) {
        guard let idx = config.presets.firstIndex(where: { $0.id == presetID }) else { return }
        var candidate = config.presets[idx]
        candidate.split = split.clamped()
        candidate.split = effectiveSplit(for: candidate)
        guard config.presets[idx].split != candidate.split else { return }
        config.presets[idx].split = candidate.split
        persistConfig(immediate: false)
        if liveApply && config.liveResizeWhileDragging {
            applyLiveSplit(for: config.presets[idx], splitOverride: candidate.split, settle: false)
        }
    }

    func resetSplit(for presetID: UUID, liveApply: Bool = false) {
        guard let idx = config.presets.firstIndex(where: { $0.id == presetID }) else { return }
        var candidate = config.presets[idx]
        switch candidate.layoutMode {
        case .quad2x2:
            candidate.split.horizontalRatio = 0.5
            candidate.split.verticalRatio = 0.5
        case .twoColumns:
            candidate.split.horizontalRatio = 0.5
        case .threeColumns:
            candidate.split.threeColumnFirstRatio = SplitConfiguration.defaultThreeColumnFirstRatio
            candidate.split.threeColumnSecondRatio = SplitConfiguration.defaultThreeColumnSecondRatio
        }
        candidate.split = effectiveSplit(for: candidate)
        if config.presets[idx].split != candidate.split {
            config.presets[idx].split = candidate.split
            persistConfig(immediate: false)
            if config.habitLearningEnabled && candidate.layoutMode == .quad2x2 {
                let dispKey = HabitEngine.displayKey(for: resolvedDisplay(for: candidate)?.screen)
                habitEngine.recordRatioCommit(
                    mode: candidate.layoutMode,
                    slots: HabitEngine.slotEntries(from: candidate.slots),
                    displayKey: dispKey,
                    horizontalRatio: candidate.split.horizontalRatio,
                    verticalRatio: candidate.split.verticalRatio
                )
                persistHabits(immediate: false)
                syncHabitDerivedState()
            }
        }
        if liveApply {
            applyLiveSplit(for: config.presets[idx], splitOverride: candidate.split, settle: true)
        }
    }

    func finishLiveResize(for presetID: UUID) {
        persistConfig(immediate: false)
        if let preset = config.presets.first(where: { $0.id == presetID }) {
            applyLiveSplit(for: preset, splitOverride: nil, settle: true)
        }
    }

    private func applyLiveSplit(for preset: TilePreset, splitOverride: SplitConfiguration?, settle: Bool) {
        guard axTrusted,
              !isTiling,
              preset.id == config.activePresetID,
              let disp = resolvedDisplay(for: preset) else {
            return
        }

        let activeSplit = splitOverride ?? effectiveSplit(for: preset)
        let slotRects = GeometryEngine.computeSlotRects(
            for: preset.layoutMode,
            split: activeSplit,
            in: disp.axVisibleRect
        )
        let targets: [LiveResizeTarget] = preset.slots.compactMap { slot in
            guard let app = slot.app, let rect = slotRects[slot.role] else { return nil }
            return LiveResizeTarget(role: slot.role, bundleID: app.bundleID, label: app.label, targetRect: rect)
        }
        guard !targets.isEmpty else { return }

        let onSettled: (@Sendable ([LiveResizeObservation]) -> Void)?
        if settle {
            onSettled = { [weak self] observations in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    var didLearn = false
                    for obs in observations {
                        if self.config.recordObservedWindowSize(
                            bundleID: obs.bundleID,
                            targetRect: obs.targetRect,
                            actualRect: obs.actualRect,
                            clampedByMinSize: obs.clampedByMinSize
                        ) {
                            didLearn = true
                        }
                    }
                    if didLearn {
                        self.persistConfig(immediate: false)
                    }
                }
            }
        } else {
            onSettled = nil
        }

        liveResizeController.enqueue(
            targets: targets,
            screenRect: disp.axVisibleRect,
            settle: settle,
            onSettled: onSettled
        )
    }

    func resetAllDefaults() {
        config = .defaultConfig
        persistConfig(immediate: true)
        applyHotkeys()
        onActivePresetChanged?(activePreset)
        refreshHabitRecommendation()
    }

    // MARK: - Display Change & App Launch Automation

    func handleScreenParametersChanged() {
        let newScreens = ScreenInspector.currentScreens()
        if screens != newScreens {
            screens = newScreens
        }
        let newSignature = DisplayResolver.topologySignature(for: screens)
        guard newSignature != lastTopologySignature else { return }
        lastTopologySignature = newSignature
        refreshHabitRecommendation()

        guard config.autoTileOnDisplayChange else { return }
        let newTrusted = AccessibilityEngine.isTrusted(prompt: false)
        if axTrusted != newTrusted {
            axTrusted = newTrusted
        }
        guard axTrusted else { return }

        screenChangeWorkItem?.cancel()
        let delay = config.displayChangeDebounceSeconds
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.config.autoTileOnDisplayChange else { return }
                // Non-intrusive re-tile on display change: only tile already running windows, never auto-launch closed apps
                self.tileActivePreset(allowAutoLaunch: false, recordHabitEvent: false)
            }
        }
        screenChangeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func handleApplicationLaunched(bundleID: String) {
        InstalledAppsCatalog.invalidateMissingEntry(for: bundleID)
        refreshRunningApps()
        refreshHabitRecommendation()
        guard config.autoTileOnAppLaunch else { return }
        guard activePreset.slots.contains(where: { $0.app?.bundleID == bundleID }) else { return }
        let newTrusted = AccessibilityEngine.isTrusted(prompt: false)
        if axTrusted != newTrusted {
            axTrusted = newTrusted
        }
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
        refreshHabitRecommendation()
    }

    // MARK: - Local Habit Learning, Recommendations & Low-Overhead Passive Observation

    func setHabitLearningEnabled(_ enabled: Bool) {
        guard config.habitLearningEnabled != enabled else { return }
        config.habitLearningEnabled = enabled
        if !enabled {
            passiveObserveWorkItem?.cancel()
            passiveObserveWorkItem = nil
        }
        persistConfig(immediate: true)
        syncHabitDerivedState()
    }

    func setPassiveWindowObservationEnabled(_ enabled: Bool) {
        guard config.passiveWindowObservationEnabled != enabled else { return }
        config.passiveWindowObservationEnabled = enabled
        if !enabled {
            passiveObserveWorkItem?.cancel()
            passiveObserveWorkItem = nil
        }
        persistConfig(immediate: true)
    }

    func clearHabitData() {
        habitSaveWorkItem?.cancel()
        habitSaveWorkItem = nil
        passiveObserveWorkItem?.cancel()
        passiveObserveWorkItem = nil
        lastAcceptedRecommendation = nil
        habitEngine.clearAll()

        let storeRef = habitStore
        persistQueue.async {
            try? storeRef.clear()
        }
        syncHabitDerivedState()
    }

    func syncHabitDerivedState(now: Date = Date()) {
        let count = habitEngine.sampleCount
        if habitSampleCount != count {
            habitSampleCount = count
        }
        let gCount = habitEngine.goldenRatioComboCount(now: now)
        if habitGoldenRatioCount != gCount {
            habitGoldenRatioCount = gCount
        }
        refreshHabitRecommendation(now: now)
    }

    func refreshHabitRecommendation(now: Date = Date()) {
        guard config.habitLearningEnabled else {
            if currentRecommendation != nil {
                currentRecommendation = nil
            }
            return
        }
        let disp = activeResolvedDisplay
        let dispKey = HabitEngine.displayKey(for: disp?.screen)
        let dispName = disp?.screen.name
        let bucket = TimeBucket.from(date: now)

        let nextRec = habitEngine.recommendLayout(
            runningBundleIDs: runningBundleIDs,
            displayKey: dispKey,
            displayName: dispName,
            timeBucket: bucket,
            currentPreset: activePreset,
            priorPresets: config.presets,
            now: now
        )
        if currentRecommendation != nextRec {
            currentRecommendation = nextRec
            if let rec = nextRec {
                for entry in rec.slots {
                    let binding = InstalledAppsCatalog.resolveAppBinding(
                        bundleID: entry.bundleID,
                        knownPresets: config.presets
                    )
                    _ = InstalledAppsCatalog.icon(for: binding)
                }
            }
        }
    }

    func resolvedBinding(for bundleID: String) -> AppBinding {
        InstalledAppsCatalog.resolveAppBinding(bundleID: bundleID, knownPresets: config.presets)
    }

    /// Top-3 smart recommendations for a single slot, excluding apps occupied in other slots
    /// (and optionally excluding the slot's current app when replacing an already-bound slot).
    func slotRecommendations(
        for preset: TilePreset,
        role: SlotRole,
        excludingCurrentSlot: Bool = true,
        limit: Int = 3
    ) -> [SlotRecommendationItem] {
        guard config.habitLearningEnabled else { return [] }
        var excluded = Set<String>()
        for slot in preset.slots {
            guard let bid = slot.app?.bundleID, !bid.isEmpty else { continue }
            if slot.role != role || excludingCurrentSlot {
                excluded.insert(bid)
            }
        }

        let dispKey = HabitEngine.displayKey(for: resolvedDisplay(for: preset)?.screen)
        let recs = habitEngine.recommendAppsForSlot(
            mode: preset.layoutMode,
            slot: role,
            displayKey: dispKey,
            timeBucket: TimeBucket.from(),
            runningBundleIDs: runningBundleIDs,
            excludingBundleIDs: excluded,
            priorPresets: config.presets,
            limit: limit
        )
        return recs.map { rec in
            SlotRecommendationItem(
                binding: resolvedBinding(for: rec.bundleID),
                reason: rec.reason,
                isRunning: rec.isRunning,
                confidence: rec.confidence
            )
        }
    }

    /// One-click optimal duplicate-free slot assignment ("智能补位") for `presetID`.
    @discardableResult
    func applySmartFill(for presetID: UUID, fillEmptyOnly: Bool = true) -> Bool {
        guard config.habitLearningEnabled,
              let idx = config.presets.firstIndex(where: { $0.id == presetID }) else {
            return false
        }
        var preset = config.presets[idx]
        let dispKey = HabitEngine.displayKey(for: resolvedDisplay(for: preset)?.screen)
        let result = habitEngine.smartFillSlots(
            mode: preset.layoutMode,
            currentSlots: preset.slots,
            runningBundleIDs: runningBundleIDs,
            displayKey: dispKey,
            timeBucket: TimeBucket.from(),
            priorPresets: config.presets,
            fillEmptyOnly: fillEmptyOnly
        )
        guard !result.filledRoles.isEmpty else { return false }

        for role in result.filledRoles {
            if let bid = result.assignments[role] {
                preset.setApp(resolvedBinding(for: bid), for: role)
            }
        }
        if preset.layoutMode == .quad2x2, let golden = result.goldenRatio {
            var split = preset.split
            split.horizontalRatio = golden.horizontalRatio
            split.verticalRatio = golden.verticalRatio
            if config.enforceMinSizeBounds {
                split = ratioBounds(for: preset).clamp(split)
            }
            preset.split = split
        }

        updatePreset(preset)
        syncHabitDerivedState()
        return true
    }

    /// Applies a "✨ 猜你想要" layout recommendation, records positive feedback, and tiles immediately.
    func applyRecommendation(_ recommendation: LayoutRecommendation) {
        let previousPresetID = config.activePresetID
        let targetPresetID: UUID

        if let matchID = recommendation.matchingPresetID,
           let idx = config.presets.firstIndex(where: { $0.id == matchID }) {
            targetPresetID = matchID
            var updated = config.presets[idx]
            if updated.layoutMode == .quad2x2, let golden = recommendation.goldenRatio {
                var split = updated.split
                split.horizontalRatio = golden.horizontalRatio
                split.verticalRatio = golden.verticalRatio
                if config.enforceMinSizeBounds {
                    split = ratioBounds(for: updated).clamp(split)
                }
                updated.split = split
            }
            config.presets[idx] = updated.normalized()
            config.activePresetID = matchID
        } else {
            // Preserve other mode presets by targeting the active preset if mode matches,
            // or switching to the first preset of `recommendation.layoutMode`.
            let idx: Int
            if activePreset.layoutMode == recommendation.layoutMode,
               let activeIdx = config.presets.firstIndex(where: { $0.id == config.activePresetID }) {
                idx = activeIdx
            } else if let modeIdx = config.presets.firstIndex(where: { $0.layoutMode == recommendation.layoutMode }) {
                idx = modeIdx
            } else {
                idx = 0
            }
            var updated = config.presets[idx]
            if updated.layoutMode != recommendation.layoutMode {
                updated.switchLayoutMode(to: recommendation.layoutMode)
            }
            let byRole = Dictionary(uniqueKeysWithValues: recommendation.slots.map { ($0.role, $0.bundleID) })
            updated.slots = recommendation.layoutMode.orderedRoles.map { role in
                SlotAssignment(role: role, app: byRole[role].map { resolvedBinding(for: $0) })
            }
            if updated.layoutMode == .quad2x2, let golden = recommendation.goldenRatio {
                var split = updated.split
                split.horizontalRatio = golden.horizontalRatio
                split.verticalRatio = golden.verticalRatio
                if config.enforceMinSizeBounds {
                    split = ratioBounds(for: updated).clamp(split)
                }
                updated.split = split
            }
            config.presets[idx] = updated.normalized()
            targetPresetID = updated.id
            config.activePresetID = targetPresetID
        }

        let dispKey = HabitEngine.displayKey(for: activeResolvedDisplay?.screen)
        let now = Date()
        if config.habitLearningEnabled {
            habitEngine.recordRecommendationAccepted(recommendation, displayKey: dispKey, at: now)
            lastAcceptedRecommendation = AcceptedRecommendationContext(
                recommendation: recommendation,
                previousPresetID: previousPresetID,
                acceptedAt: now,
                displayKey: dispKey
            )
            persistHabits(immediate: false)
        }

        persistConfig(immediate: true)
        onActivePresetChanged?(activePreset)
        syncHabitDerivedState(now: now)
        tileActivePreset(recordHabitEvent: false)
    }

    /// Dismisses the current recommendation and records mild negative feedback.
    func dismissRecommendation(_ recommendation: LayoutRecommendation) {
        let dispKey = HabitEngine.displayKey(for: activeResolvedDisplay?.screen)
        let now = Date()
        habitEngine.recordRecommendationRejected(
            mode: recommendation.layoutMode,
            slots: recommendation.slots,
            displayKey: dispKey,
            at: now,
            weight: -0.65
        )
        persistHabits(immediate: false)
        syncHabitDerivedState(now: now)
    }

    /// Event-driven, strictly throttled passive window observer triggered by `didActivateApplicationNotification`.
    /// Debounces 3s after app activation and enforces >= 30s cooldown; inspects only AX window geometry
    /// off the main thread on `tilingQueue` (never reads window titles or private content).
    func handleApplicationActivated(bundleID: String, pid: pid_t) {
        guard config.habitLearningEnabled,
              config.passiveWindowObservationEnabled,
              axTrusted,
              !isTiling,
              !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier else {
            return
        }

        let nowMono = CFAbsoluteTimeGetCurrent()
        guard nowMono - lastPassiveObservationTime >= 30.0 else { return }
        guard nowMono - lastActiveTileTime >= 15.0 else { return }

        passiveObserveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.config.habitLearningEnabled,
                      self.config.passiveWindowObservationEnabled,
                      self.axTrusted,
                      !self.isTiling else { return }

                let checkMono = CFAbsoluteTimeGetCurrent()
                guard checkMono - self.lastPassiveObservationTime >= 30.0,
                      checkMono - self.lastActiveTileTime >= 15.0 else { return }

                let screensSnapshot = self.screens
                guard !screensSnapshot.isEmpty else { return }
                let primaryMaxY = DisplayResolver.primaryScreenMaxY(in: screensSnapshot)

                self.tilingQueue.async { [weak self] in
                    guard let running = NSRunningApplication(processIdentifier: pid),
                          running.isActive,
                          running.activationPolicy == .regular,
                          running.bundleIdentifier == bundleID,
                          let win = AccessibilityEngine.bestStandardWindow(for: running),
                          let frame = AccessibilityEngine.axFrame(win) else {
                        return
                    }

                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    var matchedScreen: ScreenDescriptor?
                    var matchedAXVisible: CGRect = .zero
                    for s in screensSnapshot {
                        let axRect = GeometryEngine.appKitToAX(rect: s.visibleFrameAppKit, primaryScreenMaxY: primaryMaxY)
                        if axRect.contains(center) {
                            matchedScreen = s
                            matchedAXVisible = axRect
                            break
                        }
                    }

                    guard let screen = matchedScreen,
                          let classified = HabitEngine.classifyWindowSlot(windowFrame: frame, in: matchedAXVisible) else {
                        return
                    }
                    let dispKey = HabitEngine.displayKey(for: screen)

                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self,
                                  self.config.habitLearningEnabled,
                                  self.config.passiveWindowObservationEnabled else { return }
                            self.lastPassiveObservationTime = CFAbsoluteTimeGetCurrent()
                            self.habitEngine.recordPassiveObservation(
                                mode: classified.mode,
                                role: classified.role,
                                bundleID: bundleID,
                                displayKey: dispKey
                            )
                            self.persistHabits(immediate: false)
                            let count = self.habitEngine.sampleCount
                            if self.habitSampleCount != count {
                                self.habitSampleCount = count
                            }
                        }
                    }
                }
            }
        }
        passiveObserveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    // MARK: - Asynchronous Non-Blocking Tiling

    func tileActivePreset(
        allowAutoLaunch: Bool? = nil,
        cliDisplayOverride: String? = nil,
        dryRun: Bool = false,
        recordHabitEvent: Bool = true
    ) {
        tilePreset(
            activePreset,
            allowAutoLaunch: allowAutoLaunch,
            cliDisplayOverride: cliDisplayOverride,
            dryRun: dryRun,
            recordHabitEvent: recordHabitEvent
        )
    }

    func tilePreset(
        _ preset: TilePreset,
        allowAutoLaunch: Bool? = nil,
        cliDisplayOverride: String? = nil,
        dryRun: Bool = false,
        onlyBundleID: String? = nil,
        recordHabitEvent: Bool = true
    ) {
        guard !isTiling else { return }
        liveResizeController.cancelSession()
        refreshLightweightState()

        if !dryRun && onlyBundleID == nil {
            lastActiveTileTime = CFAbsoluteTimeGetCurrent()
            if recordHabitEvent && config.habitLearningEnabled {
                let dispKey = HabitEngine.displayKey(for: resolvedDisplay(for: preset, cliOverride: cliDisplayOverride)?.screen)
                habitEngine.recordActiveTile(
                    mode: preset.layoutMode,
                    slots: HabitEngine.slotEntries(from: preset.slots),
                    displayKey: dispKey,
                    split: preset.split
                )
                persistHabits(immediate: false)
                syncHabitDerivedState()
            }
        }

        let shouldAutoLaunch = allowAutoLaunch ?? config.autoLaunchMissingApps
        let raiseWindows = config.raiseTiledWindows
        let screensSnapshot = screens
        let stageOn = stageManagerEnabled
        let minSizesSnapshot = config.effectiveMinSizes
        let enforceMinBounds = config.enforceMinSizeBounds

        isTiling = true
        tilingQueue.async { [weak self] in
            let report = Self.executeTilingSynchronously(
                preset: preset,
                screens: screensSnapshot,
                allowAutoLaunch: shouldAutoLaunch,
                raiseTiledWindows: raiseWindows,
                stageManagerEnabled: stageOn,
                minSizes: minSizesSnapshot,
                enforceMinSizeBounds: enforceMinBounds,
                cliDisplayOverride: cliDisplayOverride,
                dryRun: dryRun,
                onlyBundleID: onlyBundleID,
                verbose: false
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTiling = false
                self.lastReport = report
                if self.axTrusted != report.axTrusted {
                    self.axTrusted = report.axTrusted
                }
                if !dryRun {
                    self.recordObservedMinSizes(from: report)
                }
                self.refreshRunningApps()
            }
        }
    }

    private func recordObservedMinSizes(from report: TilingRunReport) {
        var didLearn = false
        for r in report.results {
            guard let actual = r.actualRect else { continue }
            if r.status == .clampedByMinSize || r.status == .exact {
                if config.recordObservedWindowSize(
                    bundleID: r.app.bundleID,
                    targetRect: r.targetRect,
                    actualRect: actual,
                    clampedByMinSize: r.status == .clampedByMinSize
                ) {
                    didLearn = true
                }
            }
        }
        if didLearn {
            persistConfig(immediate: true)
        }
    }

    // MARK: - Core Synchronous Tiling Engine (Used by Both Background Queue & One-Shot CLI)

    nonisolated static func executeTilingSynchronously(
        preset: TilePreset,
        screens: [ScreenDescriptor],
        allowAutoLaunch: Bool,
        raiseTiledWindows: Bool,
        stageManagerEnabled: Bool,
        minSizes: [String: AppWindowMinSize] = AppWindowMinSize.builtInDefaults,
        enforceMinSizeBounds: Bool = true,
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

        let effectiveSplit: SplitConfiguration
        if enforceMinSizeBounds {
            switch preset.layoutMode {
            case .quad2x2:
                let bounds = GeometryEngine.computeQuadRatioBounds(
                    for: preset,
                    in: display.axVisibleRect,
                    minSizes: minSizes
                )
                effectiveSplit = bounds.clamp(preset.split)
                if verbose && effectiveSplit != preset.split.clamped() {
                    let hOld = Int(round(preset.split.horizontalRatio * 100))
                    let vOld = Int(round(preset.split.verticalRatio * 100))
                    let hNew = Int(round(effectiveSplit.horizontalRatio * 100))
                    let vNew = Int(round(effectiveSplit.verticalRatio * 100))
                    print("Min-size guard clamped split: \(hOld)%:\(100 - hOld)% / \(vOld)%:\(100 - vOld)% -> \(hNew)%:\(100 - hNew)% / \(vNew)%:\(100 - vNew)%")
                }
            case .twoColumns:
                let bounds = GeometryEngine.computeTwoColumnRatioBounds(
                    for: preset,
                    in: display.axVisibleRect,
                    minSizes: minSizes
                )
                effectiveSplit = bounds.clamp(preset.split)
                if verbose && effectiveSplit != preset.split.clamped() {
                    let hOld = Int(round(preset.split.horizontalRatio * 100))
                    let hNew = Int(round(effectiveSplit.horizontalRatio * 100))
                    print("Min-size guard clamped 2-col split: \(hOld)%:\(100 - hOld)% -> \(hNew)%:\(100 - hNew)%")
                }
            case .threeColumns:
                let bounds = GeometryEngine.computeThreeColumnRatioBounds(
                    for: preset,
                    in: display.axVisibleRect,
                    minSizes: minSizes
                )
                effectiveSplit = bounds.clamp(preset.split)
                if verbose && effectiveSplit != preset.split.clamped() {
                    let oldP = preset.split.clamped().threeColumnPercentages()
                    let newP = effectiveSplit.threeColumnPercentages()
                    print("Min-size guard clamped 3-col split: \(oldP.left)%:\(oldP.center)%:\(oldP.right)% -> \(newP.left)%:\(newP.center)%:\(newP.right)%")
                }
            }
        } else {
            effectiveSplit = preset.split.clamped()
        }

        let slotRects = GeometryEngine.computeSlotRects(
            for: preset.layoutMode,
            split: effectiveSplit,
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

        // Hide excluded apps (e.g. hide Gemini when switching to classic 2-column preset),
        // skipping any app the user explicitly bound to an active slot in this preset.
        if onlyBundleID == nil && !preset.hiddenBundleIDs.isEmpty {
            let activeBundleIDs = Set(activeAssignments.map(\.1.bundleID))
            var didHideAny = false
            for hideID in preset.hiddenBundleIDs where !activeBundleIDs.contains(hideID) {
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
