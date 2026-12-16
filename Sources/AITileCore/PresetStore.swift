import Foundation

// MARK: - Legacy V1 Config Schema for Smooth Upgrade Migration

public struct LegacyV1Target: Codable, Equatable, Sendable {
    public var label: String
    public var bundleID: String
    public var fallbackPath: String?

    public init(label: String, bundleID: String, fallbackPath: String? = nil) {
        self.label = label
        self.bundleID = bundleID
        self.fallbackPath = fallbackPath
    }
}

public struct LegacyV1Config: Codable, Equatable, Sendable {
    public var schemaVersion: Int?
    public var defaultMode: String?
    public var preferredDisplayName: String?
    public var preferredDisplayUUID: String?
    public var targets: [LegacyV1Target]?
    public var horizontalRatio: Double?
    public var verticalRatio: Double?
    public var gap: Double?
    public var outerPadding: Double?
    public var autoLaunchMissingApps: Bool?

    public init(
        schemaVersion: Int? = 1,
        defaultMode: String? = nil,
        preferredDisplayName: String? = nil,
        preferredDisplayUUID: String? = nil,
        targets: [LegacyV1Target]? = nil,
        horizontalRatio: Double? = nil,
        verticalRatio: Double? = nil,
        gap: Double? = nil,
        outerPadding: Double? = nil,
        autoLaunchMissingApps: Bool? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.defaultMode = defaultMode
        self.preferredDisplayName = preferredDisplayName
        self.preferredDisplayUUID = preferredDisplayUUID
        self.targets = targets
        self.horizontalRatio = horizontalRatio
        self.verticalRatio = verticalRatio
        self.gap = gap
        self.outerPadding = outerPadding
        self.autoLaunchMissingApps = autoLaunchMissingApps
    }
}

// MARK: - Config Codec & Migrator

public enum ConfigCodec {
    private struct VersionProbe: Decodable {
        let schemaVersion: Int?
        let presets: [TilePreset]?
    }

    public static func encode(_ config: AppConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(config.normalized())
    }

    /// Decodes a v2 `AppConfig` or migrates a legacy v1 JSON configuration cleanly.
    public static func decodeAndMigrate(data: Data) throws -> (config: AppConfig, migratedFromLegacy: Bool) {
        let decoder = JSONDecoder()

        // First probe schemaVersion & presence of v2 presets
        let probe = try? decoder.decode(VersionProbe.self, from: data)
        if let version = probe?.schemaVersion, version >= AppConfig.currentSchemaVersion {
            let decoded = try decoder.decode(AppConfig.self, from: data)
            return (decoded.normalized(), false)
        }
        if probe?.presets != nil, (probe?.schemaVersion ?? 2) >= 2 {
            let decoded = try decoder.decode(AppConfig.self, from: data)
            return (decoded.normalized(), false)
        }

        // Attempt legacy v1 migration
        if let legacy = try? decoder.decode(LegacyV1Config.self, from: data),
           legacy.schemaVersion == 1
            || legacy.defaultMode != nil
            || legacy.preferredDisplayName != nil
            || legacy.targets != nil
            || legacy.horizontalRatio != nil
            || legacy.verticalRatio != nil {
            return (migrate(legacy: legacy), true)
        }

        // Final fallback: attempt direct AppConfig decode so caller gets the exact decoding error if truly malformed
        let decoded = try decoder.decode(AppConfig.self, from: data)
        return (decoded.normalized(), false)
    }

    public static func migrate(legacy: LegacyV1Config) -> AppConfig {
        let displayPref: DisplayPreference
        if let name = legacy.preferredDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            displayPref = DisplayPreference.specific(uuid: legacy.preferredDisplayUUID, name: name)
        } else if let uuid = legacy.preferredDisplayUUID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !uuid.isEmpty {
            displayPref = DisplayPreference(mode: .specific, displayUUID: uuid, displayName: nil)
        } else {
            displayPref = .autoExternal
        }

