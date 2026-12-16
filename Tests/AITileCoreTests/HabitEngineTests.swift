import CoreGraphics
import Foundation
import Testing
@testable import AITileCore

@Suite("v2.1 Local Habit Learning & Smart Recommendation Engine")
struct HabitEngineTests {
    private let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private func makeDate(year: Int = 2026, month: Int = 12, day: Int = 16, hour: Int, minute: Int = 0) -> Date {
        let comps = DateComponents(
            calendar: utcCalendar,
            timeZone: TimeZone(secondsFromGMT: 0),
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return comps.date!
    }

    @Test("TimeBucket maps morning, afternoon, evening, and lateNight hours accurately")
    func timeBucketMapping() {
        #expect(TimeBucket.from(date: makeDate(hour: 6), calendar: utcCalendar) == .morning)
        #expect(TimeBucket.from(date: makeDate(hour: 11), calendar: utcCalendar) == .morning)
        #expect(TimeBucket.from(date: makeDate(hour: 12), calendar: utcCalendar) == .afternoon)
        #expect(TimeBucket.from(date: makeDate(hour: 17), calendar: utcCalendar) == .afternoon)
        #expect(TimeBucket.from(date: makeDate(hour: 18), calendar: utcCalendar) == .evening)
        #expect(TimeBucket.from(date: makeDate(hour: 22), calendar: utcCalendar) == .evening)
        #expect(TimeBucket.from(date: makeDate(hour: 23), calendar: utcCalendar) == .lateNight)
        #expect(TimeBucket.from(date: makeDate(hour: 2), calendar: utcCalendar) == .lateNight)
        #expect(TimeBucket.from(date: makeDate(hour: 5), calendar: utcCalendar) == .lateNight)
    }

    @Test("14-day exponential decay weights recent actions higher and rolling 500 cap evicts oldest low-weight events")
    func timeDecayAndRollingEviction() {
        #expect(abs(HabitEngine.decayFactor(ageSeconds: 0) - 1.0) < 1e-9)
        #expect(abs(HabitEngine.decayFactor(ageSeconds: 14.0 * 86_400.0) - 0.5) < 1e-9)
        #expect(abs(HabitEngine.decayFactor(ageSeconds: 28.0 * 86_400.0) - 0.25) < 1e-9)

        let now = makeDate(hour: 20)
        var engine = HabitEngine()
        // Old app used 30 days ago (decay ~0.226)
        engine.recordSlotAssign(
            mode: .quad2x2,
            role: .topLeft,
            bundleID: "com.old.app",
            displayKey: "DISP-A",
            at: now.addingTimeInterval(-30.0 * 86_400.0),
            calendar: utcCalendar,
            weight: 1.0
        )
        // Fresh app used 1 hour ago (decay ~0.998)
        engine.recordSlotAssign(
            mode: .quad2x2,
            role: .topLeft,
            bundleID: "com.fresh.app",
            displayKey: "DISP-A",
            at: now.addingTimeInterval(-3600.0),
            calendar: utcCalendar,
            weight: 1.0
        )

        let recs = engine.recommendAppsForSlot(
            mode: .quad2x2,
            slot: .topLeft,
            displayKey: "DISP-A",
            timeBucket: .evening,
            runningBundleIDs: [],
            now: now
        )
        #expect(recs.first?.bundleID == "com.fresh.app")
        #expect(recs.count == 2)
        #expect(recs[0].score > recs[1].score * 3.0)

        // Rolling 500-event cap: insert 540 events (old low-weight first, fresh high-weight last)
        var capped = HabitEngine()
        for i in 0..<540 {
            let ageDays = Double(540 - i) * 0.2
            let ts = now.addingTimeInterval(-ageDays * 86_400.0)
            let isOldNoise = i < 40
            capped.recordEvent(
                HabitEvent(
                    kind: isOldNoise ? .passiveObservation : .activeTile,
                    timestamp: ts,
                    weight: isOldNoise ? 0.25 : 1.0,
                    layoutMode: .quad2x2,
                    slots: [HabitSlotEntry(role: .topLeft, bundleID: isOldNoise ? "com.noise.\(i)" : "com.kept.\(i)")],
                    displayKey: "DISP-A",
                    timeBucket: .evening
                ),
                now: now
            )
        }
        #expect(capped.sampleCount == HabitEngine.maxEventCount)
        #expect(!capped.events.contains { $0.slots.first?.bundleID.hasPrefix("com.noise.") == true })
        #expect(capped.events.contains { $0.slots.first?.bundleID == "com.kept.539" })
    }

    @Test("Cold-start prior suggests preset apps initially and converges immediately once user acts")
    func coldStartPriorAndFastConvergence() {
        let now = makeDate(hour: 19)
        var engine = HabitEngine()

        // Cold start: no user samples yet, topLeft empty -> recommends Douyin from defaultQuadPreset prior
        let coldSlotRecs = engine.recommendAppsForSlot(
            mode: .quad2x2,
            slot: .topLeft,
            displayKey: "DISP-A",
            timeBucket: .evening,
            runningBundleIDs: [AppBinding.douyin.bundleID, "com.apple.Safari"],
            excludingBundleIDs: [AppBinding.codex.bundleID, AppBinding.antigravity.bundleID, AppBinding.orca.bundleID],
            priorPresets: TilePreset.builtInDefaults,
            now: now
        )
        #expect(coldSlotRecs.first?.bundleID == AppBinding.douyin.bundleID)
        #expect(coldSlotRecs.first?.reason == "预设常用")

        // Cold start restraint: no nagging layout recommendation on 0 user samples
        let coldLayout = engine.recommendLayout(
            runningBundleIDs: [AppBinding.codex.bundleID, AppBinding.antigravity.bundleID],
            displayKey: "DISP-A",
            displayName: "27G7S-PRO+",
            timeBucket: .evening,
            currentPreset: TilePreset.defaultQuadPreset,
            priorPresets: TilePreset.builtInDefaults,
            now: now
        )
        #expect(coldLayout == nil)

        // Single user assignment of Safari to topLeft immediately beats cold-start prior
        engine.recordSlotAssign(
            mode: .quad2x2,
            role: .topLeft,
            bundleID: "com.apple.Safari",
            displayKey: "DISP-A",
            at: now,
            calendar: utcCalendar
        )
        let afterUserAction = engine.recommendAppsForSlot(
            mode: .quad2x2,
            slot: .topLeft,
            displayKey: "DISP-A",
            timeBucket: .evening,
            runningBundleIDs: [AppBinding.douyin.bundleID, "com.apple.Safari"],
            excludingBundleIDs: [AppBinding.codex.bundleID, AppBinding.antigravity.bundleID, AppBinding.orca.bundleID],
            priorPresets: TilePreset.builtInDefaults,
            now: now
        )
        #expect(afterUserAction.first?.bundleID == "com.apple.Safari")
    }

    @Test("Per-slot Top-3 recommendation excludes occupied slots and applies context & running boosts")
    func perSlotTop3AndDeduplication() {
        let now = makeDate(hour: 20)
        var engine = HabitEngine()

        // 5 candidates for topLeft; one of them (com.occupied.app) is currently occupying topRight
        let candidates: [(String, Double, String, Int)] = [
            ("com.occupied.app", 3.0, "DISP-A", 20),
            ("com.alpha.app", 1.2, "DISP-A", 20), // matches display + evening + running
            ("com.beta.app", 1.2, "DISP-B", 9),   // different display + morning + not running
            ("com.gamma.app", 0.9, "DISP-A", 20),
            ("com.delta.app", 0.4, "DISP-A", 20),
        ]
        for (bid, w, disp, hour) in candidates {
            engine.recordSlotAssign(
                mode: .quad2x2,
                role: .topLeft,
                bundleID: bid,
                displayKey: disp,
                at: makeDate(hour: hour),
                calendar: utcCalendar,
                weight: w
            )
        }

        let recs = engine.recommendAppsForSlot(
            mode: .quad2x2,
            slot: .topLeft,
            displayKey: "DISP-A",
            timeBucket: .evening,
            runningBundleIDs: ["com.alpha.app", "com.gamma.app"],
            excludingBundleIDs: ["com.occupied.app"],
            limit: 3,
            now: now
        )

        #expect(recs.count == 3)
        #expect(!recs.contains { $0.bundleID == "com.occupied.app" })
        #expect(recs[0].bundleID == "com.alpha.app")
        #expect(recs[1].bundleID == "com.gamma.app")
        #expect(recs.allSatisfy { !$0.reason.isEmpty })
    }

    @Test("Smart Fill computes duplicate-free maximum-weight assignment for empty and full layouts")
    func smartFillOptimalDuplicateFreeMatching() {
        let now = makeDate(hour: 20)
        var engine = HabitEngine()

        // Intentionally construct a contention case where greedy fails:
        // - topLeft prefers AppA (weight 2.0) slightly over AppB (weight 1.9)
        // - topRight ONLY strongly prefers AppA (weight 2.5) and has no affinity for AppB
        // Optimal matching must give AppB -> topLeft and AppA -> topRight (total ~4.4 > greedy 2.0)!
        engine.recordSlotAssign(mode: .quad2x2, role: .topLeft, bundleID: "com.app.A", displayKey: "D1", at: now, calendar: utcCalendar, weight: 2.0)
        engine.recordSlotAssign(mode: .quad2x2, role: .topLeft, bundleID: "com.app.B", displayKey: "D1", at: now, calendar: utcCalendar, weight: 1.9)
        engine.recordSlotAssign(mode: .quad2x2, role: .topRight, bundleID: "com.app.A", displayKey: "D1", at: now, calendar: utcCalendar, weight: 2.5)
        engine.recordSlotAssign(mode: .quad2x2, role: .bottomLeft, bundleID: "com.app.C", displayKey: "D1", at: now, calendar: utcCalendar, weight: 2.0)
        engine.recordSlotAssign(mode: .quad2x2, role: .bottomRight, bundleID: "com.app.D", displayKey: "D1", at: now, calendar: utcCalendar, weight: 2.0)

        // All empty slots
        let emptySlots = LayoutMode.quad2x2.orderedRoles.map { SlotAssignment(role: $0, app: nil) }
        let fullFill = engine.smartFillSlots(
            mode: .quad2x2,
            currentSlots: emptySlots,
            runningBundleIDs: ["com.app.A", "com.app.B", "com.app.C", "com.app.D"],
            displayKey: "D1",
            timeBucket: .evening,
            fillEmptyOnly: true,
            now: now
        )
        #expect(fullFill.assignments.count == 4)
        #expect(Set(fullFill.assignments.values).count == 4) // strictly zero duplicates
        #expect(fullFill.assignments[.topLeft] == "com.app.B")
        #expect(fullFill.assignments[.topRight] == "com.app.A")
        #expect(fullFill.assignments[.bottomLeft] == "com.app.C")
        #expect(fullFill.assignments[.bottomRight] == "com.app.D")

        // Partial empty: lock bottomRight to com.app.A, fill remaining empty slots without duplicating com.app.A
        let partialSlots: [SlotAssignment] = [
            SlotAssignment(role: .topLeft, app: nil),
            SlotAssignment(role: .topRight, app: nil),
            SlotAssignment(role: .bottomLeft, app: AppBinding(label: "C", bundleID: "com.app.C", fallbackPath: "")),
            SlotAssignment(role: .bottomRight, app: AppBinding(label: "A", bundleID: "com.app.A", fallbackPath: "")),
        ]
        let partialFill = engine.smartFillSlots(
            mode: .quad2x2,
            currentSlots: partialSlots,
            runningBundleIDs: ["com.app.A", "com.app.B", "com.app.C", "com.app.D"],
            displayKey: "D1",
            timeBucket: .evening,
            fillEmptyOnly: true,
            now: now
        )
        #expect(partialFill.assignments[.bottomLeft] == "com.app.C")
        #expect(partialFill.assignments[.bottomRight] == "com.app.A")
        #expect(Set(partialFill.assignments.values).count == 4)
        #expect(partialFill.filledRoles.count == 2)
    }

    @Test("Context-aware layout recommendation adapts to running apps, display, and timeBucket while staying restrained")
    func contextualLayoutRecommendationAndRestraint() {
        let eveningNow = makeDate(hour: 20)
        let morningNow = makeDate(hour: 9)
        var engine = HabitEngine()

        let eveningCombo: [HabitSlotEntry] = [
            HabitSlotEntry(role: .topLeft, bundleID: "com.apple.Safari"),
            HabitSlotEntry(role: .topRight, bundleID: AppBinding.codex.bundleID),
            HabitSlotEntry(role: .bottomLeft, bundleID: AppBinding.antigravity.bundleID),
            HabitSlotEntry(role: .bottomRight, bundleID: AppBinding.orca.bundleID),
        ]
        let morningCombo: [HabitSlotEntry] = [
            HabitSlotEntry(role: .left, bundleID: AppBinding.codex.bundleID),
            HabitSlotEntry(role: .center, bundleID: AppBinding.gemini.bundleID),
            HabitSlotEntry(role: .right, bundleID: AppBinding.antigravity.bundleID),
        ]

        // Evening habit on 27G7S-PRO+ with custom golden ratio
        for d in 0..<3 {
            let ts = eveningNow.addingTimeInterval(-Double(d) * 86_400.0)
            engine.recordActiveTile(mode: .quad2x2, slots: eveningCombo, displayKey: "UUID-27", split: .balanced, at: ts, calendar: utcCalendar)
        }
        engine.recordRatioCommit(mode: .quad2x2, slots: eveningCombo, displayKey: "UUID-27", horizontalRatio: 0.38, verticalRatio: 0.61, at: eveningNow, calendar: utcCalendar)

        // Morning habit on Built-in display
        for d in 0..<3 {
            let ts = morningNow.addingTimeInterval(-Double(d) * 86_400.0)
            engine.recordActiveTile(mode: .threeColumns, slots: morningCombo, displayKey: "UUID-14", split: .balanced, at: ts, calendar: utcCalendar)
        }

        // Background OS noise apps shouldn't ruin weighted Jaccard similarity
        let macNoise = Set((0..<15).map { "com.apple.daemon.\($0)" })

        // Evening on 27G7S-PRO+ while currently on defaultQuadPreset (Douyin in topLeft instead of Safari)
        let eveningRunning = macNoise.union(["com.apple.Safari", AppBinding.codex.bundleID, AppBinding.antigravity.bundleID, AppBinding.orca.bundleID])
        let recEvening = engine.recommendLayout(
            runningBundleIDs: eveningRunning,
            displayKey: "UUID-27",
            displayName: "27G7S-PRO+",
            timeBucket: .evening,
            currentPreset: TilePreset.defaultQuadPreset,
            priorPresets: TilePreset.builtInDefaults,
            now: eveningNow
        )
        #expect(recEvening != nil)
        #expect(recEvening?.layoutMode == .quad2x2)
        #expect(recEvening?.slots.first(where: { $0.role == .topLeft })?.bundleID == "com.apple.Safari")
        #expect(recEvening?.reason.contains("27G7S-PRO+") == true)
        #expect(recEvening?.reason.contains("晚间") == true)
        #expect(recEvening?.goldenRatio?.formattedSummary == "38%:62% · 61%:39%")

        // Morning on 14" Retina with Trio apps running -> recommends Trio
        let morningRunning = macNoise.union([AppBinding.codex.bundleID, AppBinding.gemini.bundleID, AppBinding.antigravity.bundleID])
        let recMorning = engine.recommendLayout(
            runningBundleIDs: morningRunning,
            displayKey: "UUID-14",
            displayName: "Built-in Retina",
            timeBucket: .morning,
            currentPreset: TilePreset.defaultQuadPreset,
            priorPresets: TilePreset.builtInDefaults,
            now: morningNow
        )
        #expect(recMorning?.layoutMode == .threeColumns)
        #expect(recMorning?.matchingPresetID == TilePreset.classicTrioID)

        // Restraint: once user IS on the exact evening combo with its golden ratio, recommendation disappears
        let alreadyAppliedPreset = TilePreset(
            name: "已应用",
            layoutMode: .quad2x2,
            split: SplitConfiguration(horizontalRatio: 0.38, verticalRatio: 0.61),
            slots: [
                SlotAssignment(role: .topLeft, app: AppBinding(label: "Safari", bundleID: "com.apple.Safari", fallbackPath: "")),
                SlotAssignment(role: .topRight, app: .codex),
                SlotAssignment(role: .bottomLeft, app: .antigravity),
                SlotAssignment(role: .bottomRight, app: .orca),
            ]
        )
        let redundant = engine.recommendLayout(
            runningBundleIDs: eveningRunning,
            displayKey: "UUID-27",
            displayName: "27G7S-PRO+",
            timeBucket: .evening,
            currentPreset: alreadyAppliedPreset,
            priorPresets: TilePreset.builtInDefaults,
            now: eveningNow
        )
        #expect(redundant == nil)
    }

    @Test("Conditional golden ratio ignores unadjusted default tiles, weights recent commits, and detects ratio-only upgrades")
    func conditionalGoldenRatioMemory() {
        let now = makeDate(hour: 21)
        var engine = HabitEngine()
        let slots = HabitEngine.slotEntries(from: TilePreset.defaultQuadPreset.slots)

        // Many unadjusted default 50%:50% tiles must NOT create a fake golden ratio or dilute manual commits
        for i in 0..<5 {
            engine.recordActiveTile(
                mode: .quad2x2,
                slots: slots,
                displayKey: "DISP-27",
                split: .balanced,
                at: now.addingTimeInterval(-Double(i) * 3600.0),
                calendar: utcCalendar
            )
        }
        #expect(engine.goldenRatio(for: .quad2x2, slots: slots, displayKey: "DISP-27", now: now) == nil)
        #expect(engine.goldenRatioComboCount(now: now) == 0)

        // Old manual ratio 14 days ago (0.60, 0.40, decay 0.5) + fresh manual ratio today (0.40, 0.60, decay 1.0)
        // Weighted mean: h = (0.6*0.5 + 0.4*1.0)/1.5 = 0.4667, v = (0.4*0.5 + 0.6*1.0)/1.5 = 0.5333
        engine.recordRatioCommit(
            mode: .quad2x2,
            slots: slots,
            displayKey: "DISP-27",
            horizontalRatio: 0.60,
            verticalRatio: 0.40,
            at: now.addingTimeInterval(-14.0 * 86_400.0),
            calendar: utcCalendar
        )
        engine.recordRatioCommit(
            mode: .quad2x2,
            slots: slots,
            displayKey: "DISP-27",
            horizontalRatio: 0.40,
            verticalRatio: 0.60,
            at: now,
            calendar: utcCalendar
        )

        let golden = try! #require(engine.goldenRatio(for: .quad2x2, slots: slots, displayKey: "DISP-27", now: now))
        #expect(abs(golden.horizontalRatio - (0.7 / 1.5)) < 1e-4)
        #expect(abs(golden.verticalRatio - (0.8 / 1.5)) < 1e-4)
        #expect(golden.sampleCount == 2)
        #expect(engine.goldenRatioComboCount(now: now) == 1)

        // When currentPreset is at 50:50 with same slots but memorized golden ratio differs >= 3%, recommend applying it
        let ratioUpgrade = engine.recommendLayout(
            runningBundleIDs: Set(slots.map(\.bundleID)),
            displayKey: "DISP-27",
            displayName: "27G7S-PRO+",
            timeBucket: .evening,
            currentPreset: TilePreset.defaultQuadPreset, // 50%:50%
            priorPresets: TilePreset.builtInDefaults,
            now: now
        )
        #expect(ratioUpgrade != nil)
        #expect(ratioUpgrade?.reason == "记忆的黄金比例")
        #expect(ratioUpgrade?.goldenRatio != nil)
    }

    @Test("Positive and negative feedback adjusts layout and per-slot weights cleanly")
    func positiveAndNegativeFeedbackLoop() {
        let now = makeDate(hour: 20)
        var engine = HabitEngine()
        let recSlots: [HabitSlotEntry] = [
            HabitSlotEntry(role: .topLeft, bundleID: "com.apple.Safari"),
            HabitSlotEntry(role: .topRight, bundleID: AppBinding.codex.bundleID),
            HabitSlotEntry(role: .bottomLeft, bundleID: AppBinding.antigravity.bundleID),
            HabitSlotEntry(role: .bottomRight, bundleID: AppBinding.orca.bundleID),
        ]

        // Establish Safari quad recommendation
        engine.recordActiveTile(mode: .quad2x2, slots: recSlots, displayKey: "D1", split: .balanced, at: now.addingTimeInterval(-600), calendar: utcCalendar)
        engine.recordActiveTile(mode: .quad2x2, slots: recSlots, displayKey: "D1", split: .balanced, at: now.addingTimeInterval(-300), calendar: utcCalendar)

        let running: Set<String> = ["com.apple.Safari", AppBinding.codex.bundleID, AppBinding.antigravity.bundleID, AppBinding.orca.bundleID]
        let beforeDismiss = try! #require(engine.recommendLayout(
            runningBundleIDs: running,
            displayKey: "D1",
            timeBucket: .evening,
            currentPreset: TilePreset.defaultQuadPreset,
            priorPresets: TilePreset.builtInDefaults,
            now: now
        ))

