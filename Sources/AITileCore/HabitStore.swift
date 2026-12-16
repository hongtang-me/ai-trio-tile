import Foundation

// MARK: - Habit Persistence Schema (Privacy-Safe: Bundle IDs, Layout Roles, Ratios & Timestamps Only)

public enum TimeBucket: String, Codable, CaseIterable, Hashable, Sendable {
    case morning    // 06:00–11:59
    case afternoon  // 12:00–17:59
    case evening    // 18:00–22:59
    case lateNight  // 23:00–05:59

    public var displayName: String {
        switch self {
        case .morning: return "上午"
        case .afternoon: return "下午"
        case .evening: return "晚间"
        case .lateNight: return "深夜"
        }
    }

    public static func from(date: Date = Date(), calendar: Calendar = .current) -> TimeBucket {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 6..<12: return .morning
        case 12..<18: return .afternoon
        case 18..<23: return .evening
        default: return .lateNight
        }
    }
}

public enum HabitEventKind: String, Codable, Hashable, Sendable {
    case activeTile
    case slotAssign
    case ratioCommit
    case recommendationAccepted
    case recommendationRejected
    case passiveObservation
}

public struct HabitSlotEntry: Codable, Equatable, Hashable, Sendable {
    public var role: SlotRole
    public var bundleID: String

    public init(role: SlotRole, bundleID: String) {
        self.role = role
        self.bundleID = bundleID
    }
}

public struct HabitEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var kind: HabitEventKind
    public var timestamp: Date
    public var weight: Double
    public var layoutMode: LayoutMode
    public var slots: [HabitSlotEntry]
    public var displayKey: String
    public var timeBucket: TimeBucket
    public var horizontalRatio: Double?
    public var verticalRatio: Double?
    public var manualRatioAdjusted: Bool

    public init(
        id: UUID = UUID(),
        kind: HabitEventKind,
        timestamp: Date = Date(),
        weight: Double,
        layoutMode: LayoutMode,
        slots: [HabitSlotEntry],
        displayKey: String,
        timeBucket: TimeBucket,
        horizontalRatio: Double? = nil,
        verticalRatio: Double? = nil,
        manualRatioAdjusted: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.timestamp = timestamp
        self.weight = weight.isFinite ? weight : 0
        self.layoutMode = layoutMode
        self.slots = slots.filter { !$0.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        self.displayKey = displayKey
        self.timeBucket = timeBucket
        self.horizontalRatio = horizontalRatio.map { SplitConfiguration.clampRatio($0) }
        self.verticalRatio = verticalRatio.map { SplitConfiguration.clampRatio($0) }
        self.manualRatioAdjusted = manualRatioAdjusted
    }
}

public struct HabitSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var events: [HabitEvent]

    public init(
        schemaVersion: Int = HabitSnapshot.currentSchemaVersion,
        events: [HabitEvent] = []
    ) {
        self.schemaVersion = schemaVersion
        self.events = events
    }

    public static let empty = HabitSnapshot()
}

// MARK: - Habit Codec & Atomic File Store

public enum HabitCodec {
    public static func encode(_ snapshot: HabitSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    public static func decode(data: Data) throws -> HabitSnapshot {
        let decoder = JSONDecoder()
        var decoded = try decoder.decode(HabitSnapshot.self, from: data)
        decoded.schemaVersion = HabitSnapshot.currentSchemaVersion
        // Sanitize invalid entries defensively on load
        decoded.events = decoded.events.compactMap { event in
            guard event.weight.isFinite else { return nil }
            let cleanSlots = event.slots.filter { !$0.bundleID.isEmpty }
            guard !cleanSlots.isEmpty else { return nil }
            var copy = event
            copy.slots = cleanSlots
            copy.horizontalRatio = event.horizontalRatio.map { SplitConfiguration.clampRatio($0) }
            copy.verticalRatio = event.verticalRatio.map { SplitConfiguration.clampRatio($0) }
            return copy
        }
        return decoded
    }
}

public final class HabitFileStore: @unchecked Sendable {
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
                .appendingPathComponent("habits.json")
        }
    }

    /// Loads `habits.json`, recovering cleanly to an empty snapshot if missing or corrupted.
    public func load() -> HabitSnapshot {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return .empty
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try HabitCodec.decode(data: data)
        } catch {
            return .empty
        }
    }

    public func save(_ snapshot: HabitSnapshot) throws {
        let dir = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try HabitCodec.encode(snapshot)
        try data.write(to: fileURL, options: [.atomic])
    }

    public func clear() throws {
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
    }
}
