import CoreGraphics
import Foundation

// MARK: - Recommendation Models

public struct SlotAppRecommendation: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { bundleID }
    public let bundleID: String
    public let score: Double
    public let confidence: Double
    public let reason: String
    public let isRunning: Bool

    public init(
        bundleID: String,
        score: Double,
        confidence: Double,
        reason: String,
        isRunning: Bool
    ) {
        self.bundleID = bundleID
        self.score = score
        self.confidence = confidence
        self.reason = reason
        self.isRunning = isRunning
    }
}

public struct GoldenRatioRecommendation: Equatable, Hashable, Sendable {
    public let horizontalRatio: Double
    public let verticalRatio: Double
    public let sampleCount: Int
    public let totalWeight: Double

    public init(
        horizontalRatio: Double,
        verticalRatio: Double,
        sampleCount: Int,
        totalWeight: Double
    ) {
        self.horizontalRatio = SplitConfiguration.clampRatio(horizontalRatio)
        self.verticalRatio = SplitConfiguration.clampRatio(verticalRatio)
        self.sampleCount = sampleCount
        self.totalWeight = totalWeight
    }

    public var formattedSummary: String {
        let h = Int(round(horizontalRatio * 100))
        let v = Int(round(verticalRatio * 100))
        return "\(h)%:\(100 - h)% · \(v)%:\(100 - v)%"
    }
}

public struct SmartFillResult: Equatable, Sendable {
    public let assignments: [SlotRole: String]
    public let filledRoles: [SlotRole]
    public let goldenRatio: GoldenRatioRecommendation?
    public let totalScore: Double

    public init(
        assignments: [SlotRole: String],
        filledRoles: [SlotRole],
        goldenRatio: GoldenRatioRecommendation?,
        totalScore: Double
    ) {
        self.assignments = assignments
        self.filledRoles = filledRoles
        self.goldenRatio = goldenRatio
        self.totalScore = totalScore
    }
}

public struct LayoutRecommendation: Equatable, Sendable, Identifiable {
    public var id: String { signature }
    public let signature: String
    public let layoutMode: LayoutMode
    public let slots: [HabitSlotEntry]
    public let goldenRatio: GoldenRatioRecommendation?
    public let confidence: Double
    public let score: Double
    public let matchedRunningCount: Int
    public let reason: String
    public let matchingPresetID: UUID?

    public init(
        signature: String,
        layoutMode: LayoutMode,
        slots: [HabitSlotEntry],
        goldenRatio: GoldenRatioRecommendation?,
        confidence: Double,
        score: Double,
        matchedRunningCount: Int,
        reason: String,
        matchingPresetID: UUID?
    ) {
        self.signature = signature
        self.layoutMode = layoutMode
        self.slots = slots
        self.goldenRatio = goldenRatio
        self.confidence = confidence
        self.score = score
        self.matchedRunningCount = matchedRunningCount
        self.reason = reason
        self.matchingPresetID = matchingPresetID
    }
}

// MARK: - Local Offline Habit Learning & Smart Recommendation Engine

public struct HabitEngine: Equatable, Sendable {
    public static let halfLifeDays: Double = 14.0
    public static let decayLambda: Double = log(2.0) / halfLifeDays
    public static let maxEventCount: Int = 500
    public static let rejectionCooldownSeconds: TimeInterval = 6.0 * 3600.0
    public static let layoutConfidenceThreshold: Double = 0.52
    public static let meaningfulRatioDelta: Double = 0.03

    public private(set) var events: [HabitEvent]

    public init(snapshot: HabitSnapshot = .empty) {
        self.events = snapshot.events
        if self.events.count > Self.maxEventCount {
            self.pruneExcessEvents(now: Date())
        }
    }

    public init(events: [HabitEvent]) {
        self.events = events
        if self.events.count > Self.maxEventCount {
            self.pruneExcessEvents(now: Date())
        }
    }

    public var snapshot: HabitSnapshot {
        HabitSnapshot(schemaVersion: HabitSnapshot.currentSchemaVersion, events: events)
    }

    public var sampleCount: Int {
        events.count
    }

    // MARK: - Static Helpers

    /// Exponential 14-day half-life time decay factor in `(0, 1]`.
    public static func decayFactor(ageSeconds: TimeInterval) -> Double {
        let ageDays = max(0.0, ageSeconds) / 86_400.0
        return exp(-decayLambda * ageDays)
    }

