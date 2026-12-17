import CoreGraphics
import Foundation

// MARK: - Layout Mode & Slot Roles

public enum LayoutMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case quad2x2
    case threeColumns
    case twoColumns

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .quad2x2: return "四分屏 (2×2)"
        case .threeColumns: return "三等分 (3列)"
        case .twoColumns: return "两等分 (2列)"
        }
    }

    public var shortName: String {
        switch self {
        case .quad2x2: return "2×2"
        case .threeColumns: return "3列"
        case .twoColumns: return "2列"
        }
    }

    public var symbolName: String {
        switch self {
        case .quad2x2: return "rectangle.split.2x2"
        case .threeColumns: return "rectangle.split.3x1"
        case .twoColumns: return "rectangle.split.2x1"
        }
    }

    public var orderedRoles: [SlotRole] {
        switch self {
        case .quad2x2:
            return [.topLeft, .topRight, .bottomLeft, .bottomRight]
        case .threeColumns:
            return [.left, .center, .right]
        case .twoColumns:
            return [.left, .right]
        }
    }
}

public enum SlotRole: String, Codable, CaseIterable, Sendable, Identifiable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case left
    case center
    case right

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .topLeft: return "左上"
        case .topRight: return "右上"
        case .bottomLeft: return "左下"
        case .bottomRight: return "右下"
        case .left: return "左列"
        case .center: return "中列"
        case .right: return "右列"
        }
    }
}

// MARK: - App Binding & Slot Assignment

public struct AppBinding: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { bundleID }
    public var label: String
    public var bundleID: String
    public var fallbackPath: String

    public init(label: String, bundleID: String, fallbackPath: String) {
        self.label = label
        self.bundleID = bundleID
        self.fallbackPath = fallbackPath
    }

    // Well-known default app bindings (strictly matched by bundleID first)
    public static let douyin = AppBinding(
        label: "抖音",
        bundleID: "com.bytedance.douyin.desktop",
        fallbackPath: "/Applications/抖音.app"
    )
    public static let antigravity = AppBinding(
        label: "Antigravity",
        bundleID: "com.google.antigravity",
        fallbackPath: "/Applications/Antigravity.app"
    )
    public static let codex = AppBinding(
        label: "Codex",
        bundleID: "com.openai.codex",
        fallbackPath: "/Applications/ChatGPT.app"
    )
    public static let orca = AppBinding(
        label: "Orca",
        bundleID: "com.stablyai.orca",
        fallbackPath: "/Applications/Orca.app"
    )
    public static let gemini = AppBinding(
        label: "Gemini",
        bundleID: "com.google.GeminiMacOS",
        fallbackPath: "/Applications/Gemini.app"
    )
}

public struct SlotAssignment: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: SlotRole { role }
    public var role: SlotRole
    public var app: AppBinding?

    public init(role: SlotRole, app: AppBinding?) {
        self.role = role
        self.app = app
    }
}

// MARK: - Split Geometry Configuration

public struct SplitConfiguration: Codable, Equatable, Hashable, Sendable {
    public static let minRatio: Double = 0.25
    public static let maxRatio: Double = 0.75
    public static let minThreeColumnWidthRatio: Double = 0.15
    public static let defaultThreeColumnFirstRatio: Double = 1.0 / 3.0
    public static let defaultThreeColumnSecondRatio: Double = 2.0 / 3.0
    public static let minGap: Double = 0.0
    public static let maxGap: Double = 48.0
    public static let minOuterPadding: Double = 0.0
    public static let maxOuterPadding: Double = 48.0

    public var horizontalRatio: Double
    public var verticalRatio: Double
    /// Cumulative divider position between Left and Center columns in 3-column mode (`[0.15, 0.70]`).
    public var threeColumnFirstRatio: Double
    /// Cumulative divider position between Center and Right columns in 3-column mode (`[0.30, 0.85]`).
    public var threeColumnSecondRatio: Double
    public var gap: Double
    public var outerPadding: Double