        // Dismiss -> immediately suppressed during cooldown
        engine.recordRecommendationRejected(
            mode: beforeDismiss.layoutMode,
            slots: beforeDismiss.slots,
            displayKey: "D1",
            at: now,
            calendar: utcCalendar
        )
        let afterDismiss = engine.recommendLayout(
            runningBundleIDs: running,
            displayKey: "D1",
            timeBucket: .evening,
            currentPreset: TilePreset.defaultQuadPreset,
            priorPresets: TilePreset.builtInDefaults,
            now: now.addingTimeInterval(60)
        )
        #expect(afterDismiss == nil)

        // Slot override feedback (e.g. within 60s user replaced Safari with Terminal in topLeft)
        let beforeSlotScore = engine.recommendAppsForSlot(
            mode: .quad2x2,
            slot: .topLeft,
            displayKey: "D1",
            timeBucket: .evening,
            runningBundleIDs: ["com.apple.Safari", "com.apple.Terminal"],
            now: now
        ).first(where: { $0.bundleID == "com.apple.Safari" })?.score ?? 0

        engine.recordSlotOverrideFeedback(
            mode: .quad2x2,
            role: .topLeft,
            rejectedBundleID: "com.apple.Safari",
            chosenBundleID: "com.apple.Terminal",
            displayKey: "D1",
            at: now.addingTimeInterval(15),
            calendar: utcCalendar
        )