    public static func displayKey(for screen: ScreenDescriptor?) -> String {
        guard let screen else { return "" }
        if let uuid = screen.uuid?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty {
            return uuid
        }
        return screen.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Canonical, deterministic signature for a layout's bound slots (sorted by role).
    public static func comboSignature(mode: LayoutMode, slots: [HabitSlotEntry]) -> String {
        let ordered = canonicalSlots(slots, for: mode)
        guard !ordered.isEmpty else { return "\(mode.rawValue)|empty" }
        var out = mode.rawValue
        out.reserveCapacity(96)
        out.append("|")
        for (idx, entry) in ordered.enumerated() {
            if idx > 0 { out.append(",") }
            out.append(entry.role.rawValue)
            out.append("=")
            out.append(entry.bundleID)
        }
        return out
    }

    public static func comboSignature(for preset: TilePreset) -> String {
        var out = preset.layoutMode.rawValue
        out.reserveCapacity(96)
        out.append("|")
        var count = 0
        for role in preset.layoutMode.orderedRoles {
            if let app = preset.app(for: role), !app.bundleID.isEmpty {
                if count > 0 { out.append(",") }
                out.append(role.rawValue)
                out.append("=")
                out.append(app.bundleID)
                count += 1
            }
        }
        return count == 0 ? "\(preset.layoutMode.rawValue)|empty" : out
    }

    public static func canonicalSlots(_ slots: [HabitSlotEntry], for mode: LayoutMode) -> [HabitSlotEntry] {
        // Fast path: already in canonical order with non-empty bundleIDs (0 heap allocations)
        let roles = mode.orderedRoles
        if slots.count <= roles.count {
            var lastRoleIdx = -1
            var isAlreadyCanonical = true
            for entry in slots {
                guard !entry.bundleID.isEmpty,
                      let rIdx = roles.firstIndex(of: entry.role),
                      rIdx > lastRoleIdx else {
                    isAlreadyCanonical = false
                    break
                }
                lastRoleIdx = rIdx
            }
            if isAlreadyCanonical {
                return slots
            }
        }

        var byRole: [SlotRole: String] = [:]
        byRole.reserveCapacity(slots.count)
        for entry in slots where !entry.bundleID.isEmpty {
            byRole[entry.role] = entry.bundleID
        }
        return roles.compactMap { role in
            guard let bid = byRole[role] else { return nil }
            return HabitSlotEntry(role: role, bundleID: bid)
        }
    }

    public static func slotEntries(from assignments: [SlotAssignment]) -> [HabitSlotEntry] {
        assignments.compactMap { slot in
            guard let app = slot.app, !app.bundleID.isEmpty else { return nil }
            return HabitSlotEntry(role: slot.role, bundleID: app.bundleID)
        }
    }

    // MARK: - Event Recording & Rolling History Eviction

    public mutating func recordEvent(_ event: HabitEvent, now: Date? = nil) {
        guard !event.slots.isEmpty, event.weight.isFinite else { return }
        events.append(event)
        if events.count > Self.maxEventCount {
            pruneExcessEvents(now: now ?? event.timestamp)
        }
    }

    public mutating func recordActiveTile(
        mode: LayoutMode,
        slots: [HabitSlotEntry],
        displayKey: String,
        split: SplitConfiguration,
        at timestamp: Date = Date(),
        calendar: Calendar = .current,
        weight: Double = 1.0
    ) {
        let canonical = Self.canonicalSlots(slots, for: mode)
        guard !canonical.isEmpty else { return }
        recordEvent(
            HabitEvent(
                kind: .activeTile,
                timestamp: timestamp,
                weight: weight,
                layoutMode: mode,
                slots: canonical,
                displayKey: displayKey,
                timeBucket: TimeBucket.from(date: timestamp, calendar: calendar),
                horizontalRatio: mode == .quad2x2 ? split.horizontalRatio : nil,
                verticalRatio: mode == .quad2x2 ? split.verticalRatio : nil,
                manualRatioAdjusted: false
            ),
            now: timestamp
        )
    }

    public mutating func recordSlotAssign(
        mode: LayoutMode,
        role: SlotRole,
        bundleID: String,
        displayKey: String,
        at timestamp: Date = Date(),
        calendar: Calendar = .current,
        weight: Double = 0.7
    ) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recordEvent(
            HabitEvent(
                kind: .slotAssign,
                timestamp: timestamp,
                weight: weight,
                layoutMode: mode,
                slots: [HabitSlotEntry(role: role, bundleID: trimmed)],
                displayKey: displayKey,
                timeBucket: TimeBucket.from(date: timestamp, calendar: calendar)
            ),
            now: timestamp
        )
    }

    public mutating func recordRatioCommit(
        mode: LayoutMode,
        slots: [HabitSlotEntry],
        displayKey: String,
        horizontalRatio: Double,
        verticalRatio: Double,
        at timestamp: Date = Date(),
        calendar: Calendar = .current,
        weight: Double = 1.0
    ) {
        guard mode == .quad2x2 else { return }
        let canonical = Self.canonicalSlots(slots, for: mode)
        guard !canonical.isEmpty else { return }
        recordEvent(
            HabitEvent(
                kind: .ratioCommit,
                timestamp: timestamp,
                weight: weight,
                layoutMode: mode,
                slots: canonical,
                displayKey: displayKey,
                timeBucket: TimeBucket.from(date: timestamp, calendar: calendar),
                horizontalRatio: horizontalRatio,
                verticalRatio: verticalRatio,
                manualRatioAdjusted: true
            ),
            now: timestamp
        )
    }

    public mutating func recordRecommendationAccepted(
        _ recommendation: LayoutRecommendation,
        displayKey: String,
        at timestamp: Date = Date(),
        calendar: Calendar = .current
    ) {
        let canonical = Self.canonicalSlots(recommendation.slots, for: recommendation.layoutMode)
        guard !canonical.isEmpty else { return }
        recordEvent(
            HabitEvent(
                kind: .recommendationAccepted,
                timestamp: timestamp,
                weight: 1.2,
                layoutMode: recommendation.layoutMode,
                slots: canonical,
                displayKey: displayKey,
                timeBucket: TimeBucket.from(date: timestamp, calendar: calendar),
                horizontalRatio: recommendation.goldenRatio?.horizontalRatio,
                verticalRatio: recommendation.goldenRatio?.verticalRatio,
                manualRatioAdjusted: false
            ),
            now: timestamp
        )
    }

    public mutating func recordRecommendationRejected(
        mode: LayoutMode,
        slots: [HabitSlotEntry],
        displayKey: String,
        at timestamp: Date = Date(),
        calendar: Calendar = .current,
        weight: Double = -0.65
    ) {
        let canonical = Self.canonicalSlots(slots, for: mode)
        guard !canonical.isEmpty else { return }
        recordEvent(
            HabitEvent(
                kind: .recommendationRejected,
                timestamp: timestamp,
                weight: -abs(weight),
                layoutMode: mode,
                slots: canonical,
                displayKey: displayKey,
                timeBucket: TimeBucket.from(date: timestamp, calendar: calendar)
            ),
            now: timestamp
        )
    }

    /// Records mild negative feedback when the user replaces a recommended slot shortly after accepting,
    /// while boosting the newly chosen app for that slot.
    public mutating func recordSlotOverrideFeedback(
        mode: LayoutMode,
        role: SlotRole,
        rejectedBundleID: String,
        chosenBundleID: String?,
        displayKey: String,
        at timestamp: Date = Date(),
        calendar: Calendar = .current
    ) {
        let bucket = TimeBucket.from(date: timestamp, calendar: calendar)
        if !rejectedBundleID.isEmpty {
            recordEvent(
                HabitEvent(
                    kind: .recommendationRejected,
                    timestamp: timestamp,
                    weight: -0.50,
                    layoutMode: mode,
                    slots: [HabitSlotEntry(role: role, bundleID: rejectedBundleID)],
                    displayKey: displayKey,
                    timeBucket: bucket
                ),
                now: timestamp
            )
        }
        if let chosen = chosenBundleID, !chosen.isEmpty {
            recordEvent(
                HabitEvent(
                    kind: .slotAssign,
                    timestamp: timestamp,
                    weight: 0.85,
                    layoutMode: mode,
                    slots: [HabitSlotEntry(role: role, bundleID: chosen)],
                    displayKey: displayKey,
                    timeBucket: bucket
                ),
                now: timestamp
            )
        }
    }