    public init(
        horizontalRatio: Double = 0.5,
        verticalRatio: Double = 0.5,
        threeColumnFirstRatio: Double = SplitConfiguration.defaultThreeColumnFirstRatio,
        threeColumnSecondRatio: Double = SplitConfiguration.defaultThreeColumnSecondRatio,
        gap: Double = 0.0,
        outerPadding: Double = 0.0
    ) {
        self.horizontalRatio = Self.clampRatio(horizontalRatio)
        self.verticalRatio = Self.clampRatio(verticalRatio)
        let clampedThree = Self.clampThreeColumnRatios(
            first: threeColumnFirstRatio,
            second: threeColumnSecondRatio
        )
        self.threeColumnFirstRatio = clampedThree.first
        self.threeColumnSecondRatio = clampedThree.second
        self.gap = Self.clampGap(gap)
        self.outerPadding = Self.clampOuterPadding(outerPadding)
    }

    private enum CodingKeys: String, CodingKey {
        case horizontalRatio
        case verticalRatio
        case threeColumnFirstRatio
        case threeColumnSecondRatio
        case gap
        case outerPadding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let h = try c.decodeIfPresent(Double.self, forKey: .horizontalRatio) ?? 0.5
        let v = try c.decodeIfPresent(Double.self, forKey: .verticalRatio) ?? 0.5
        let first = try c.decodeIfPresent(Double.self, forKey: .threeColumnFirstRatio)
            ?? Self.defaultThreeColumnFirstRatio
        let second = try c.decodeIfPresent(Double.self, forKey: .threeColumnSecondRatio)
            ?? Self.defaultThreeColumnSecondRatio
        let g = try c.decodeIfPresent(Double.self, forKey: .gap) ?? 0.0
        let p = try c.decodeIfPresent(Double.self, forKey: .outerPadding) ?? 0.0
        self.init(
            horizontalRatio: h,
            verticalRatio: v,
            threeColumnFirstRatio: first,
            threeColumnSecondRatio: second,
            gap: g,
            outerPadding: p
        )
    }

    public static func clampRatio(_ value: Double) -> Double {
        guard value.isFinite else { return 0.5 }
        return min(max(value, minRatio), maxRatio)
    }

    public static func clampThreeColumnRatios(first: Double, second: Double) -> (first: Double, second: Double) {
        let minCol = minThreeColumnWidthRatio
        var f = first.isFinite ? first : defaultThreeColumnFirstRatio
        var s = second.isFinite ? second : defaultThreeColumnSecondRatio
        f = min(max(f, minCol), 1.0 - 2.0 * minCol)
        s = min(max(s, 2.0 * minCol), 1.0 - minCol)
        if s - f < minCol {
            if f + minCol <= 1.0 - minCol {
                s = f + minCol
            } else {
                s = 1.0 - minCol
                f = s - minCol
            }
        }
        return (f, s)
    }

    public static func clampGap(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, minGap), maxGap)
    }

    public static func clampOuterPadding(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, minOuterPadding), maxOuterPadding)
    }

    public var isEqualThreeColumnRatios: Bool {
        abs(threeColumnFirstRatio - Self.defaultThreeColumnFirstRatio) < 0.0005
            && abs(threeColumnSecondRatio - Self.defaultThreeColumnSecondRatio) < 0.0005
    }

    public func isDefaultRatio(for mode: LayoutMode) -> Bool {
        switch mode {
        case .quad2x2:
            return abs(horizontalRatio - 0.5) < 0.002 && abs(verticalRatio - 0.5) < 0.002
        case .twoColumns:
            return abs(horizontalRatio - 0.5) < 0.002
        case .threeColumns:
            return abs(threeColumnFirstRatio - Self.defaultThreeColumnFirstRatio) < 0.003
                && abs(threeColumnSecondRatio - Self.defaultThreeColumnSecondRatio) < 0.003
        }
    }

    public func threeColumnPercentages() -> (left: Int, center: Int, right: Int) {
        let leftPct = Int(round(threeColumnFirstRatio * 100))
        let secondEdgePct = Int(round(threeColumnSecondRatio * 100))
        let centerPct = max(0, secondEdgePct - leftPct)
        let rightPct = max(0, 100 - secondEdgePct)
        return (leftPct, centerPct, rightPct)
    }

    public func clamped() -> SplitConfiguration {
        SplitConfiguration(
            horizontalRatio: horizontalRatio,
            verticalRatio: verticalRatio,
            threeColumnFirstRatio: threeColumnFirstRatio,
            threeColumnSecondRatio: threeColumnSecondRatio,
            gap: gap,
            outerPadding: outerPadding
        )
    }

    public static let balanced = SplitConfiguration(
        horizontalRatio: 0.5,
        verticalRatio: 0.5,
        threeColumnFirstRatio: defaultThreeColumnFirstRatio,
        threeColumnSecondRatio: defaultThreeColumnSecondRatio,
        gap: 0.0,
        outerPadding: 0.0
    )
}

