import AITileCore
import AppKit
import Foundation

// MARK: - Built-in Lightweight Self-Test (Preserves v1 `--unit-test` CLI Contract)

func runBuiltInSelfCheck() -> Int32 {
    var passed = 0
    var failed = 0

    func check(_ condition: Bool, _ name: String) {
        if condition {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL: \(name)\n", stderr)
        }
    }

    // 1. Quad 2x2 geometry on 2560x1440 and 2560x1359
    let fullQuad = GeometryEngine.computeQuadRects(in: CGRect(x: 0, y: 0, width: 2560, height: 1440))
    check(fullQuad[.topLeft] == CGRect(x: 0, y: 0, width: 1280, height: 720), "quad 2560x1440 topLeft")
    check(fullQuad[.bottomRight] == CGRect(x: 1280, y: 720, width: 1280, height: 720), "quad 2560x1440 bottomRight")

    let gappedQuad = GeometryEngine.computeQuadRects(
        in: CGRect(x: 0, y: 30, width: 2560, height: 1359),
        split: SplitConfiguration(horizontalRatio: 0.4, verticalRatio: 0.6, gap: 12, outerPadding: 16)
    )
    if let tl = gappedQuad[.topLeft], let tr = gappedQuad[.topRight],
       let bl = gappedQuad[.bottomLeft], let br = gappedQuad[.bottomRight] {
        check(tr.minX - tl.maxX == 12 && bl.minY - tl.maxY == 12, "quad exact gap")
        check(tl.minX == 16 && tr.maxX == 2544 && br.maxY == 30 + 1359 - 16, "quad exact outer padding")
    } else {
        check(false, "quad missing slots")
    }

    // 2. AppKit -> AX coordinate conversion
    let axRect = GeometryEngine.appKitToAX(rect: CGRect(x: 0, y: 51, width: 2560, height: 1359), primaryScreenMaxY: 1440)
    check(axRect == CGRect(x: 0, y: 30, width: 2560, height: 1359), "appKitToAX primary visible frame")

    // 3. Default preset bindings check
    let def = AppConfig.defaultConfig
    check(def.activePreset.app(for: .topLeft)?.bundleID == "com.bytedance.douyin.desktop", "default topLeft douyin")
    check(def.activePreset.app(for: .topRight)?.bundleID == "com.openai.codex", "default topRight codex")
    check(def.activePreset.app(for: .bottomLeft)?.bundleID == "com.google.antigravity", "default bottomLeft antigravity")
    check(def.activePreset.app(for: .bottomRight)?.bundleID == "com.stablyai.orca", "default bottomRight orca")

    // 4. Config JSON round-trip & v1 migration
    if let encoded = try? ConfigCodec.encode(def),
       let decoded = try? ConfigCodec.decodeAndMigrate(data: encoded) {
        check(!decoded.migratedFromLegacy && decoded.config == def, "config round-trip")
        check(decoded.config.habitLearningEnabled && decoded.config.passiveWindowObservationEnabled, "v2.1 habit defaults")
    } else {
        check(false, "config encode/decode failed")
    }

    // 5. HabitEngine basic inference & golden ratio check
    var habitEngine = HabitEngine()
    let sampleSlots = [
        HabitSlotEntry(role: .topLeft, bundleID: "com.apple.Safari"),
        HabitSlotEntry(role: .topRight, bundleID: AppBinding.codex.bundleID),
        HabitSlotEntry(role: .bottomLeft, bundleID: AppBinding.antigravity.bundleID),
        HabitSlotEntry(role: .bottomRight, bundleID: AppBinding.orca.bundleID),
    ]
    habitEngine.recordActiveTile(mode: .quad2x2, slots: sampleSlots, displayKey: "DISP-1", split: .balanced)
    habitEngine.recordRatioCommit(mode: .quad2x2, slots: sampleSlots, displayKey: "DISP-1", horizontalRatio: 0.38, verticalRatio: 0.61)
    let golden = habitEngine.goldenRatio(for: .quad2x2, slots: sampleSlots, displayKey: "DISP-1")
    check(golden != nil && abs((golden?.horizontalRatio ?? 0) - 0.38) < 0.01, "habit golden ratio memory")

    print("Unit tests: \(passed) passed, \(failed) failed")
    return failed == 0 ? 0 : 1
}

// MARK: - CLI One-Shot Mode