        let split = SplitConfiguration(
            horizontalRatio: legacy.horizontalRatio ?? 0.5,
            verticalRatio: legacy.verticalRatio ?? 0.5,
            gap: legacy.gap ?? 0.0,
            outerPadding: legacy.outerPadding ?? 0.0
        )

        var quadPreset = TilePreset.defaultQuadPreset
        quadPreset.split = split
        quadPreset.displayPreference = displayPref

        var trioPreset = TilePreset.classicTrioPreset
        trioPreset.split = SplitConfiguration(
            horizontalRatio: 0.5,
            verticalRatio: 0.5,
            gap: split.gap,
            outerPadding: split.outerPadding
        )
        trioPreset.displayPreference = displayPref

        var duoPreset = TilePreset.classicDuoPreset
        duoPreset.split = trioPreset.split
        duoPreset.displayPreference = displayPref

        var presets: [TilePreset] = [quadPreset, trioPreset, duoPreset]

        // Preserve any custom v1 targets in a dedicated migrated preset if they differ from stock trio
        if let legacyTargets = legacy.targets, !legacyTargets.isEmpty {
            let converted = legacyTargets.map {
                AppBinding(
                    label: $0.label,
                    bundleID: $0.bundleID,
                    fallbackPath: $0.fallbackPath ?? "/Applications/\($0.label).app"
                )
            }
            let stockTrioIDs = [AppBinding.codex.bundleID, AppBinding.gemini.bundleID, AppBinding.antigravity.bundleID]
            let convertedIDs = converted.map(\.bundleID)
            if convertedIDs != stockTrioIDs {
                let mode: LayoutMode
                switch converted.count {
                case 4...: mode = .quad2x2
                case 3: mode = .threeColumns
                default: mode = .twoColumns
                }
                let roles = mode.orderedRoles
                let slots = roles.enumerated().map { idx, role in
                    SlotAssignment(role: role, app: idx < converted.count ? converted[idx] : nil)
                }
                presets.append(
                    TilePreset(
                        name: "原配置迁移",
                        layoutMode: mode,
                        split: split,
                        slots: slots,
                        displayPreference: displayPref,
                        isBuiltIn: false
                    )
                )
            }
        }

        // Default to Quad on upgrade, unless v1 explicitly pinned a specific legacy mode AND user customized targets
        let activeID: UUID
        if let modeStr = legacy.defaultMode?.lowercased(), modeStr == "twocolumns" || modeStr == "2" {
            activeID = duoPreset.id
        } else if let modeStr = legacy.defaultMode?.lowercased(), modeStr == "threecolumns" || modeStr == "3" {
            activeID = trioPreset.id
        } else {
            activeID = quadPreset.id
        }

        return AppConfig(
            schemaVersion: AppConfig.currentSchemaVersion,
            activePresetID: activeID,
            presets: presets,
            globalHotkey: .defaultQuadHotkey,
            autoLaunchMissingApps: legacy.autoLaunchMissingApps ?? true,
            autoTileOnDisplayChange: true,
            displayChangeDebounceSeconds: 1.5,
            autoTileOnAppLaunch: false,
            launchAtLogin: false,
            raiseTiledWindows: true
        ).normalized()
    }
}

// MARK: - Preset File Store

public final class ConfigFileStore: @unchecked Sendable {
    public let fileURL: URL
    private let fileManager: FileManager

    public init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("AITrioTile", isDirectory: true)
                .appendingPathComponent("config.json")
        }
    }

    public func load() -> (config: AppConfig, migrated: Bool) {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return (.defaultConfig, false)
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try ConfigCodec.decodeAndMigrate(data: data)
            if decoded.migratedFromLegacy {
                try? save(decoded.config)
            }
            return (decoded.config, decoded.migratedFromLegacy)
        } catch {
            return (.defaultConfig, false)
        }
    }

    public func save(_ config: AppConfig) throws {
        let dir = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try ConfigCodec.encode(config)
        try data.write(to: fileURL, options: [.atomic])
    }
}