// MARK: - Display Preference

public enum DisplaySelectionMode: String, Codable, CaseIterable, Sendable {
    case autoExternal
    case primary
    case specific
}

public struct DisplayPreference: Codable, Equatable, Hashable, Sendable {
    public var mode: DisplaySelectionMode
    public var displayUUID: String?
    public var displayName: String?

    public init(
        mode: DisplaySelectionMode = .autoExternal,
        displayUUID: String? = nil,
        displayName: String? = nil
    ) {
        self.mode = mode
        self.displayUUID = displayUUID
        self.displayName = displayName
    }

    public static let autoExternal = DisplayPreference(mode: .autoExternal)
    public static let primary = DisplayPreference(mode: .primary)

    public static func specific(uuid: String?, name: String) -> DisplayPreference {
        DisplayPreference(mode: .specific, displayUUID: uuid, displayName: name)
    }
}

// MARK: - Global Hotkey Combo

public struct HotkeyCombo: Codable, Equatable, Hashable, Sendable {
    /// Carbon virtual key code (e.g. 21 = ANSI '4')
    public var keyCode: UInt32
    /// Carbon modifier mask (cmdKey=256, shiftKey=512, optionKey=2048, controlKey=4096)
    public var modifiers: UInt32
    /// Human-readable glyph string, e.g. "⌃⌥⌘4"
    public var displayString: String

    public init(keyCode: UInt32, modifiers: UInt32, displayString: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayString = displayString
    }

    // Carbon modifier bit constants (kept self-contained in AITileCore without Carbon import)
    public static let cmdMask: UInt32 = 1 << 8      // 256 (cmdKey)
    public static let shiftMask: UInt32 = 1 << 9    // 512 (shiftKey)
    public static let optionMask: UInt32 = 1 << 11  // 2048 (optionKey)
    public static let controlMask: UInt32 = 1 << 12 // 4096 (controlKey)

    /// Default shortcut: Control + Option + Command + 4 (kVK_ANSI_4 = 0x15 = 21)
    public static let defaultQuadHotkey = HotkeyCombo(
        keyCode: 21,
        modifiers: controlMask | optionMask | cmdMask,
        displayString: "⌃⌥⌘4"
    )
}

// MARK: - Tile Preset