        let updatedSlotRecs = engine.recommendAppsForSlot(
            mode: .quad2x2,
            slot: .topLeft,
            displayKey: "D1",
            timeBucket: .evening,
            runningBundleIDs: ["com.apple.Safari", "com.apple.Terminal"],
            now: now.addingTimeInterval(20)
        )
        let afterSlotScore = updatedSlotRecs.first(where: { $0.bundleID == "com.apple.Safari" })?.score ?? 0
        #expect(afterSlotScore < beforeSlotScore)
        #expect(updatedSlotRecs.contains { $0.bundleID == "com.apple.Terminal" })
    }

    @Test("Passive window geometry classifier identifies tiled slots and rejects popups & full-screen windows")
    func passiveWindowGeometryClassifier() {
        let screen = CGRect(x: 0, y: 30, width: 2560, height: 1359)

        // 4 quadrants
        let quad = GeometryEngine.computeQuadRects(in: screen, split: .balanced)
        #expect(HabitEngine.classifyWindowSlot(windowFrame: quad[.topLeft]!, in: screen)?.role == .topLeft)
        #expect(HabitEngine.classifyWindowSlot(windowFrame: quad[.topRight]!, in: screen)?.role == .topRight)
        #expect(HabitEngine.classifyWindowSlot(windowFrame: quad[.bottomLeft]!, in: screen)?.role == .bottomLeft)
        #expect(HabitEngine.classifyWindowSlot(windowFrame: quad[.bottomRight]!, in: screen)?.role == .bottomRight)

        // 3-column and 2-column strips
        let cols3 = GeometryEngine.computeColumnRects(count: 3, in: screen)
        let c30 = try! #require(HabitEngine.classifyWindowSlot(windowFrame: cols3[0], in: screen))
        let c31 = try! #require(HabitEngine.classifyWindowSlot(windowFrame: cols3[1], in: screen))
        let c32 = try! #require(HabitEngine.classifyWindowSlot(windowFrame: cols3[2], in: screen))
        #expect(c30.mode == .threeColumns && c30.role == .left)
        #expect(c31.mode == .threeColumns && c31.role == .center)
        #expect(c32.mode == .threeColumns && c32.role == .right)

        let cols2 = GeometryEngine.computeColumnRects(count: 2, in: screen)
        let c20 = try! #require(HabitEngine.classifyWindowSlot(windowFrame: cols2[0], in: screen))
        let c21 = try! #require(HabitEngine.classifyWindowSlot(windowFrame: cols2[1], in: screen))
        #expect(c20.mode == .twoColumns && c20.role == .left)
        #expect(c21.mode == .twoColumns && c21.role == .right)

        // Reject full-screen / maximized
        #expect(HabitEngine.classifyWindowSlot(windowFrame: screen, in: screen) == nil)
        #expect(HabitEngine.classifyWindowSlot(windowFrame: CGRect(x: 20, y: 40, width: 2480, height: 1300), in: screen) == nil)

        // Reject tiny popup / floating utility window
        #expect(HabitEngine.classifyWindowSlot(windowFrame: CGRect(x: 100, y: 100, width: 240, height: 180), in: screen) == nil)

        // Reject centered floating dialog
        #expect(HabitEngine.classifyWindowSlot(windowFrame: CGRect(x: 880, y: 460, width: 800, height: 500), in: screen) == nil)
    }

    @Test("HabitFileStore persists, clears, recovers from corrupted habits.json, and AppConfig remains v2 backward-compatible")
    func storePersistenceCorruptionRecoveryAndConfigCompat() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AITileHabitStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let habitsURL = tempDir.appendingPathComponent("habits.json")
        let store = HabitFileStore(fileURL: habitsURL)

        // Missing file -> empty snapshot
        #expect(store.load() == .empty)

        // Save & reload round-trip
        var engine = HabitEngine()
        engine.recordActiveTile(
            mode: .quad2x2,
            slots: [HabitSlotEntry(role: .topLeft, bundleID: "com.apple.Safari"), HabitSlotEntry(role: .topRight, bundleID: "com.openai.codex")],
            displayKey: "DISP-UUID-1",
            split: SplitConfiguration(horizontalRatio: 0.42, verticalRatio: 0.58)
        )
        try store.save(engine.snapshot)
        let loaded = store.load()
        #expect(loaded.events.count == 1)
        #expect(loaded.events[0].slots.first?.bundleID == "com.apple.Safari")

        // Verify privacy: JSON contains only structural identifiers, never window titles or URLs
        let rawText = try String(contentsOf: habitsURL, encoding: .utf8)
        #expect(!rawText.contains("windowTitle"))
        #expect(!rawText.contains("documentURL"))

        // Corrupted JSON -> graceful fallback to empty snapshot (never crashes)
        try Data("{corrupted-habits-json!!!".utf8).write(to: habitsURL)
        #expect(store.load() == .empty)

        // Clear removes file cleanly
        try store.save(engine.snapshot)
        #expect(FileManager.default.fileExists(atPath: habitsURL.path))
        try store.clear()
        #expect(!FileManager.default.fileExists(atPath: habitsURL.path))

        // Backward compatibility: older v2 config.json missing v2.1 habit fields defaults both to true
        let legacyV2JSON = """
        {
          "schemaVersion": 2,
          "activePresetID": "11111111-1111-4111-8111-111111111101",
          "presets": [],
          "autoLaunchMissingApps": true,
          "autoTileOnDisplayChange": true,
          "displayChangeDebounceSeconds": 1.5,
          "autoTileOnAppLaunch": false,
          "launchAtLogin": false,
          "raiseTiledWindows": true,
          "enforceMinSizeBounds": true,
          "liveResizeWhileDragging": false
        }
        """.data(using: .utf8)!
        let (decodedOld, migrated) = try ConfigCodec.decodeAndMigrate(data: legacyV2JSON)
        #expect(!migrated)
        #expect(decodedOld.habitLearningEnabled == true)
        #expect(decodedOld.passiveWindowObservationEnabled == true)

        // Explicit false values round-trip accurately
        var disabledCfg = AppConfig.defaultConfig
        disabledCfg.habitLearningEnabled = false
        disabledCfg.passiveWindowObservationEnabled = false
        let encodedDisabled = try ConfigCodec.encode(disabledCfg)
        let (decodedDisabled, _) = try ConfigCodec.decodeAndMigrate(data: encodedDisabled)
        #expect(decodedDisabled.habitLearningEnabled == false)
        #expect(decodedDisabled.passiveWindowObservationEnabled == false)
    }

    @Test("500-event inference benchmark completes well under 5 ms (target < 1 ms)")
    func performanceBenchmark500Events() {
        let now = makeDate(hour: 20)
        var engine = HabitEngine()

        let appPool = [
            "com.bytedance.douyin.desktop",
            "com.openai.codex",
            "com.google.antigravity",
            "com.stablyai.orca",
            "com.apple.Safari",
            "com.apple.Terminal",
            "com.apple.Notes",
            "com.microsoft.VSCode",
            "com.google.Chrome",
            "com.figma.Desktop",
            "com.tinyspeck.slackmacgap",
            "md.obsidian",
        ]
        let displays = ["UUID-27G7S", "UUID-RETINA14", "UUID-ULTRAWIDE"]

        // Populate exactly 500 diverse realistic events
        for i in 0..<HabitEngine.maxEventCount {
            let ageSeconds = Double(i) * 3600.0 * 1.5
            let ts = now.addingTimeInterval(-ageSeconds)
            let disp = displays[i % displays.count]
            let offset = i % 6
            let slots: [HabitSlotEntry] = [
                HabitSlotEntry(role: .topLeft, bundleID: appPool[offset]),
                HabitSlotEntry(role: .topRight, bundleID: appPool[(offset + 1) % appPool.count]),
                HabitSlotEntry(role: .bottomLeft, bundleID: appPool[(offset + 2) % appPool.count]),
                HabitSlotEntry(role: .bottomRight, bundleID: appPool[(offset + 3) % appPool.count]),
            ]
            if i % 5 == 0 {
                engine.recordRatioCommit(
                    mode: .quad2x2,
                    slots: slots,
                    displayKey: disp,
                    horizontalRatio: 0.38 + Double(offset) * 0.03,
                    verticalRatio: 0.61 - Double(offset) * 0.02,
                    at: ts,
                    calendar: utcCalendar
                )
            } else if i % 7 == 0 {
                engine.recordPassiveObservation(
                    mode: .quad2x2,
                    role: .topLeft,
                    bundleID: appPool[offset],
                    displayKey: disp,
                    at: ts,
                    calendar: utcCalendar
                )
            } else {
                engine.recordActiveTile(
                    mode: .quad2x2,
                    slots: slots,
                    displayKey: disp,
                    split: .balanced,
                    at: ts,
                    calendar: utcCalendar
                )
            }
        }

        #expect(engine.sampleCount == 500)

        let running: Set<String> = [
            "com.apple.Safari",
            "com.apple.Terminal",
            "com.openai.codex",
            "com.stablyai.orca",
            "com.google.antigravity",
        ]
        let sampleSlots = HabitEngine.slotEntries(from: TilePreset.defaultQuadPreset.slots)
        let emptySlots = LayoutMode.quad2x2.orderedRoles.map { SlotAssignment(role: $0, app: nil) }

        // Warm-up pass
        _ = engine.recommendLayout(
            runningBundleIDs: running,
            displayKey: "UUID-27G7S",
            displayName: "27G7S-PRO+",
            timeBucket: .evening,
            currentPreset: TilePreset.defaultQuadPreset,
            priorPresets: TilePreset.builtInDefaults,
            now: now
        )

        let iterations = 50
        let t0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            _ = engine.recommendAppsForSlot(
                mode: .quad2x2,
                slot: .topLeft,
                displayKey: "UUID-27G7S",
                timeBucket: .evening,
                runningBundleIDs: running,
                excludingBundleIDs: [AppBinding.codex.bundleID, AppBinding.antigravity.bundleID, AppBinding.orca.bundleID],
                priorPresets: TilePreset.builtInDefaults,
                limit: 3,
                now: now
            )
            _ = engine.recommendLayout(
                runningBundleIDs: running,
                displayKey: "UUID-27G7S",
                displayName: "27G7S-PRO+",
                timeBucket: .evening,
                currentPreset: TilePreset.defaultQuadPreset,
                priorPresets: TilePreset.builtInDefaults,
                now: now
            )
            _ = engine.smartFillSlots(
                mode: .quad2x2,
                currentSlots: emptySlots,
                runningBundleIDs: running,
                displayKey: "UUID-27G7S",
                timeBucket: .evening,
                priorPresets: TilePreset.builtInDefaults,
                now: now
            )
            _ = engine.goldenRatio(
                for: .quad2x2,
                slots: sampleSlots,
                displayKey: "UUID-27G7S",
                now: now
            )
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let avgCombinedMs = elapsedMs / Double(iterations)
        let avgSingleOpMs = avgCombinedMs / 4.0

        print(String(format: "[HabitEngine 500-event benchmark] 4-op combined avg: %.3f ms | single inference avg: %.3f ms", avgCombinedMs, avgSingleOpMs))
        #if DEBUG
        // Unoptimized (-Onone) debug builds on virtualized CI VMs run ~10-20x slower than Release (-O)
        #expect(avgCombinedMs < 40.0)
        #expect(avgSingleOpMs < 10.0)
        #else
        #expect(avgCombinedMs < 5.0)
        #expect(avgSingleOpMs < 2.0)
        #endif
    }
}