func runOneShotCLI(_ opts: CLIOptions) -> Int32 {
    if opts.showHelp {
        print(CLIParser.usageText)
        return 0
    }

    if opts.runUnitTests {
        return runBuiltInSelfCheck()
    }

    if let previewDir = opts.renderUIPreviewDir {
        return MainActor.assumeIsolated {
            UIPreviewRenderer.renderAllPreviews(toDirectory: previewDir)
        }
    }

    // Initialize NSApplication minimally so NSScreen / NSWorkspace are ready in CLI mode
    MainActor.assumeIsolated {
        _ = NSApplication.shared
    }

    let store = ConfigFileStore()
    var config = store.load().config
    let screens = ScreenInspector.currentScreensSync()
    let stageOn = AccessibilityEngine.isStageManagerEnabled()

    // Determine target preset
    let preset: TilePreset
    if let query = opts.presetQuery {
        if let matched = config.presets.first(where: { $0.name.localizedCaseInsensitiveContains(query) }) {
            preset = matched
        } else {
            fputs("未找到名称包含「\(query)」的场景预设。\n", stderr)
            return 1
        }
    } else if opts.forceQuad {
        preset = config.presets.first(where: { $0.id == TilePreset.defaultQuadID })
            ?? config.presets.first(where: { $0.layoutMode == .quad2x2 })
            ?? .defaultQuadPreset
    } else if opts.forceThreeColumns {
        preset = config.presets.first(where: { $0.id == TilePreset.classicTrioID })
            ?? config.presets.first(where: { $0.layoutMode == .threeColumns })
            ?? .classicTrioPreset
    } else if opts.forceTwoColumns {
        preset = config.presets.first(where: { $0.id == TilePreset.classicDuoID })
            ?? config.presets.first(where: { $0.layoutMode == .twoColumns })
            ?? .classicDuoPreset
    } else {
        preset = config.activePreset
    }

    if opts.showStatus {
        let trusted = AccessibilityEngine.isTrusted(prompt: false)
        print("AXIsProcessTrusted: \(trusted)")
        print("StageManagerEnabled: \(stageOn)")
        print("BundleIdentifier: \(Bundle.main.bundleIdentifier ?? "unbundled")")
        print("ConfigPath: \(store.fileURL.path)")
        print("Connected Displays (\(screens.count)):")
        let primaryMaxY = DisplayResolver.primaryScreenMaxY(in: screens)
        for s in screens {
            let ax = GeometryEngine.appKitToAX(rect: s.visibleFrameAppKit, primaryScreenMaxY: primaryMaxY)
            print("  - \(s.name) | primary=\(s.isPrimary) | diag=\(String(format: "%.1f\"", s.diagonalInches)) | uuid=\(s.uuid ?? "nil") | AX visible=(\(Int(ax.minX)),\(Int(ax.minY)),\(Int(ax.width))×\(Int(ax.height)))")
        }
        let report = TilingCoordinator.executeTilingSynchronously(
            preset: preset,
            screens: screens,
            allowAutoLaunch: false,
            raiseTiledWindows: false,
            stageManagerEnabled: stageOn,
            minSizes: config.effectiveMinSizes,
            enforceMinSizeBounds: config.enforceMinSizeBounds,
            cliDisplayOverride: opts.displayQuery,
            dryRun: true,
            verbose: true
        )
        print("Status summary: \(report.shortSummary)")
        return 0
    }

    let report = TilingCoordinator.executeTilingSynchronously(
        preset: preset,
        screens: screens,
        allowAutoLaunch: opts.noAutoLaunch ? false : config.autoLaunchMissingApps,
        raiseTiledWindows: config.raiseTiledWindows,
        stageManagerEnabled: stageOn,
        minSizes: config.effectiveMinSizes,
        enforceMinSizeBounds: config.enforceMinSizeBounds,
        cliDisplayOverride: opts.displayQuery,
        dryRun: opts.dryRun,
        verbose: opts.verbose || opts.dryRun
    )

    if !opts.dryRun {
        var learnedChanged = false
        for r in report.results {
            guard let actual = r.actualRect else { continue }
            if r.status == .clampedByMinSize || r.status == .exact {
                if config.recordObservedWindowSize(
                    bundleID: r.app.bundleID,
                    targetRect: r.targetRect,
                    actualRect: actual,
                    clampedByMinSize: r.status == .clampedByMinSize
                ) {
                    learnedChanged = true
                }
            }
        }
        if learnedChanged {
            try? store.save(config.normalized())
        }
    }

    if !opts.verbose && !opts.dryRun {
        print(report.shortSummary)
    }

    return (report.axTrusted || opts.dryRun) ? 0 : 2
}

// MARK: - Entry Point

let cliOptions = CLIParser.parse(CommandLine.arguments)

if cliOptions.isOneShotCLI {
    exit(runOneShotCLI(cliOptions))
}

// Single-instance check for GUI menu bar mode:
// If another instance of this bundle is already running, notify it to open its popover and exit cleanly.
if let myBundleID = Bundle.main.bundleIdentifier {
    let myPID = ProcessInfo.processInfo.processIdentifier
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: myBundleID)
        .filter { $0.processIdentifier != myPID }
    if !others.isEmpty {
        DistributedNotificationCenter.default().postNotificationName(
            AppDelegate.reopenNotificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        exit(0)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