public struct TilePreset: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var layoutMode: LayoutMode
    public var split: SplitConfiguration
    public var slots: [SlotAssignment]
    public var hiddenBundleIDs: [String]
    public var displayPreference: DisplayPreference
    public var hotkey: HotkeyCombo?
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        layoutMode: LayoutMode,
        split: SplitConfiguration = .balanced,
        slots: [SlotAssignment],
        hiddenBundleIDs: [String] = [],
        displayPreference: DisplayPreference = .autoExternal,
        hotkey: HotkeyCombo? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.layoutMode = layoutMode
        self.split = split.clamped()
        self.slots = Self.normalizedSlots(slots, for: layoutMode)
        self.hiddenBundleIDs = hiddenBundleIDs
        self.displayPreference = displayPreference
        self.hotkey = hotkey
        self.isBuiltIn = isBuiltIn
    }

    public static func normalizedSlots(_ existing: [SlotAssignment], for mode: LayoutMode) -> [SlotAssignment] {
        let lookup = Dictionary(uniqueKeysWithValues: existing.map { ($0.role, $0.app) })
        return mode.orderedRoles.map { role in
            SlotAssignment(role: role, app: lookup[role] ?? nil)
        }
    }

    public func app(for role: SlotRole) -> AppBinding? {
        slots.first(where: { $0.role == role })?.app
    }

    public mutating func setApp(_ app: AppBinding?, for role: SlotRole) {
        if let idx = slots.firstIndex(where: { $0.role == role }) {
            slots[idx].app = app
        } else {
            slots.append(SlotAssignment(role: role, app: app))
            slots = Self.normalizedSlots(slots, for: layoutMode)
        }
    }

    public mutating func switchLayoutMode(to newMode: LayoutMode) {
        guard newMode != layoutMode else { return }
        let orderedExistingApps = slots.compactMap(\.app)
        layoutMode = newMode
        let roles = newMode.orderedRoles
        slots = roles.enumerated().map { idx, role in
            SlotAssignment(role: role, app: idx < orderedExistingApps.count ? orderedExistingApps[idx] : nil)
        }
    }

    public func normalized() -> TilePreset {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名场景" : name
        copy.split = split.clamped()
        copy.slots = Self.normalizedSlots(slots, for: layoutMode)
        return copy
    }

    // Deterministic IDs for built-in presets
    public static let defaultQuadID = UUID(uuidString: "11111111-1111-4111-8111-111111111101")!
    public static let classicTrioID = UUID(uuidString: "11111111-1111-4111-8111-111111111102")!
    public static let classicDuoID = UUID(uuidString: "11111111-1111-4111-8111-111111111103")!

    public static let defaultQuadPreset = TilePreset(
        id: defaultQuadID,
        name: "四分屏默认",
        layoutMode: .quad2x2,
        split: .balanced,
        slots: [
            SlotAssignment(role: .topLeft, app: .douyin),
            SlotAssignment(role: .topRight, app: .codex),
            SlotAssignment(role: .bottomLeft, app: .antigravity),
            SlotAssignment(role: .bottomRight, app: .orca),
        ],
        hiddenBundleIDs: [],
        displayPreference: .autoExternal,
        hotkey: nil,
        isBuiltIn: true
    )

    public static let classicTrioPreset = TilePreset(
        id: classicTrioID,
        name: "AI 三等分（经典）",
        layoutMode: .threeColumns,
        split: .balanced,
        slots: [
            SlotAssignment(role: .left, app: .codex),
            SlotAssignment(role: .center, app: .gemini),
            SlotAssignment(role: .right, app: .antigravity),
        ],
        hiddenBundleIDs: [],
        displayPreference: .autoExternal,
        hotkey: nil,
        isBuiltIn: true
    )

    public static let classicDuoPreset = TilePreset(
        id: classicDuoID,
        name: "AI 两等分（经典）",
        layoutMode: .twoColumns,
        split: .balanced,
        slots: [
            SlotAssignment(role: .left, app: .codex),
            SlotAssignment(role: .right, app: .antigravity),
        ],
        hiddenBundleIDs: [AppBinding.gemini.bundleID],
        displayPreference: .autoExternal,
        hotkey: nil,
        isBuiltIn: true
    )

    public static let builtInDefaults: [TilePreset] = [
        defaultQuadPreset,
        classicTrioPreset,
        classicDuoPreset,
    ]
}

// MARK: - App Window Minimum Size Constraints

public struct AppWindowMinSize: Codable, Equatable, Hashable, Sendable {
    public var minWidth: Double
    public var minHeight: Double

    public init(minWidth: Double = 0, minHeight: Double = 0) {
        self.minWidth = minWidth.isFinite ? max(0, round(minWidth)) : 0
        self.minHeight = minHeight.isFinite ? max(0, round(minHeight)) : 0
    }

    public var isEmpty: Bool {
        minWidth <= 0 && minHeight <= 0
    }

    /// Empirically verified minimum window dimensions on macOS for built-in default apps.
    /// A value of 0 on either axis means "no known minimum yet" (auto-learned if clamped at runtime).
    public static let builtInDefaults: [String: AppWindowMinSize] = [
        AppBinding.douyin.bundleID: AppWindowMinSize(minWidth: 960, minHeight: 590),
        AppBinding.codex.bundleID: AppWindowMinSize(minWidth: 0, minHeight: 600),
        AppBinding.orca.bundleID: AppWindowMinSize(minWidth: 700, minHeight: 520),
        AppBinding.antigravity.bundleID: AppWindowMinSize(minWidth: 400, minHeight: 270),
    ]
}

