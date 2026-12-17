import AITileCore
import AppKit
import Foundation
import SwiftUI

@MainActor
enum UIPreviewRenderer {
    static func renderAllPreviews(toDirectory dirPath: String) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create preview directory: \(error)\n", stderr)
            return 1
        }

        // Use isolated temporary config & habit stores with balanced 50%:50% default presets
        // so rendering previews never mutates the user's real config.json or habits.json.
        let tempConfigURL = dirURL.appendingPathComponent(".preview-config.json")
        let tempHabitsURL = dirURL.appendingPathComponent(".preview-habits.json")
        defer {
            try? FileManager.default.removeItem(at: tempConfigURL)
            try? FileManager.default.removeItem(at: tempHabitsURL)
        }
        let store = ConfigFileStore(fileURL: tempConfigURL)
        let habitStore = HabitFileStore(fileURL: tempHabitsURL)
        try? store.save(.defaultConfig)

        let coordinator = TilingCoordinator(store: store, habitStore: habitStore, registerHotkeys: false)
        coordinator.injectPreviewHabits(HabitEngine(), runningBundleIDsOverride: nil)
        // Warm installed app cache so AppPickerSheet preview renders populated rows immediately
        _ = InstalledAppsCatalog.discoverApps()
        let previewDisplay = coordinator.activeResolvedDisplay
        let sampleRect = previewDisplay?.axVisibleRect ?? CGRect(x: 0, y: 30, width: 2560, height: 1359)
        let sampleSlots = GeometryEngine.computeQuadRects(in: sampleRect, split: .balanced)
        let sampleResults: [WindowPlacementResult] = TilePreset.defaultQuadPreset.slots.compactMap { slot in
            guard let appBinding = slot.app, let rect = sampleSlots[slot.role] else { return nil }
            return WindowPlacementResult(
                role: slot.role,
                app: appBinding,
                targetRect: rect,
                beforeRect: rect,
                actualRect: rect,
                status: .exact,
                attempts: 1,
                crossDisplayMoved: false,
                note: nil
            )
        }
        let sampleReport = TilingRunReport(
            timestamp: Date(),
            presetID: TilePreset.defaultQuadID,
            presetName: TilePreset.defaultQuadPreset.name,
            resolvedDisplay: previewDisplay,
            axTrusted: true,
            stageManagerEnabled: false,
            results: sampleResults,
            errorMessage: nil
        )
        coordinator.injectPreviewState(axTrusted: true, lastReport: sampleReport)

        let jobs: [(name: String, appearance: NSAppearance.Name, fixedSize: NSSize?, popoverCard: Bool, makeView: () -> AnyView)] = [
            (
                "popover-quad-dark.png",
                .darkAqua,
                nil,
                true,
                {
                    AnyView(
                        MenuBarPopoverView(
                            coordinator: coordinator,
                            initialShowFineTune: false,
                            onOpenSettings: { _ in },
                            onQuit: {}
                        )
                    )
                }
            ),
            (
                "popover-quad-light.png",
                .aqua,
                nil,
                true,
                {
                    AnyView(
                        MenuBarPopoverView(
                            coordinator: coordinator,
                            initialShowFineTune: false,
                            onOpenSettings: { _ in },
                            onQuit: {}
                        )
                    )
                }
            ),
            (
                "popover-finetune-dark.png",
                .darkAqua,
                nil,
                true,
                {
                    AnyView(
                        MenuBarPopoverView(
                            coordinator: coordinator,
                            initialShowFineTune: true,
                            initialShowResultDetails: true,
                            onOpenSettings: { _ in },
                            onQuit: {}
                        )
                    )
                }
            ),
            (
                "settings-presets-dark.png",
                .darkAqua,
                NSSize(width: 860, height: 660),
                false,
                {
                    AnyView(
                        SettingsWindowView(
                            coordinator: coordinator,
                            initialSlotToEdit: .constant(nil),
                            initialTab: .presets
                        )
                    )
                }
            ),
            (
                "settings-presets-light.png",
                .aqua,
                NSSize(width: 860, height: 660),
                false,
                {
                    AnyView(
                        SettingsWindowView(
                            coordinator: coordinator,
                            initialSlotToEdit: .constant(nil),
                            initialTab: .presets
                        )
                    )
                }
            ),
            (
                "settings-automation-dark.png",
                .darkAqua,
                NSSize(width: 860, height: 660),
                false,
                {
                    AnyView(
                        SettingsWindowView(
                            coordinator: coordinator,
                            initialSlotToEdit: .constant(nil),
                            initialTab: .automation
                        )
                    )
                }
            ),
            (
                "settings-general-dark.png",
                .darkAqua,
                NSSize(width: 860, height: 660),
                false,
                {
                    AnyView(
                        SettingsWindowView(
                            coordinator: coordinator,
                            initialSlotToEdit: .constant(nil),
                            initialTab: .general
                        )
                    )
                }
            ),
            (
                "app-picker-dark.png",
                .darkAqua,
                NSSize(width: 460, height: 480),
                false,
                {
                    AnyView(
                        AppPickerSheet(
                            slotRole: .topLeft,
                            currentBinding: .douyin,
                            onSelect: { _ in },
                            onCancel: {}
                        )
                    )
                }
            ),
        ]

        var allOK = true
        for job in jobs {
            let outputURL = dirURL.appendingPathComponent(job.name)
            do {
                let measured = try renderView(
                    job.makeView(),
                    fixedSize: job.fixedSize,
                    appearanceName: job.appearance,
                    popoverCard: job.popoverCard,
                    to: outputURL
                )
                print("Rendered \(outputURL.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
            } catch {
                fputs("Failed to render \(job.name): \(error)\n", stderr)
                allOK = false
            }
        }

        // Render a min-size clamped corner state (e.g. Douyin pushed as small as safely possible: 960x600)
        coordinator.selectPreset(TilePreset.defaultQuadID)
        coordinator.updateSplit(SplitConfiguration(horizontalRatio: 0.25, verticalRatio: 0.25), for: TilePreset.defaultQuadID)
        let clampedSlots = GeometryEngine.computeQuadRects(
            in: sampleRect,
            split: coordinator.effectiveSplit(for: coordinator.activePreset)
        )
        let clampedResults: [WindowPlacementResult] = coordinator.activePreset.slots.compactMap { slot in
            guard let appBinding = slot.app, let rect = clampedSlots[slot.role] else { return nil }
            return WindowPlacementResult(
                role: slot.role,
                app: appBinding,
                targetRect: rect,
                beforeRect: rect,
                actualRect: rect,
                status: .exact,
                attempts: 1,
                crossDisplayMoved: false,
                note: nil
            )
        }
        coordinator.injectPreviewState(
            axTrusted: true,
            lastReport: TilingRunReport(
                timestamp: Date(),
                presetID: TilePreset.defaultQuadID,
                presetName: TilePreset.defaultQuadPreset.name,
                resolvedDisplay: previewDisplay,
                axTrusted: true,
                stageManagerEnabled: false,
                results: clampedResults,
                errorMessage: nil
            )
        )
        let minLimitURL = dirURL.appendingPathComponent("popover-minlimit-dark.png")
        do {
            let measured = try renderView(
                AnyView(
                    MenuBarPopoverView(
                        coordinator: coordinator,
                        initialShowFineTune: true,
                        onOpenSettings: { _ in },
                        onQuit: {}
                    )
                ),
                fixedSize: nil,
                appearanceName: .darkAqua,
                popoverCard: true,
                to: minLimitURL
            )
            print("Rendered \(minLimitURL.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
        } catch {
            fputs("Failed to render popover-minlimit-dark.png: \(error)\n", stderr)
            allOK = false
        }

        // Render inline running-app slot picker state (Dark & Light)
        coordinator.selectPreset(TilePreset.defaultQuadID)
        coordinator.resetSplit(for: TilePreset.defaultQuadID)
        for (name, appearance) in [("popover-slot-picker-dark.png", NSAppearance.Name.darkAqua), ("popover-slot-picker-light.png", NSAppearance.Name.aqua)] {
            let url = dirURL.appendingPathComponent(name)
            do {
                let measured = try renderView(
                    AnyView(
                        MenuBarPopoverView(
                            coordinator: coordinator,
                            initialEditingSlot: .topLeft,
                            onOpenSettings: { _ in },
                            onQuit: {}
                        )
                    ),
                    fixedSize: nil,
                    appearanceName: appearance,
                    popoverCard: true,
                    to: url
                )
                print("Rendered \(url.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
            } catch {
                fputs("Failed to render \(name): \(error)\n", stderr)
                allOK = false
            }
        }

        // Render 3-column & 2-column draggable split views (equal + custom dragged ratios + fine-tune)
        coordinator.selectPreset(TilePreset.classicTrioID)
        coordinator.injectPreviewState(axTrusted: true, lastReport: nil)
        let trioURL = dirURL.appendingPathComponent("popover-trio-dark.png")
        do {
            let measured = try renderView(
                AnyView(
                    MenuBarPopoverView(
                        coordinator: coordinator,
                        onOpenSettings: { _ in },
                        onQuit: {}
                    )
                ),
                fixedSize: nil,
                appearanceName: .darkAqua,
                popoverCard: true,
                to: trioURL
            )
            print("Rendered \(trioURL.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
        } catch {
            fputs("Failed to render popover-trio-dark.png: \(error)\n", stderr)
            allOK = false
        }

        coordinator.updateSplit(
            SplitConfiguration(threeColumnFirstRatio: 0.25, threeColumnSecondRatio: 0.70),
            for: TilePreset.classicTrioID
        )
        let trioFineTuneURL = dirURL.appendingPathComponent("popover-trio-finetune-dark.png")
        do {
            let measured = try renderView(
                AnyView(
                    MenuBarPopoverView(
                        coordinator: coordinator,
                        initialShowFineTune: true,
                        onOpenSettings: { _ in },
                        onQuit: {}
                    )
                ),
                fixedSize: nil,
                appearanceName: .darkAqua,
                popoverCard: true,
                to: trioFineTuneURL
            )
            print("Rendered \(trioFineTuneURL.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
        } catch {
            fputs("Failed to render popover-trio-finetune-dark.png: \(error)\n", stderr)
            allOK = false
        }
        coordinator.resetSplit(for: TilePreset.classicTrioID)

        coordinator.selectPreset(TilePreset.classicDuoID)
        coordinator.updateSplit(
            SplitConfiguration(horizontalRatio: 0.38),
            for: TilePreset.classicDuoID
        )
        let duoFineTuneURL = dirURL.appendingPathComponent("popover-duo-finetune-dark.png")
        do {
            let measured = try renderView(
                AnyView(
                    MenuBarPopoverView(
                        coordinator: coordinator,
                        initialShowFineTune: true,
                        onOpenSettings: { _ in },
                        onQuit: {}
                    )
                ),
                fixedSize: nil,
                appearanceName: .darkAqua,
                popoverCard: true,
                to: duoFineTuneURL
            )
            print("Rendered \(duoFineTuneURL.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
        } catch {
            fputs("Failed to render popover-duo-finetune-dark.png: \(error)\n", stderr)
            allOK = false
        }
        let settingsDuoURL = dirURL.appendingPathComponent("settings-duo-dark.png")
        do {
            let measured = try renderView(
                AnyView(
                    SettingsWindowView(
                        coordinator: coordinator,
                        initialSlotToEdit: .constant(nil),
                        initialTab: .presets
                    )
                ),
                fixedSize: NSSize(width: 860, height: 680),
                appearanceName: .darkAqua,
                popoverCard: false,
                to: settingsDuoURL
            )
            print("Rendered \(settingsDuoURL.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
        } catch {
            fputs("Failed to render settings-duo-dark.png: \(error)\n", stderr)
            allOK = false
        }
        coordinator.resetSplit(for: TilePreset.classicDuoID)

        // MARK: - v2.1 Habit Learning & Smart Recommendation Previews

        coordinator.selectPreset(TilePreset.defaultQuadID)
        coordinator.resetSplit(for: TilePreset.defaultQuadID)
        coordinator.injectPreviewState(axTrusted: true, lastReport: sampleReport)

        let previewNow = Date()
        let previewDispKey = HabitEngine.displayKey(for: previewDisplay?.screen)
        var habitPreviewEngine = HabitEngine()

        // Seed realistic evening habits: Safari + Codex + Antigravity + Orca with golden ratio 38%:62% · 61%:39%
        let eveningSlots: [HabitSlotEntry] = [
            HabitSlotEntry(role: .topLeft, bundleID: "com.apple.Safari"),
            HabitSlotEntry(role: .topRight, bundleID: AppBinding.codex.bundleID),
            HabitSlotEntry(role: .bottomLeft, bundleID: AppBinding.antigravity.bundleID),
            HabitSlotEntry(role: .bottomRight, bundleID: AppBinding.orca.bundleID),
        ]
        for dayOffset in [0.1, 1.0, 2.0, 4.0] {
            let ts = previewNow.addingTimeInterval(-dayOffset * 86_400.0)
            habitPreviewEngine.recordActiveTile(
                mode: .quad2x2,
                slots: eveningSlots,
                displayKey: previewDispKey,
                split: SplitConfiguration(horizontalRatio: 0.38, verticalRatio: 0.61),
                at: ts
            )
        }
        habitPreviewEngine.recordRatioCommit(
            mode: .quad2x2,
            slots: eveningSlots,
            displayKey: previewDispKey,
            horizontalRatio: 0.38,
            verticalRatio: 0.61,
            at: previewNow.addingTimeInterval(-3600)
        )
        // Extra golden ratio combo & slot habits so topLeft "猜你想放" has rich Top-3 recommendations
        let researchSlots: [HabitSlotEntry] = [
            HabitSlotEntry(role: .topLeft, bundleID: "com.apple.Terminal"),
            HabitSlotEntry(role: .topRight, bundleID: AppBinding.codex.bundleID),
            HabitSlotEntry(role: .bottomLeft, bundleID: AppBinding.antigravity.bundleID),
            HabitSlotEntry(role: .bottomRight, bundleID: AppBinding.orca.bundleID),
        ]
        habitPreviewEngine.recordRatioCommit(
            mode: .quad2x2,
            slots: researchSlots,
            displayKey: previewDispKey,
            horizontalRatio: 0.45,
            verticalRatio: 0.55,
            at: previewNow.addingTimeInterval(-7200)
        )
        habitPreviewEngine.recordSlotAssign(
            mode: .quad2x2,
            role: .topLeft,
            bundleID: "com.apple.Safari",
            displayKey: previewDispKey,
            at: previewNow.addingTimeInterval(-1200),
            weight: 1.4
        )
        habitPreviewEngine.recordSlotAssign(
            mode: .quad2x2,
            role: .topLeft,
            bundleID: "com.apple.Terminal",
            displayKey: previewDispKey,
            at: previewNow.addingTimeInterval(-5.0 * 86_400.0),
            weight: 1.2
        )
        habitPreviewEngine.recordSlotAssign(
            mode: .quad2x2,
            role: .topLeft,
            bundleID: "com.apple.Notes",
            displayKey: "OTHER-DISPLAY",
            at: previewNow.addingTimeInterval(-8.0 * 86_400.0),
            weight: 0.75
        )

        let previewRunning: Set<String> = [
            "com.apple.Safari",
            "com.apple.Terminal",
            "com.apple.Notes",
            AppBinding.codex.bundleID,
            AppBinding.antigravity.bundleID,
            AppBinding.orca.bundleID,
            AppBinding.douyin.bundleID,
        ]
        coordinator.injectPreviewHabits(
            habitPreviewEngine,
            runningBundleIDsOverride: previewRunning,
            referenceDate: previewNow
        )

        let v21Jobs: [(name: String, appearance: NSAppearance.Name, fixedSize: NSSize?, popoverCard: Bool, makeView: () -> AnyView)] = [
            (
                "popover-v21-recommend-dark.png",
                .darkAqua,
                nil,
                true,
                {
                    AnyView(
                        MenuBarPopoverView(
                            coordinator: coordinator,
                            initialShowFineTune: false,
                            onOpenSettings: { _ in },
                            onQuit: {}
                        )
                    )
                }
            ),
            (
                "popover-v21-slot-recommend-dark.png",
                .darkAqua,
                nil,
                true,
                {
                    AnyView(
                        MenuBarPopoverView(
                            coordinator: coordinator,
                            initialEditingSlot: .topLeft,
                            onOpenSettings: { _ in },
                            onQuit: {}
                        )
                    )
                }
            ),
            (
                "app-picker-v21-recommend-dark.png",
                .darkAqua,
                NSSize(width: 460, height: 480),
                false,
                {
                    AnyView(
                        AppPickerSheet(
                            slotRole: .topLeft,
                            currentBinding: .douyin,
                            recommendations: coordinator.slotRecommendations(
                                for: coordinator.activePreset,
                                role: .topLeft,
                                excludingCurrentSlot: true,
                                limit: 3
                            ),
                            onSelect: { _ in },
                            onCancel: {}
                        )
                    )
                }
            ),
            (
                "settings-v21-habits-dark.png",
                .darkAqua,
                NSSize(width: 860, height: 840),
                false,
                {
                    AnyView(
                        SettingsWindowView(
                            coordinator: coordinator,
                            initialSlotToEdit: .constant(nil),
                            initialTab: .automation
                        )
                    )
                }
            ),
        ]

        for job in v21Jobs {
            let outputURL = dirURL.appendingPathComponent(job.name)
            do {
                let measured = try renderView(
                    job.makeView(),
                    fixedSize: job.fixedSize,
                    appearanceName: job.appearance,
                    popoverCard: job.popoverCard,
                    to: outputURL
                )
                print("Rendered \(outputURL.path) [\(Int(round(measured.width)))×\(Int(round(measured.height))) pt @2x]")
            } catch {
                fputs("Failed to render \(job.name): \(error)\n", stderr)
                allOK = false
            }
        }

        return allOK ? 0 : 1
    }

    private static func renderView(
        _ rootView: AnyView,
        fixedSize: NSSize?,
        appearanceName: NSAppearance.Name,
        popoverCard: Bool,
        to outputURL: URL
    ) throws -> NSSize {
        let colorScheme: ColorScheme = (appearanceName == .darkAqua) ? .dark : .light
        let decoratedView: AnyView
        if popoverCard {
            decoratedView = AnyView(
                rootView
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.9), lineWidth: 1)
                    )
                    .padding(14)
                    .background(colorScheme == .dark ? Color(white: 0.12) : Color(white: 0.88))
                    .environment(\.colorScheme, colorScheme)
            )
        } else {
            decoratedView = AnyView(
                rootView
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, colorScheme)
            )
        }

        let appearance = NSAppearance(named: appearanceName)
        let hosting = NSHostingController(rootView: decoratedView)
        hosting.sizingOptions = (fixedSize == nil) ? .preferredContentSize : []
        hosting.view.appearance = appearance

        let initialSize = fixedSize ?? NSSize(width: 428, height: 600)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: initialSize),
            styleMask: popoverCard ? [.borderless] : [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.contentViewController = hosting

        // Allow SwiftUI onAppear & auto-sizing pass to complete cleanly
        hosting.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.18))

        let finalSize: NSSize
        if let fixedSize {
            finalSize = fixedSize
        } else {
            let fit = hosting.view.fittingSize
            finalSize = NSSize(width: max(fit.width, 100), height: max(fit.height, 100))
        }

        window.setContentSize(finalSize)
        hosting.view.frame = NSRect(origin: .zero, size: finalSize)
        hosting.view.needsLayout = true
        hosting.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        hosting.view.layoutSubtreeIfNeeded()
        hosting.view.displayIfNeeded()

        guard let targetView = window.contentView else {
            throw NSError(domain: "UIPreviewRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing contentView"])
        }

        let scale: CGFloat = 2.0
        let pxW = max(Int(round(targetView.bounds.width * scale)), 1)
        let pxH = max(Int(round(targetView.bounds.height * scale)), 1)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "UIPreviewRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = targetView.bounds.size

        appearance?.performAsCurrentDrawingAppearance {
            targetView.cacheDisplay(in: targetView.bounds, to: rep)
        }

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "UIPreviewRenderer", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try pngData.write(to: outputURL, options: [.atomic])
        window.orderOut(nil)
        return targetView.bounds.size
    }
}