    /// Records a low-weight (`0.25`) passive window placement observation.
    public mutating func recordPassiveObservation(
        mode: LayoutMode,
        role: SlotRole,
        bundleID: String,
        displayKey: String,
        at timestamp: Date = Date(),
        calendar: Calendar = .current,
        weight: Double = 0.25
    ) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recordEvent(
            HabitEvent(
                kind: .passiveObservation,
                timestamp: timestamp,
                weight: weight,
                layoutMode: mode,
                slots: [HabitSlotEntry(role: role, bundleID: trimmed)],
                displayKey: displayKey,
                timeBucket: TimeBucket.from(date: timestamp, calendar: calendar)
            ),
            now: timestamp
        )
    }

    public mutating func clearAll() {
        events.removeAll()
    }

    /// Smoothly evicts the oldest lowest-weight decayed events whenever history exceeds `maxEventCount`.
    private mutating func pruneExcessEvents(now: Date) {
        let excess = events.count - Self.maxEventCount
        guard excess > 0 else { return }

        var scored: [(index: Int, retention: Double, timestamp: Date)] = []
        scored.reserveCapacity(events.count)
        for (idx, event) in events.enumerated() {
            let age = max(0.0, now.timeIntervalSince(event.timestamp))
            let decay = Self.decayFactor(ageSeconds: age)
            let recencyProtection = (age < 3600.0) ? 10.0 : 0.0
            let retention = abs(event.weight) * decay + recencyProtection
            scored.append((idx, retention, event.timestamp))
        }

        scored.sort { lhs, rhs in
            if abs(lhs.retention - rhs.retention) > 1e-6 {
                return lhs.retention < rhs.retention
            }
            return lhs.timestamp < rhs.timestamp
        }

        var dropIndices = Set<Int>()
        dropIndices.reserveCapacity(excess)
        for i in 0..<excess {
            dropIndices.insert(scored[i].index)
        }

        var kept: [HabitEvent] = []
        kept.reserveCapacity(Self.maxEventCount)
        for (idx, event) in events.enumerated() where !dropIndices.contains(idx) {
            kept.append(event)
        }
        events = kept
    }

    // MARK: - Capability A: Per-Slot "猜你想放 Top-3" & One-Click "智能补位"

    private struct SlotAccumulator {
        var realScore: Double = 0
        var positiveRealScore: Double = 0
        var exactSlotScore: Double = 0
        var displayMatchScore: Double = 0
        var timeMatchScore: Double = 0
        var recentScore: Double = 0
        var priorScore: Double = 0
    }

    private static func spatialAffinity(
        sourceMode: LayoutMode,
        sourceRole: SlotRole,
        targetMode: LayoutMode,
        targetRole: SlotRole
    ) -> Double {
        if sourceMode == targetMode && sourceRole == targetRole {
            return 1.0
        }
        let isSourceLeft = (sourceRole == .topLeft || sourceRole == .bottomLeft || sourceRole == .left)
        let isTargetLeft = (targetRole == .topLeft || targetRole == .bottomLeft || targetRole == .left)
        if isSourceLeft && isTargetLeft {
            return sourceMode == targetMode ? 0.14 : 0.35
        }
        let isSourceRight = (sourceRole == .topRight || sourceRole == .bottomRight || sourceRole == .right)
        let isTargetRight = (targetRole == .topRight || targetRole == .bottomRight || targetRole == .right)
        if isSourceRight && isTargetRight {
            return sourceMode == targetMode ? 0.14 : 0.35
        }
        if sourceMode == targetMode {
            return 0.06
        }
        return 0.0
    }

    public func recommendAppsForSlot(
        mode: LayoutMode,
        slot: SlotRole,
        displayKey: String,
        timeBucket: TimeBucket,
        runningBundleIDs: Set<String>,
        excludingBundleIDs: Set<String> = [],
        priorPresets: [TilePreset] = [],
        limit: Int = 3,
        now: Date = Date()
    ) -> [SlotAppRecommendation] {
        guard limit > 0 else { return [] }

        var accByBundle: [String: SlotAccumulator] = [:]
        accByBundle.reserveCapacity(16)
        var totalRealWeightForSlot: Double = 0

        let threeDaysSeconds: TimeInterval = 3.0 * 86_400.0

        for event in events {
            let age = max(0.0, now.timeIntervalSince(event.timestamp))
            let decay = Self.decayFactor(ageSeconds: age)
            let displayMatches = !displayKey.isEmpty && event.displayKey == displayKey
            let timeMatches = event.timeBucket == timeBucket

            for entry in event.slots {
                let bid = entry.bundleID
                if excludingBundleIDs.contains(bid) { continue }

                if event.weight < 0 {
                    // Negative feedback only penalizes the exact (mode, slot) placement
                    guard event.layoutMode == mode && entry.role == slot else { continue }
                    var acc = accByBundle[bid] ?? SlotAccumulator()
                    acc.realScore += event.weight * decay
                    accByBundle[bid] = acc
                    continue
                }

                let affinity = Self.spatialAffinity(
                    sourceMode: event.layoutMode,
                    sourceRole: entry.role,
                    targetMode: mode,
                    targetRole: slot
                )
                guard affinity > 0 else { continue }

                var contextMult = 1.0
                if displayMatches { contextMult += 0.35 }
                if timeMatches { contextMult += 0.25 }

                let contrib = event.weight * decay * affinity * contextMult
                var acc = accByBundle[bid] ?? SlotAccumulator()
                acc.realScore += contrib
                acc.positiveRealScore += contrib
                if event.layoutMode == mode && entry.role == slot {
                    acc.exactSlotScore += contrib
                    totalRealWeightForSlot += event.weight * decay
                }
                if displayMatches {
                    acc.displayMatchScore += contrib
                }
                if timeMatches {
                    acc.timeMatchScore += contrib
                }
                if age <= threeDaysSeconds {
                    acc.recentScore += contrib
                }
                accByBundle[bid] = acc
            }
        }

        // Cold-start prior from configured presets (fades rapidly once real user samples arrive)
        if !priorPresets.isEmpty {
            let priorScale = 1.0 / (1.0 + totalRealWeightForSlot * 1.5)
            if priorScale >= 0.08 {
                for preset in priorPresets {
                    for slotAssignment in preset.slots {
                        guard let app = slotAssignment.app,
                              !app.bundleID.isEmpty,
                              !excludingBundleIDs.contains(app.bundleID) else { continue }
                        let rawPrior: Double
                        if preset.layoutMode == mode && slotAssignment.role == slot {
                            rawPrior = 0.24
                        } else if Self.spatialAffinity(
                            sourceMode: preset.layoutMode,
                            sourceRole: slotAssignment.role,
                            targetMode: mode,
                            targetRole: slot
                        ) >= 0.30 {
                            rawPrior = 0.10
                        } else {
                            continue
                        }
                        var acc = accByBundle[app.bundleID] ?? SlotAccumulator()
                        acc.priorScore = max(acc.priorScore, rawPrior * priorScale)
                        accByBundle[app.bundleID] = acc
                    }
                }
            }
        }

        var results: [SlotAppRecommendation] = []
        results.reserveCapacity(accByBundle.count)

        for (bid, acc) in accByBundle {
            let baseScore = max(0.0, acc.realScore) + acc.priorScore
            guard baseScore >= 0.08 else { continue }

            let isRunning = runningBundleIDs.contains(bid)
            let finalScore = isRunning ? (baseScore * 1.18 + 0.05) : baseScore
            let confidence = min(0.99, finalScore / (finalScore + 1.4))

            let reason: String
            if acc.positiveRealScore < 0.05 {
                reason = "预设常用"
            } else if acc.recentScore >= 0.9 && acc.recentScore >= acc.positiveRealScore * 0.65 {
                reason = "近期高频"
            } else if acc.exactSlotScore >= 0.55 {
                reason = "常用\(slot.displayName)"
            } else if acc.timeMatchScore >= 0.45 && acc.timeMatchScore >= acc.displayMatchScore {
                reason = "\(timeBucket.displayName)常用"
            } else if isRunning {
                reason = "运行中常用"
            } else {
                reason = "常用\(slot.displayName)"
            }

            results.append(
                SlotAppRecommendation(
                    bundleID: bid,
                    score: finalScore,
                    confidence: confidence,
                    reason: reason,
                    isRunning: isRunning
                )
            )
        }

        results.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 {
                return lhs.score > rhs.score
            }
            if lhs.isRunning != rhs.isRunning {
                return lhs.isRunning
            }
            return lhs.bundleID < rhs.bundleID
        }

        if results.count > limit {
            return Array(results.prefix(limit))
        }
        return results
    }

    /// Optimal duplicate-free maximum-weight assignment of apps to slots for the given layout mode.
    /// When `fillEmptyOnly` is `true` and some slots are empty, keeps existing bound slots fixed and
    /// fills only empty slots. When `fillEmptyOnly` is `false` (or all slots are empty), optimally
    /// assigns across all roles preferring currently running learned apps.
    public func smartFillSlots(
        mode: LayoutMode,
        currentSlots: [SlotAssignment],
        runningBundleIDs: Set<String>,
        availableBundleIDs: Set<String>? = nil,
        displayKey: String,
        timeBucket: TimeBucket,
        priorPresets: [TilePreset] = [],
        fillEmptyOnly: Bool = true,
        now: Date = Date()
    ) -> SmartFillResult {
        let roles = mode.orderedRoles
        let currentMap: [SlotRole: String] = Dictionary(
            uniqueKeysWithValues: currentSlots.compactMap { slot in
                guard let app = slot.app, !app.bundleID.isEmpty else { return nil }
                return (slot.role, app.bundleID)
            }
        )

        let targetRoles: [SlotRole]
        var lockedAssignments: [SlotRole: String] = [:]
        var usedBundles = Set<String>()

        let emptyRoles = roles.filter { currentMap[$0] == nil }
        if fillEmptyOnly && !emptyRoles.isEmpty {
            targetRoles = emptyRoles
            for role in roles {
                if let bid = currentMap[role] {
                    lockedAssignments[role] = bid
                    usedBundles.insert(bid)
                }
            }
        } else {
            targetRoles = roles
        }

        // Single-pass per-role scoring over all events (avoids redundant O(roles * events) scans)
        var accByRole: [[String: SlotAccumulator]] = Array(repeating: [:], count: targetRoles.count)
        var totalRealByRole: [Double] = Array(repeating: 0.0, count: targetRoles.count)

        for event in events {
            let age = max(0.0, now.timeIntervalSince(event.timestamp))
            let decay = Self.decayFactor(ageSeconds: age)
            let displayMatches = !displayKey.isEmpty && event.displayKey == displayKey
            let timeMatches = event.timeBucket == timeBucket
            var contextMult = 1.0
            if displayMatches { contextMult += 0.35 }
            if timeMatches { contextMult += 0.25 }

            for entry in event.slots {
                let bid = entry.bundleID
                if usedBundles.contains(bid) { continue }
                if let allowed = availableBundleIDs, !allowed.contains(bid) { continue }

                for (rIdx, targetRole) in targetRoles.enumerated() {
                    if event.weight < 0 {
                        guard event.layoutMode == mode && entry.role == targetRole else { continue }
                        accByRole[rIdx][bid, default: SlotAccumulator()].realScore += event.weight * decay
                        continue
                    }
                    let affinity = Self.spatialAffinity(
                        sourceMode: event.layoutMode,
                        sourceRole: entry.role,
                        targetMode: mode,
                        targetRole: targetRole
                    )
                    guard affinity > 0 else { continue }
                    let contrib = event.weight * decay * affinity * contextMult
                    accByRole[rIdx][bid, default: SlotAccumulator()].realScore += contrib
                    if event.layoutMode == mode && entry.role == targetRole {
                        totalRealByRole[rIdx] += event.weight * decay
                    }
                }
            }
        }

        // Cold-start priors per target role
        if !priorPresets.isEmpty {
            for (rIdx, targetRole) in targetRoles.enumerated() {
                let priorScale = 1.0 / (1.0 + totalRealByRole[rIdx] * 1.5)
                guard priorScale >= 0.08 else { continue }
                for preset in priorPresets {
                    for slotAssignment in preset.slots {
                        guard let app = slotAssignment.app,
                              !app.bundleID.isEmpty,
                              !usedBundles.contains(app.bundleID) else { continue }
                        if let allowed = availableBundleIDs, !allowed.contains(app.bundleID) { continue }
                        let rawPrior: Double
                        if preset.layoutMode == mode && slotAssignment.role == targetRole {
                            rawPrior = 0.24
                        } else if Self.spatialAffinity(
                            sourceMode: preset.layoutMode,
                            sourceRole: slotAssignment.role,
                            targetMode: mode,
                            targetRole: targetRole
                        ) >= 0.30 {
                            rawPrior = 0.10
                        } else {
                            continue
                        }
                        var acc = accByRole[rIdx][app.bundleID] ?? SlotAccumulator()
                        acc.priorScore = max(acc.priorScore, rawPrior * priorScale)
                        accByRole[rIdx][app.bundleID] = acc
                    }
                }
            }
        }

        // Build per-role top candidates (max 6 per role; <= 4 roles => exact search <= 360 states)
        var candidatesByRole: [[(bundleID: String, score: Double)]] = []
        candidatesByRole.reserveCapacity(targetRoles.count)

        for rIdx in 0..<targetRoles.count {
            var scored: [(bundleID: String, score: Double)] = []
            scored.reserveCapacity(accByRole[rIdx].count)
            for (bid, acc) in accByRole[rIdx] {
                let baseScore = max(0.0, acc.realScore) + acc.priorScore
                guard baseScore >= 0.08 else { continue }
                let isRunning = runningBundleIDs.contains(bid)
                let recScore = isRunning ? (baseScore * 1.18 + 0.05) : baseScore
                let runningBonus = isRunning ? (recScore * 0.65 + 0.40) : 0.0
                scored.append((bid, recScore + runningBonus))
            }
            scored.sort { lhs, rhs in
                if abs(lhs.score - rhs.score) > 1e-6 { return lhs.score > rhs.score }
                return lhs.bundleID < rhs.bundleID
            }
            if scored.count > 6 {
                scored.removeSubrange(6...)
            }
            // If learned candidates were sparse, allow currently running apps as lightweight fallback
            if scored.count < targetRoles.count {
                let existingIDs = Set(scored.map(\.bundleID))
                let fallbackRunning = runningBundleIDs
                    .filter { !usedBundles.contains($0) && !existingIDs.contains($0) }
                    .sorted()
                for bid in fallbackRunning {
                    if let allowed = availableBundleIDs, !allowed.contains(bid) { continue }
                    scored.append((bid, 0.05))
                    if scored.count >= 6 { break }
                }
            }
            candidatesByRole.append(scored)
        }

        // Exact maximum-weight duplicate-free matching (backtracking over <= 4 slots)
        var bestScore: Double = -1.0
        var bestFilledCount: Int = -1
        var bestAssignment: [SlotRole: String] = [:]
        var workingAssignment: [SlotRole: String] = [:]
        var chosenBundles = usedBundles

        func backtrack(_ idx: Int, _ runningScore: Double, _ filledCount: Int) {
            if idx == targetRoles.count {
                if filledCount > bestFilledCount || (filledCount == bestFilledCount && runningScore > bestScore) {
                    bestFilledCount = filledCount
                    bestScore = runningScore
                    bestAssignment = workingAssignment
                }
                return
            }

            let role = targetRoles[idx]
            let candidates = candidatesByRole[idx]
            var triedAny = false
            for cand in candidates {
                if chosenBundles.contains(cand.bundleID) { continue }
                triedAny = true
                chosenBundles.insert(cand.bundleID)
                workingAssignment[role] = cand.bundleID
                backtrack(idx + 1, runningScore + cand.score, filledCount + 1)
                workingAssignment.removeValue(forKey: role)
                chosenBundles.remove(cand.bundleID)
            }
            if !triedAny {
                backtrack(idx + 1, runningScore, filledCount)
            }
        }

        backtrack(0, 0.0, 0)

        var finalAssignments = lockedAssignments
        var changedRoles: [SlotRole] = []
        for role in targetRoles {
            if let assigned = bestAssignment[role] {
                finalAssignments[role] = assigned
                if currentMap[role] != assigned {
                    changedRoles.append(role)
                }
            }
        }

        let finalEntries = roles.compactMap { role -> HabitSlotEntry? in
            guard let bid = finalAssignments[role] else { return nil }
            return HabitSlotEntry(role: role, bundleID: bid)
        }
        let golden = goldenRatio(for: mode, slots: finalEntries, displayKey: displayKey, now: now)

        return SmartFillResult(
            assignments: finalAssignments,
            filledRoles: changedRoles,
            goldenRatio: golden,
            totalScore: max(0.0, bestScore)
        )
    }

    // MARK: - Capability C: Conditional Golden Ratio Memory

    /// Returns the time-decayed weighted mean `(horizontalRatio, verticalRatio)` from manually
    /// confirmed ratio commits for a familiar combo signature (prioritizing exact combo + display,
    /// falling back to exact combo across displays). Unadjusted default tiles are excluded.
    public func goldenRatio(
        for mode: LayoutMode,
        slots: [HabitSlotEntry],
        displayKey: String,
        now: Date = Date()
    ) -> GoldenRatioRecommendation? {
        guard mode == .quad2x2 else { return nil }
        let targetSig = Self.comboSignature(mode: mode, slots: slots)
        guard !targetSig.hasSuffix("|empty") else { return nil }

        var exactWeightSum: Double = 0
        var exactHSum: Double = 0
        var exactVSum: Double = 0
        var exactCount: Int = 0

        var crossDisplayWeightSum: Double = 0
        var crossDisplayHSum: Double = 0
        var crossDisplayVSum: Double = 0
        var crossDisplayCount: Int = 0

        for event in events {
            guard event.manualRatioAdjusted,
                  event.layoutMode == .quad2x2,
                  event.weight > 0,
                  let h = event.horizontalRatio,
                  let v = event.verticalRatio else { continue }

            let sig = Self.comboSignature(mode: event.layoutMode, slots: event.slots)
            guard sig == targetSig else { continue }

            let age = max(0.0, now.timeIntervalSince(event.timestamp))
            let w = event.weight * Self.decayFactor(ageSeconds: age)
            guard w > 1e-4 else { continue }

            crossDisplayWeightSum += w
            crossDisplayHSum += h * w
            crossDisplayVSum += v * w
            crossDisplayCount += 1

            if !displayKey.isEmpty && event.displayKey == displayKey {
                exactWeightSum += w
                exactHSum += h * w
                exactVSum += v * w
                exactCount += 1
            }
        }

        if exactWeightSum >= 0.30, exactCount > 0 {
            return GoldenRatioRecommendation(
                horizontalRatio: exactHSum / exactWeightSum,
                verticalRatio: exactVSum / exactWeightSum,
                sampleCount: exactCount,
                totalWeight: exactWeightSum
            )
        }

        if crossDisplayWeightSum >= 0.30, crossDisplayCount > 0 {
            return GoldenRatioRecommendation(
                horizontalRatio: crossDisplayHSum / crossDisplayWeightSum,
                verticalRatio: crossDisplayVSum / crossDisplayWeightSum,
                sampleCount: crossDisplayCount,
                totalWeight: crossDisplayWeightSum
            )
        }

        return nil
    }

    /// Number of distinct `(comboSignature, displayKey)` combinations with memorized golden ratios.
    public func goldenRatioComboCount(now: Date = Date()) -> Int {
        var weightsByKey: [String: Double] = [:]
        for event in events {
            guard event.manualRatioAdjusted,
                  event.layoutMode == .quad2x2,
                  event.weight > 0,
                  event.horizontalRatio != nil,
                  event.verticalRatio != nil else { continue }
            let sig = Self.comboSignature(mode: event.layoutMode, slots: event.slots)
            guard !sig.hasSuffix("|empty") else { continue }
            let key = "\(sig)#\(event.displayKey)"
            let w = event.weight * Self.decayFactor(ageSeconds: max(0.0, now.timeIntervalSince(event.timestamp)))
            weightsByKey[key, default: 0] += w
        }
        return weightsByKey.values.filter { $0 >= 0.15 }.count
    }

    // MARK: - Capability B: Context "✨ 猜你想要" Full-Layout Recommendation

    private struct LayoutCandidateAccumulator {
        let layoutMode: LayoutMode
        let slots: [HabitSlotEntry]
        var baseHabitWeight: Double = 0
        var displaySupport: Double = 0
        var timeSupport: Double = 0
        var bothSupport: Double = 0
        var lastPositiveTime: Date?
        var lastRejectionTime: Date?
        var isPriorOnly: Bool = true
        // Single-pass golden ratio accumulators (avoids O(candidates * events) rescans)
        var exactRatioWeightSum: Double = 0
        var exactRatioHSum: Double = 0
        var exactRatioVSum: Double = 0
        var exactRatioCount: Int = 0
        var crossRatioWeightSum: Double = 0
        var crossRatioHSum: Double = 0
        var crossRatioVSum: Double = 0
        var crossRatioCount: Int = 0

        func resolvedGoldenRatio() -> GoldenRatioRecommendation? {
            guard layoutMode == .quad2x2 else { return nil }
            if exactRatioWeightSum >= 0.30, exactRatioCount > 0 {
                return GoldenRatioRecommendation(
                    horizontalRatio: exactRatioHSum / exactRatioWeightSum,
                    verticalRatio: exactRatioVSum / exactRatioWeightSum,
                    sampleCount: exactRatioCount,
                    totalWeight: exactRatioWeightSum
                )
            }
            if crossRatioWeightSum >= 0.30, crossRatioCount > 0 {
                return GoldenRatioRecommendation(
                    horizontalRatio: crossRatioHSum / crossRatioWeightSum,
                    verticalRatio: crossRatioVSum / crossRatioWeightSum,
                    sampleCount: crossRatioCount,
                    totalWeight: crossRatioWeightSum
                )
            }
            return nil
        }
    }

    /// Recommends the single highest-confidence full layout combo for the current context
    /// (running apps weighted Jaccard + display match + time bucket + 14-day exponential decay).
    ///
    /// Restraint rule: returns `nil` when confidence is below threshold, when recently dismissed,
    /// or when the best layout has no substantial binding/ratio difference from `currentPreset`.
    public func recommendLayout(
        runningBundleIDs: Set<String>,
        displayKey: String,
        displayName: String? = nil,
        timeBucket: TimeBucket,
        currentPreset: TilePreset,
        priorPresets: [TilePreset] = [],
        now: Date = Date()
    ) -> LayoutRecommendation? {
        var candidates: [String: LayoutCandidateAccumulator] = [:]
        candidates.reserveCapacity(24)

        var knownTiledApps = Set<String>()
        knownTiledApps.reserveCapacity(32)

        for preset in priorPresets {
            for slot in preset.slots {
                if let bid = slot.app?.bundleID, !bid.isEmpty {
                    knownTiledApps.insert(bid)
                }
            }
        }
        for slot in currentPreset.slots {
            if let bid = slot.app?.bundleID, !bid.isEmpty {
                knownTiledApps.insert(bid)
            }
        }

        // 1. Aggregate full-layout snapshots from history
        for event in events {
            for entry in event.slots {
                knownTiledApps.insert(entry.bundleID)
            }
            // Only multi-slot layout snapshots contribute as whole-layout candidates
            guard event.slots.count >= 2 else { continue }
            guard event.kind == .activeTile
                || event.kind == .recommendationAccepted
                || event.kind == .recommendationRejected
                || event.kind == .ratioCommit else {
                continue
            }

            let canonical = Self.canonicalSlots(event.slots, for: event.layoutMode)
            guard canonical.count >= 2 else { continue }
            let sig = Self.comboSignature(mode: event.layoutMode, slots: canonical)

            let age = max(0.0, now.timeIntervalSince(event.timestamp))
            let decay = Self.decayFactor(ageSeconds: age)
            let displayMatches = !displayKey.isEmpty && event.displayKey == displayKey
            let timeMatches = event.timeBucket == timeBucket

            var acc = candidates[sig] ?? LayoutCandidateAccumulator(
                layoutMode: event.layoutMode,
                slots: canonical
            )
            acc.isPriorOnly = false

            if event.kind == .recommendationRejected || event.weight < 0 {
                acc.baseHabitWeight += event.weight * decay
                if acc.lastRejectionTime == nil || event.timestamp > acc.lastRejectionTime! {
                    acc.lastRejectionTime = event.timestamp
                }
            } else {
                // ratioCommit is a moderate reinforcement of the combo; activeTile/accepted are primary
                let kindFactor: Double = (event.kind == .ratioCommit) ? 0.35 : 1.0
                let contrib = event.weight * decay * kindFactor
                acc.baseHabitWeight += contrib
                if displayMatches { acc.displaySupport += contrib }
                if timeMatches { acc.timeSupport += contrib }
                if displayMatches && timeMatches { acc.bothSupport += contrib }
                if acc.lastPositiveTime == nil || event.timestamp > acc.lastPositiveTime! {
                    acc.lastPositiveTime = event.timestamp
                }
                if event.manualRatioAdjusted,
                   event.layoutMode == .quad2x2,
                   let h = event.horizontalRatio,
                   let v = event.verticalRatio {
                    let ratioW = event.weight * decay
                    if ratioW > 1e-4 {
                        acc.crossRatioWeightSum += ratioW
                        acc.crossRatioHSum += h * ratioW
                        acc.crossRatioVSum += v * ratioW
                        acc.crossRatioCount += 1
                        if displayMatches {
                            acc.exactRatioWeightSum += ratioW
                            acc.exactRatioHSum += h * ratioW
                            acc.exactRatioVSum += v * ratioW
                            acc.exactRatioCount += 1
                        }
                    }
                }
            }

            candidates[sig] = acc
        }

        // 2. Seed cold-start priors from saved presets when no real history exists for that signature
        for preset in priorPresets {
            let entries = Self.slotEntries(from: preset.slots)
            let canonical = Self.canonicalSlots(entries, for: preset.layoutMode)
            guard canonical.count >= 2 else { continue }
            let sig = Self.comboSignature(mode: preset.layoutMode, slots: canonical)
            if candidates[sig] == nil {
                var acc = LayoutCandidateAccumulator(
                    layoutMode: preset.layoutMode,
                    slots: canonical
                )
                acc.baseHabitWeight = 0.25
                acc.isPriorOnly = true
                candidates[sig] = acc
            }
        }

        let currentSig = Self.comboSignature(for: currentPreset)
        let relevantRunning = runningBundleIDs.intersection(knownTiledApps)

        // Pre-index saved presets by signature so UI can match an existing preset cleanly
        var presetIDBySig: [String: UUID] = [:]
        for preset in priorPresets {
            let sig = Self.comboSignature(for: preset)
            if presetIDBySig[sig] == nil {
                presetIDBySig[sig] = preset.id
            }
        }

        struct ScoredCandidate {
            let sig: String
            let acc: LayoutCandidateAccumulator
            let score: Double
            let confidence: Double
            let matchedRunningCount: Int
            let goldenRatio: GoldenRatioRecommendation?
            let differsFromCurrent: Bool
            let isRatioOnlyDiff: Bool
        }

        var scoredList: [ScoredCandidate] = []
        scoredList.reserveCapacity(candidates.count)

        for (sig, acc) in candidates {
            guard acc.baseHabitWeight > 0.15 else { continue }

            // Suppress recently rejected layouts unless reinforced more recently
            if let rejTime = acc.lastRejectionTime {
                let newerPositive = acc.lastPositiveTime.map { $0 > rejTime } ?? false
                if !newerPositive && now.timeIntervalSince(rejTime) < Self.rejectionCooldownSeconds {
                    continue
                }
            }

            let candidateBundles = Set(acc.slots.map(\.bundleID))
            let matchedRunning = candidateBundles.intersection(runningBundleIDs)
            let matchedCount = matchedRunning.count

            // Weighted Jaccard similarity focused on tiling-relevant apps (ignores OS background noise)
            let weightedJaccard: Double
            if runningBundleIDs.isEmpty {
                weightedJaccard = 0.50
            } else {
                let intersectionWeight = Double(matchedCount)
                let missingFromRunning = Double(candidateBundles.count - matchedCount)
                let extraTiledRunning = Double(relevantRunning.subtracting(candidateBundles).count)
                let unionWeight = intersectionWeight + missingFromRunning + 0.5 * extraTiledRunning
                weightedJaccard = unionWeight > 0 ? (intersectionWeight / unionWeight) : 0.0
            }

            let displayRatio = min(1.0, acc.displaySupport / max(acc.baseHabitWeight, 1e-6))
            let timeRatio = min(1.0, acc.timeSupport / max(acc.baseHabitWeight, 1e-6))
            let displayBoost = (!displayKey.isEmpty && acc.displaySupport > 0) ? (1.0 + 0.50 * displayRatio) : 1.0
            let timeBoost = (acc.timeSupport > 0) ? (1.0 + 0.35 * timeRatio) : 1.0
            let runningFactor = runningBundleIDs.isEmpty ? 0.65 : (0.15 + 0.85 * weightedJaccard)

            // Sublinear frequency scaling (log1p) prevents an old high-count layout with 0 running apps
            // from overpowering a genuinely active contextual layout with 4/4 running apps.
            let score = log1p(acc.baseHabitWeight) * runningFactor * displayBoost * timeBoost

            let habitStrength = min(1.0, acc.baseHabitWeight / (acc.baseHabitWeight + 1.4))
            let contextBonus = (acc.displaySupport > 0.30 ? 0.10 : 0.0) + (acc.timeSupport > 0.30 ? 0.08 : 0.0)
            var confidence = min(0.99, max(0.0, 0.50 * habitStrength + 0.40 * weightedJaccard + contextBonus))

            let golden = acc.resolvedGoldenRatio()
            let sameBinding = (sig == currentSig)
            let meaningfulRatioDiff: Bool = {
                guard let golden, acc.layoutMode == .quad2x2 else { return false }
                return abs(golden.horizontalRatio - currentPreset.split.horizontalRatio) >= Self.meaningfulRatioDelta
                    || abs(golden.verticalRatio - currentPreset.split.verticalRatio) >= Self.meaningfulRatioDelta
            }()
            if sameBinding && meaningfulRatioDiff, let golden, golden.totalWeight >= 0.45 {
                confidence = max(confidence, min(0.95, 0.60 + 0.25 * min(1.0, golden.totalWeight / 2.0)))
            }
            let differsFromCurrent = !sameBinding || meaningfulRatioDiff

            scoredList.append(
                ScoredCandidate(
                    sig: sig,
                    acc: acc,
                    score: score,
                    confidence: confidence,
                    matchedRunningCount: matchedCount,
                    goldenRatio: golden,
                    differsFromCurrent: differsFromCurrent,
                    isRatioOnlyDiff: sameBinding && meaningfulRatioDiff
                )
            )
        }

        guard !scoredList.isEmpty else { return nil }

        scoredList.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 {
                return lhs.score > rhs.score
            }
            if abs(lhs.confidence - rhs.confidence) > 1e-6 {
                return lhs.confidence > rhs.confidence
            }
            return lhs.sig < rhs.sig
        }

        // Restraint: if the #1 best layout for the current context IS already the active preset
        // with no meaningful ratio difference, do NOT nag the user with a weaker #2 runner-up.
        guard let top = scoredList.first else { return nil }
        guard top.differsFromCurrent else { return nil }
        guard top.confidence >= Self.layoutConfidenceThreshold else { return nil }
        // Cold-start prior alone stays quiet unless every app in the prior preset is actively running
        if top.acc.isPriorOnly && top.matchedRunningCount < top.acc.slots.count {
            return nil
        }

        let cleanDisplayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reason: String
        if top.isRatioOnlyDiff {
            reason = "记忆的黄金比例"
        } else if top.acc.bothSupport > 0.40 && !cleanDisplayName.isEmpty {
            reason = "常在 \(cleanDisplayName) \(timeBucket.displayName)使用"
        } else if top.matchedRunningCount >= 2 && top.matchedRunningCount == top.acc.slots.count {
            reason = "匹配当前已开的 \(top.matchedRunningCount) 个应用"
        } else if top.acc.displaySupport > 0.40 && !cleanDisplayName.isEmpty {
            reason = "常在 \(cleanDisplayName) 使用"
        } else if top.acc.timeSupport > 0.40 {
            reason = "常在\(timeBucket.displayName)使用"
        } else if top.matchedRunningCount >= 2 {
            reason = "匹配 \(top.matchedRunningCount) 个已开应用"
        } else {
            reason = "近期高频布局"
        }

        return LayoutRecommendation(
            signature: top.sig,
            layoutMode: top.acc.layoutMode,
            slots: top.acc.slots,
            goldenRatio: top.goldenRatio,
            confidence: top.confidence,
            score: top.score,
            matchedRunningCount: top.matchedRunningCount,
            reason: reason,
            matchingPresetID: presetIDBySig[top.sig]
        )
    }

    // MARK: - Passive Window Geometry Classifier (Pure & Unit-Testable)

    /// Classifies an observed AX window frame within a display's AX visible rect into a tiled
    /// `(LayoutMode, SlotRole)` if it clearly resembles a tiled quadrant or column strip.
    /// Rejects full-screen/maximized windows, tiny floating popups, and unaligned center windows.
    public static func classifyWindowSlot(
        windowFrame: CGRect,
        in screenVisibleRect: CGRect
    ) -> (mode: LayoutMode, role: SlotRole)? {
        guard screenVisibleRect.width > 100, screenVisibleRect.height > 100 else { return nil }
        guard windowFrame.width >= 280, windowFrame.height >= 220 else { return nil }

        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        guard screenVisibleRect.contains(center) else { return nil }

        let wRatio = Double(windowFrame.width / screenVisibleRect.width)
        let hRatio = Double(windowFrame.height / screenVisibleRect.height)
        let areaRatio = wRatio * hRatio

        // Reject tiny floating windows and full-screen / nearly-maximized windows
        guard areaRatio >= 0.08, areaRatio <= 0.78 else { return nil }
        guard !(wRatio > 0.85 && hRatio > 0.85) else { return nil }

        let relX = Double((center.x - screenVisibleRect.minX) / screenVisibleRect.width)
        let relY = Double((center.y - screenVisibleRect.minY) / screenVisibleRect.height)

        // 2x2 Quadrant check
        if wRatio >= 0.22 && wRatio <= 0.78 && hRatio >= 0.22 && hRatio <= 0.78 {
            // Require clear quadrant affinity rather than a centered floating dialog
            let offsetX = abs(relX - 0.5)
            let offsetY = abs(relY - 0.5)
            guard offsetX >= 0.12 && offsetY >= 0.12 else { return nil }

            let role: SlotRole
            if relX < 0.5 && relY < 0.5 {
                role = .topLeft
            } else if relX >= 0.5 && relY < 0.5 {
                role = .topRight
            } else if relX < 0.5 && relY >= 0.5 {
                role = .bottomLeft
            } else {
                role = .bottomRight
            }
            return (.quad2x2, role)
        }

        // Tall column strip check (3-column or 2-column)
        if hRatio >= 0.78 {
            if wRatio >= 0.24 && wRatio <= 0.42 {
                let role: SlotRole
                if relX < 1.0 / 3.0 {
                    role = .left
                } else if relX < 2.0 / 3.0 {
                    role = .center
                } else {
                    role = .right
                }
                return (.threeColumns, role)
            }
            if wRatio > 0.42 && wRatio <= 0.62 {
                let role: SlotRole = relX < 0.5 ? .left : .right
                return (.twoColumns, role)
            }
        }

        return nil
    }
}