// MARK: - App Configuration

public struct AppConfig: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var activePresetID: UUID
    public var presets: [TilePreset]
    public var globalHotkey: HotkeyCombo?
    public var autoLaunchMissingApps: Bool
    public var autoTileOnDisplayChange: Bool
    public var displayChangeDebounceSeconds: Double
    public var autoTileOnAppLaunch: Bool
    public var launchAtLogin: Bool
    public var raiseTiledWindows: Bool
    public var enforceMinSizeBounds: Bool
    public var liveResizeWhileDragging: Bool
    public var habitLearningEnabled: Bool
    public var passiveWindowObservationEnabled: Bool
    public var learnedMinSizes: [String: AppWindowMinSize]

    public init(
        schemaVersion: Int = AppConfig.currentSchemaVersion,
        activePresetID: UUID = TilePreset.defaultQuadID,
        presets: [TilePreset] = TilePreset.builtInDefaults,
        globalHotkey: HotkeyCombo? = .defaultQuadHotkey,
        autoLaunchMissingApps: Bool = true,
        autoTileOnDisplayChange: Bool = true,
        displayChangeDebounceSeconds: Double = 1.5,
        autoTileOnAppLaunch: Bool = false,
        launchAtLogin: Bool = false,
        raiseTiledWindows: Bool = true,
        enforceMinSizeBounds: Bool = true,
        liveResizeWhileDragging: Bool = false,
        habitLearningEnabled: Bool = true,
        passiveWindowObservationEnabled: Bool = true,
        learnedMinSizes: [String: AppWindowMinSize] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.activePresetID = activePresetID
        self.presets = presets
        self.globalHotkey = globalHotkey
        self.autoLaunchMissingApps = autoLaunchMissingApps
        self.autoTileOnDisplayChange = autoTileOnDisplayChange
        self.displayChangeDebounceSeconds = min(max(displayChangeDebounceSeconds, 0.5), 5.0)
        self.autoTileOnAppLaunch = autoTileOnAppLaunch
        self.launchAtLogin = launchAtLogin
        self.raiseTiledWindows = raiseTiledWindows
        self.enforceMinSizeBounds = enforceMinSizeBounds
        self.liveResizeWhileDragging = liveResizeWhileDragging
        self.habitLearningEnabled = habitLearningEnabled
        self.passiveWindowObservationEnabled = passiveWindowObservationEnabled
        self.learnedMinSizes = learnedMinSizes
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case activePresetID
        case presets
        case globalHotkey
        case autoLaunchMissingApps
        case autoTileOnDisplayChange
        case displayChangeDebounceSeconds
        case autoTileOnAppLaunch
        case launchAtLogin
        case raiseTiledWindows
        case enforceMinSizeBounds
        case liveResizeWhileDragging
        case habitLearningEnabled
        case passiveWindowObservationEnabled
        case learnedMinSizes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.activePresetID = try c.decodeIfPresent(UUID.self, forKey: .activePresetID) ?? TilePreset.defaultQuadID
        self.presets = try c.decodeIfPresent([TilePreset].self, forKey: .presets) ?? TilePreset.builtInDefaults
        self.globalHotkey = try c.decodeIfPresent(HotkeyCombo.self, forKey: .globalHotkey)
        self.autoLaunchMissingApps = try c.decodeIfPresent(Bool.self, forKey: .autoLaunchMissingApps) ?? true
        self.autoTileOnDisplayChange = try c.decodeIfPresent(Bool.self, forKey: .autoTileOnDisplayChange) ?? true
        let debounce = try c.decodeIfPresent(Double.self, forKey: .displayChangeDebounceSeconds) ?? 1.5
        self.displayChangeDebounceSeconds = debounce.isFinite ? min(max(debounce, 0.5), 5.0) : 1.5
        self.autoTileOnAppLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoTileOnAppLaunch) ?? false
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.raiseTiledWindows = try c.decodeIfPresent(Bool.self, forKey: .raiseTiledWindows) ?? true
        self.enforceMinSizeBounds = try c.decodeIfPresent(Bool.self, forKey: .enforceMinSizeBounds) ?? true
        self.liveResizeWhileDragging = try c.decodeIfPresent(Bool.self, forKey: .liveResizeWhileDragging) ?? false
        self.habitLearningEnabled = try c.decodeIfPresent(Bool.self, forKey: .habitLearningEnabled) ?? true
        self.passiveWindowObservationEnabled = try c.decodeIfPresent(Bool.self, forKey: .passiveWindowObservationEnabled) ?? true
        self.learnedMinSizes = try c.decodeIfPresent([String: AppWindowMinSize].self, forKey: .learnedMinSizes) ?? [:]
    }

    public static let defaultConfig = AppConfig()

    public var activePreset: TilePreset {
        presets.first(where: { $0.id == activePresetID }) ?? presets.first ?? .defaultQuadPreset
    }

    /// Built-in verified app minimum sizes overlaid with runtime-learned observations.
    public var effectiveMinSizes: [String: AppWindowMinSize] {
        var merged = AppWindowMinSize.builtInDefaults
        for (bundleID, learned) in learnedMinSizes {
            if let existing = merged[bundleID] {
                merged[bundleID] = AppWindowMinSize(
                    minWidth: learned.minWidth > 0 ? learned.minWidth : existing.minWidth,
                    minHeight: learned.minHeight > 0 ? learned.minHeight : existing.minHeight
                )
            } else if !learned.isEmpty {
                merged[bundleID] = learned
            }
        }
        return merged
    }

    /// Updates `learnedMinSizes` from a single observed placement result.
    /// Returns `true` if `learnedMinSizes` changed.
    @discardableResult
    public mutating func recordObservedWindowSize(
        bundleID: String,
        targetRect: CGRect,
        actualRect: CGRect,
        clampedByMinSize: Bool
    ) -> Bool {
        let existingEffective = effectiveMinSizes[bundleID] ?? AppWindowMinSize()
        var currentLearned = learnedMinSizes[bundleID] ?? AppWindowMinSize()
        var changed = false

        if clampedByMinSize {
            if actualRect.width > targetRect.width + 6.0 {
                let observedW = round(actualRect.width)
                if observedW >= 200 && observedW <= 2200 && abs(observedW - existingEffective.minWidth) >= 2.0 {
                    currentLearned.minWidth = observedW
                    changed = true
                }
            }
            if actualRect.height > targetRect.height + 6.0 {
                let observedH = round(actualRect.height)
                if observedH >= 160 && observedH <= 1600 && abs(observedH - existingEffective.minHeight) >= 2.0 {
                    currentLearned.minHeight = observedH
                    changed = true
                }
            }
        } else {
            // Self-heal overly strict learned values when a window cleanly accepts a smaller exact size
            if currentLearned.minWidth > 0 && actualRect.width + 6.0 < currentLearned.minWidth {
                currentLearned.minWidth = 0
                changed = true
            }
            if currentLearned.minHeight > 0 && actualRect.height + 6.0 < currentLearned.minHeight {
                currentLearned.minHeight = 0
                changed = true
            }
        }

        if changed {
            if currentLearned.isEmpty {
                learnedMinSizes.removeValue(forKey: bundleID)
            } else {
                learnedMinSizes[bundleID] = currentLearned
            }
        }
        return changed
    }

    public func normalized() -> AppConfig {
        var copy = self
        copy.schemaVersion = Self.currentSchemaVersion
        copy.presets = presets.map { $0.normalized() }
        if copy.presets.isEmpty {
            copy.presets = TilePreset.builtInDefaults
        }
        if !copy.presets.contains(where: { $0.id == copy.activePresetID }) {
            copy.activePresetID = copy.presets[0].id
        }
        if !copy.displayChangeDebounceSeconds.isFinite {
            copy.displayChangeDebounceSeconds = 1.5
        } else {
            copy.displayChangeDebounceSeconds = min(max(copy.displayChangeDebounceSeconds, 0.5), 5.0)
        }
        copy.learnedMinSizes = copy.learnedMinSizes.filter { !$0.key.isEmpty && !$0.value.isEmpty }
        return copy
    }
}
