import AITileCore
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Placement Result & Diagnostic Types

enum WindowPlacementStatus: String, Sendable {
    case exact
    case withinTolerance
    case clampedByMinSize
    case drifted
    case dryRun
    case notRunning
    case noWindow
    case appNotInstalled
    case axDenied

    var summaryLabel: String {
        switch self {
        case .exact: return "精准落位"
        case .withinTolerance: return "已落位"
        case .clampedByMinSize: return "受最小尺寸约束"
        case .drifted: return "位置有偏差"
        case .dryRun: return "仅预览"
        case .notRunning: return "未运行"
        case .noWindow: return "无主窗口"
        case .appNotInstalled: return "未安装"
        case .axDenied: return "无辅助功能权限"
        }
    }

    var isSuccess: Bool {
        switch self {
        case .exact, .withinTolerance, .clampedByMinSize, .dryRun:
            return true
        case .drifted, .notRunning, .noWindow, .appNotInstalled, .axDenied:
            return false
        }
    }
}

struct WindowPlacementResult: Identifiable, Sendable {
    let id = UUID()
    let role: SlotRole
    let app: AppBinding
    let targetRect: CGRect
    let beforeRect: CGRect?
    let actualRect: CGRect?
    let status: WindowPlacementStatus
    let attempts: Int
    let crossDisplayMoved: Bool
    let note: String?

    var maxDelta: CGFloat? {
        guard let actual = actualRect else { return nil }
        return GeometryEngine.FrameDelta(actual: actual, target: targetRect).maxDelta
    }
}

struct TilingRunReport: Sendable {
    let timestamp: Date
    let presetID: UUID
    let presetName: String
    let resolvedDisplay: ResolvedDisplay?
    let axTrusted: Bool
    let stageManagerEnabled: Bool
    let results: [WindowPlacementResult]
    let errorMessage: String?

    var placedCount: Int {
        results.filter { $0.status.isSuccess }.count
    }

    var totalCount: Int {
        results.count
    }

    var shortSummary: String {
        if !axTrusted {
            return "未获得辅助功能权限，无法移动窗口"
        }
        if let err = errorMessage {
            return err
        }
        let dispName = resolvedDisplay?.screen.name ?? "显示器"
        if totalCount == 0 {
            return "当前场景未绑定任何应用"
        }
        let clampedCount = results.filter { $0.status == .clampedByMinSize }.count
        if clampedCount > 0 {
            return "已排布 \(placedCount)/\(totalCount) 个窗口（\(clampedCount) 个受最小尺寸限制）· \(dispName)"
        }
        return "已排布 \(placedCount)/\(totalCount) 个窗口 · \(dispName)"
    }
}

// MARK: - Live Screen Inspection

enum ScreenInspector {
    @MainActor
    static func currentScreens() -> [ScreenDescriptor] {
        let screens = NSScreen.screens
        let primaryScreen = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
        let primaryNumber = (primaryScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value

        return screens.map { s in
            let num = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let mm = CGDisplayScreenSize(num)
            let diag = (mm.width > 0 && mm.height > 0)
                ? hypot(Double(mm.width), Double(mm.height)) / 25.4
                : 0.0
            let uuid: String? = {
                guard let cfUUID = CGDisplayCreateUUIDFromDisplayID(num)?.takeRetainedValue() else { return nil }
                return CFUUIDCreateString(nil, cfUUID) as String
            }()
            return ScreenDescriptor(
                displayID: num,
                uuid: uuid,
                name: s.localizedName,
                diagonalInches: diag,
                frameAppKit: s.frame,
                visibleFrameAppKit: s.visibleFrame,
                isPrimary: (num == primaryNumber) || (s.frame.origin == .zero)
            )
        }
    }

    static func currentScreensSync() -> [ScreenDescriptor] {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { currentScreens() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { currentScreens() }
        }
    }
}

// MARK: - Lightweight Coalesced Live Resize Engine (Zero Focus Steal / Zero Backlog)

struct LiveResizeTarget: Sendable {
    let role: SlotRole
    let bundleID: String
    let label: String
    let targetRect: CGRect
}

struct LiveResizeObservation: Sendable {
    let bundleID: String
    let targetRect: CGRect
    let actualRect: CGRect
    let clampedByMinSize: Bool
}

/// Applies real-time window frame updates on a dedicated serial queue while the user drags
/// the canvas crosshair or fine-tune sliders. Never calls `activate()` or `launch()`, so the
/// menu bar `NSPopover` stays open and responsive throughout the drag.
final class LiveResizeController: @unchecked Sendable {
    private struct Request: Sendable {
        let targets: [LiveResizeTarget]
        let screenRect: CGRect
        let settle: Bool
        let onSettled: (@Sendable ([LiveResizeObservation]) -> Void)?
    }

    private struct CachedWindow {
        let window: AXUIElement
        let axApp: AXUIElement?
        let hadEnhancedUI: Bool
        var lastFrame: CGRect
    }

    private let queue = DispatchQueue(label: "io.github.hongtang-me.ai-trio-tile.live-resize", qos: .userInteractive)
    private let lock = NSLock()
    private let throttleInterval: CFAbsoluteTime = 0.075 // ~13.3 Hz coalesced updates to protect 5K@160Hz compositor

    // Cross-thread state guarded by `lock`
    private var pendingRequest: Request?
    private var isScheduled = false
    private var lastApplyTime: CFAbsoluteTime = 0

    // Strictly confined to `queue`
    private var cachedWindows: [String: CachedWindow] = [:]
    private var unavailableBundleIDs: Set<String> = []
    private var sessionAXTrusted: Bool?

    func enqueue(
        targets: [LiveResizeTarget],
        screenRect: CGRect,
        settle: Bool,
        onSettled: (@Sendable ([LiveResizeObservation]) -> Void)? = nil
    ) {
        guard !targets.isEmpty else { return }

        var shouldSchedule = false
        var delay: TimeInterval = 0

        lock.lock()
        // Always overwrite any stale non-settle frame with the latest cursor position;
        // preserve settle completion callback if a settle is already queued.
        let mergedSettle = settle || (pendingRequest?.settle ?? false)
        let mergedCallback = onSettled ?? pendingRequest?.onSettled
        pendingRequest = Request(
            targets: targets,
            screenRect: screenRect,
            settle: mergedSettle,
            onSettled: mergedCallback
        )
        if !isScheduled {
            isScheduled = true
            shouldSchedule = true
            if mergedSettle {
                delay = 0
            } else {
                let elapsed = CFAbsoluteTimeGetCurrent() - lastApplyTime
                delay = max(0, throttleInterval - elapsed)
            }
        }
        lock.unlock()

        if shouldSchedule {
            if delay <= 0.001 {
                queue.async { [weak self] in
                    self?.drainLoop()
                }
            } else {
                queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.drainLoop()
                }
            }
        }
    }

    func cancelSession() {
        lock.lock()
        pendingRequest = nil
        lock.unlock()
        queue.async { [weak self] in
            self?.endSessionOnQueue()
        }
    }

    private func drainLoop() {
        lock.lock()
        guard let req = pendingRequest else {
            isScheduled = false
            lock.unlock()
            return
        }
        pendingRequest = nil
        lastApplyTime = CFAbsoluteTimeGetCurrent()
        lock.unlock()

        applyRequestOnQueue(req)

        var nextDelay: TimeInterval?
        lock.lock()
        if let next = pendingRequest {
            if next.settle {
                nextDelay = 0
            } else {
                let elapsed = CFAbsoluteTimeGetCurrent() - lastApplyTime
                nextDelay = max(0, throttleInterval - elapsed)
            }
        } else {
            isScheduled = false
        }
        lock.unlock()

        if let delay = nextDelay {
            if delay <= 0.001 {
                queue.async { [weak self] in
                    self?.drainLoop()
                }
            } else {
                queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.drainLoop()
                }
            }
        }
    }

    private func cachedWindowOnQueue(for bundleID: String) -> CachedWindow? {
        if let existing = cachedWindows[bundleID] {
            return existing
        }
        if unavailableBundleIDs.contains(bundleID) {
            return nil
        }

        let binding = AppBinding(label: bundleID, bundleID: bundleID, fallbackPath: "")
        guard let running = AccessibilityEngine.runningApplication(for: binding),
              !running.isHidden,
              let win = AccessibilityEngine.bestStandardWindow(for: running) else {
            unavailableBundleIDs.insert(bundleID)
            return nil
        }
        // During silent live drag, never touch minimized or full-screen windows
        if AccessibilityEngine.axBool(win, kAXMinimizedAttribute as String) == true {
            unavailableBundleIDs.insert(bundleID)
            return nil
        }
        if AccessibilityEngine.axBool(win, "AXFullScreen") == true {
            unavailableBundleIDs.insert(bundleID)
            return nil
        }
        guard let frame = AccessibilityEngine.axFrame(win) else {
            unavailableBundleIDs.insert(bundleID)
            return nil
        }

        let axApp = AXUIElementCreateApplication(running.processIdentifier)
        let hadEnhancedUI = AccessibilityEngine.axBool(axApp, "AXEnhancedUserInterface") ?? false
        if hadEnhancedUI {
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }

        let entry = CachedWindow(window: win, axApp: axApp, hadEnhancedUI: hadEnhancedUI, lastFrame: frame)
        cachedWindows[bundleID] = entry
        return entry
    }

    @discardableResult
    private func applySinglePass(window: AXUIElement, currentFrame: CGRect, targetRect: CGRect, screenRect: CGRect) -> AXError {
        let delta = GeometryEngine.FrameDelta(actual: currentFrame, target: targetRect)
        guard delta.maxDelta >= 1.0 else { return .success }

        let center = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let crossDisplay = !screenRect.contains(center)
        let shrinking = targetRect.width < currentFrame.width - 1.0 || targetRect.height < currentFrame.height - 1.0

        if crossDisplay {
            let e1 = AccessibilityEngine.setAXPoint(window, targetRect.origin)
            let e2 = AccessibilityEngine.setAXSize(window, targetRect.size)
            return e1 != .success ? e1 : e2
        } else if shrinking {
            // Shrink first so bottom-edge windows never jam off the bottom of the screen/Dock
            let e1 = AccessibilityEngine.setAXSize(window, targetRect.size)
            let e2 = AccessibilityEngine.setAXPoint(window, targetRect.origin)
            return e1 != .success ? e1 : e2
        } else {
            let e1 = AccessibilityEngine.setAXPoint(window, targetRect.origin)
            let e2 = AccessibilityEngine.setAXSize(window, targetRect.size)
            return e1 != .success ? e1 : e2
        }
    }

    private func applyRequestOnQueue(_ req: Request) {
        let trusted: Bool
        if let cachedTrust = sessionAXTrusted {
            trusted = cachedTrust
        } else {
            let nowTrusted = AccessibilityEngine.isTrusted(prompt: false)
            sessionAXTrusted = nowTrusted
            trusted = nowTrusted
        }
        guard trusted else {
            if req.settle { endSessionOnQueue() }
            return
        }

        if req.settle {
            // Re-probe any previously unavailable windows once on drag release / instant commit
            unavailableBundleIDs.removeAll()
        }

        var activeWindows: [(LiveResizeTarget, AXUIElement)] = []
        for target in req.targets {
            guard var cached = cachedWindowOnQueue(for: target.bundleID) else { continue }
            var err = applySinglePass(
                window: cached.window,
                currentFrame: cached.lastFrame,
                targetRect: target.targetRect,
                screenRect: req.screenRect
            )
            // If cached handle went stale (window closed/reopened), drop and re-resolve once
            if err == .invalidUIElement || err == .cannotComplete {
                if cached.hadEnhancedUI, let axApp = cached.axApp {
                    AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                }
                cachedWindows.removeValue(forKey: target.bundleID)
                unavailableBundleIDs.remove(target.bundleID)
                guard let refreshed = cachedWindowOnQueue(for: target.bundleID) else { continue }
                cached = refreshed
                err = applySinglePass(
                    window: cached.window,
                    currentFrame: cached.lastFrame,
                    targetRect: target.targetRect,
                    screenRect: req.screenRect
                )
            }
            if err == .success {
                cached.lastFrame = target.targetRect
                cachedWindows[target.bundleID] = cached
            }
            activeWindows.append((target, cached.window))
        }

        guard req.settle else { return }

        // Final verification & bounded correction passes on drag release / Reset 50%
        Thread.sleep(forTimeInterval: 0.06)
        var observations: [LiveResizeObservation] = []

        for (target, win) in activeWindows {
            guard var actual = AccessibilityEngine.axFrame(win) else { continue }
            var delta = GeometryEngine.FrameDelta(actual: actual, target: target.targetRect)
            var retries = 0
            while retries < 2 && delta.maxDelta > 4.0 {
                retries += 1
                AccessibilityEngine.setAXSize(win, target.targetRect.size)
                Thread.sleep(forTimeInterval: 0.025)
                AccessibilityEngine.setAXPoint(win, target.targetRect.origin)
                Thread.sleep(forTimeInterval: 0.025)
                AccessibilityEngine.setAXSize(win, target.targetRect.size)
                Thread.sleep(forTimeInterval: 0.05)
                if let reRead = AccessibilityEngine.axFrame(win) {
                    actual = reRead
                    delta = GeometryEngine.FrameDelta(actual: actual, target: target.targetRect)
                } else {
                    break
                }
            }

            let wider = actual.width > target.targetRect.width + 6.0
            let taller = actual.height > target.targetRect.height + 6.0
            if wider || taller {
                if actual.maxX > req.screenRect.maxX + 2.0 || actual.maxY > req.screenRect.maxY + 2.0 {
                    let nudged = GeometryEngine.clampedOriginInsideScreen(
                        actualSize: actual.size,
                        targetOrigin: target.targetRect.origin,
                        screenRect: req.screenRect
                    )
                    AccessibilityEngine.setAXPoint(win, nudged)
                    Thread.sleep(forTimeInterval: 0.04)
                    if let nudgedRect = AccessibilityEngine.axFrame(win) {
                        actual = nudgedRect
                    }
                }
                observations.append(
                    LiveResizeObservation(
                        bundleID: target.bundleID,
                        targetRect: target.targetRect,
                        actualRect: actual,
                        clampedByMinSize: true
                    )
                )
            } else if delta.maxDelta <= 6.0 {
                observations.append(
                    LiveResizeObservation(
                        bundleID: target.bundleID,
                        targetRect: target.targetRect,
                        actualRect: actual,
                        clampedByMinSize: false
                    )
                )
            }
        }

        endSessionOnQueue()
        req.onSettled?(observations)
    }

    private func endSessionOnQueue() {
        for cached in cachedWindows.values {
            if cached.hadEnhancedUI, let axApp = cached.axApp {
                AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }
        cachedWindows.removeAll()
        unavailableBundleIDs.removeAll()
        sessionAXTrusted = nil
    }
}

// MARK: - Accessibility Engine

enum AccessibilityEngine {
    static func isTrusted(prompt: Bool = false) -> Bool {
        if !prompt {
            return AXIsProcessTrusted()
        }
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    @MainActor
    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func isStageManagerEnabled() -> Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }

    // MARK: Low-level AX Attribute Helpers

    static func axString(_ elem: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    static func axBool(_ elem: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success else { return nil }
        return (ref as? NSNumber)?.boolValue
    }

    static func axPoint(_ elem: AXUIElement, _ attr: String) -> CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success,
              let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        guard AXValueGetValue(val as! AXValue, .cgPoint, &pt) else { return nil }
        return pt
    }

    static func axSize(_ elem: AXUIElement, _ attr: String) -> CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success,
              let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        guard AXValueGetValue(val as! AXValue, .cgSize, &sz) else { return nil }
        return sz
    }

    static func axFrame(_ elem: AXUIElement) -> CGRect? {
        guard let pt = axPoint(elem, kAXPositionAttribute as String),
              let sz = axSize(elem, kAXSizeAttribute as String) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    @discardableResult
    static func setAXPoint(_ elem: AXUIElement, _ pt: CGPoint) -> AXError {
        var p = pt
        guard let val = AXValueCreate(.cgPoint, &p) else { return .failure }
        return AXUIElementSetAttributeValue(elem, kAXPositionAttribute as CFString, val)
    }

    @discardableResult
    static func setAXSize(_ elem: AXUIElement, _ sz: CGSize) -> AXError {
        var s = sz
        guard let val = AXValueCreate(.cgSize, &s) else { return .failure }
        return AXUIElementSetAttributeValue(elem, kAXSizeAttribute as CFString, val)
    }

    // MARK: App Resolution (Strict Bundle ID First)

    static func runningApplication(for binding: AppBinding) -> NSRunningApplication? {
        let matches = NSRunningApplication.runningApplications(withBundleIdentifier: binding.bundleID)
        // Prefer regular active-policy UI process if multiple helper processes share bundleID
        if let regular = matches.first(where: { $0.activationPolicy == .regular }) {
            return regular
        }
        return matches.first
    }

    static func resolvedAppURL(for binding: AppBinding) -> URL? {
        if let byBundleID = NSWorkspace.shared.urlForApplication(withBundleIdentifier: binding.bundleID),
           FileManager.default.fileExists(atPath: byBundleID.path) {
            return byBundleID
        }
        if !binding.fallbackPath.isEmpty,
           FileManager.default.fileExists(atPath: binding.fallbackPath) {
            return URL(fileURLWithPath: binding.fallbackPath)
        }
        return nil
    }

    private final class SendableBoolBox: @unchecked Sendable {
        var value = false
    }

    static func launchOrReopen(_ binding: AppBinding, activates: Bool) -> Bool {
        guard let url = resolvedAppURL(for: binding) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activates
        let sem = DispatchSemaphore(value: 0)
        let box = SendableBoolBox()
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            box.value = (app != nil && error == nil)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 6.0)
        return box.value
    }

    // MARK: Standard Main Window Selection (Avoids Popups, Sheets, Floating Panels)

    private static let excludedSubroles: Set<String> = [
        "AXFloatingWindow",
        "AXSystemFloatingWindow",
        "AXSheet",
        "AXDrawer",
        "AXPopover",
        "AXSystemDialog",
        "AXUnknown",
    ]

    static func bestStandardWindow(for app: NSRunningApplication) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let wins = winsRef as? [AXUIElement], !wins.isEmpty else {
            return nil
        }

        struct Candidate {
            let elem: AXUIElement
            let isStandard: Bool
            let isMain: Bool
            let isFocused: Bool
            let isMinimized: Bool
            let area: CGFloat
        }

        var candidates: [Candidate] = []
        for win in wins {
            let role = axString(win, kAXRoleAttribute as String) ?? ""
            if !role.isEmpty && role != (kAXWindowRole as String) {
                continue
            }
            let subrole = axString(win, kAXSubroleAttribute as String) ?? ""
            if excludedSubroles.contains(subrole) {
                continue
            }
            let size = axSize(win, kAXSizeAttribute as String) ?? .zero
            let isMinimized = axBool(win, kAXMinimizedAttribute as String) ?? false
            let isStandard = (subrole == (kAXStandardWindowSubrole as String))

            // Ignore tiny utility popups / zero-size Electron helper windows (unless minimized)
            if !isMinimized && (size.width < 200 || size.height < 160) {
                continue
            }
            if !isStandard && !subrole.isEmpty {
                continue
            }

            let isMain = axBool(win, kAXMainAttribute as String) ?? false
            let isFocused = axBool(win, kAXFocusedAttribute as String) ?? false
            candidates.append(
                Candidate(
                    elem: win,
                    isStandard: isStandard,
                    isMain: isMain,
                    isFocused: isFocused,
                    isMinimized: isMinimized,
                    area: size.width * size.height
                )
            )
        }

        guard !candidates.isEmpty else { return nil }

        // Prefer AXStandardWindow first, non-minimized first, then main/focused, then largest area
        let sorted = candidates.sorted { a, b in
            if a.isStandard != b.isStandard { return a.isStandard }
            if a.isMinimized != b.isMinimized { return !a.isMinimized }
            if a.isMain != b.isMain { return a.isMain }
            if a.isFocused != b.isFocused { return a.isFocused }
            return a.area > b.area
        }
        return sorted.first?.elem
    }

    static func bringAppToFront(_ app: NSRunningApplication, window: AXUIElement) {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    static func restoreWindowIfNeeded(_ app: NSRunningApplication, window: AXUIElement) -> Bool {
        var exitedFullScreen = false
        if app.isHidden {
            app.unhide()
            Thread.sleep(forTimeInterval: 0.15)
        }
        if axBool(window, kAXMinimizedAttribute as String) == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            Thread.sleep(forTimeInterval: 0.22)
        }
        if axBool(window, "AXFullScreen") == true {
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
            exitedFullScreen = true
        }
        return exitedFullScreen
    }

    // MARK: Robust Electron / Chromium Placement with Cross-Display & 2-Pass Verification

    /// Places `window` onto `targetRect` (in AX coordinates) inside `screenRect`.
    /// Temporarily suspends `AXEnhancedUserInterface` on the owning app (if enabled) so Electron/Chromium
    /// apps do not fight AX frame updates, applies safe Position/Size ordering, verifies with bounded
    /// correction passes, and nudges min-size-clamped windows back inside `screenRect`.
    static func placeWindow(
        _ window: AXUIElement,
        role: SlotRole,
        appBinding: AppBinding,
        to targetRect: CGRect,
        in screenRect: CGRect,
        verbose: Bool = false
    ) -> WindowPlacementResult {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let axApp: AXUIElement? = pid > 0 ? AXUIElementCreateApplication(pid) : nil
        let hadEnhancedUI = axApp.flatMap { axBool($0, "AXEnhancedUserInterface") } ?? false
        if hadEnhancedUI, let axApp {
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        defer {
            if hadEnhancedUI, let axApp {
                AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
        }

        let beforeRect = axFrame(window)
        let crossDisplayMoved: Bool = {
            guard let before = beforeRect else { return false }
            let center = CGPoint(x: before.midX, y: before.midY)
            return !screenRect.contains(center)
        }()

        // Pass 1:
        // - Cross-display: Position -> Size -> Position (avoids source-screen size clamping)
        // - Same-display shrinking: Size -> Position -> Size (avoids jamming tall windows off screen bottom)
        // - Same-display growing/other: Position -> Size
        let err1: AXError
        let err2: AXError
        if crossDisplayMoved {
            err1 = setAXPoint(window, targetRect.origin)
            Thread.sleep(forTimeInterval: 0.08)
            err2 = setAXSize(window, targetRect.size)
            Thread.sleep(forTimeInterval: 0.06)
            setAXPoint(window, targetRect.origin)
        } else if let before = beforeRect, (before.height > targetRect.height + 6 || before.width > targetRect.width + 6) {
            err2 = setAXSize(window, targetRect.size)
            Thread.sleep(forTimeInterval: 0.03)
            err1 = setAXPoint(window, targetRect.origin)
            Thread.sleep(forTimeInterval: 0.03)
            setAXSize(window, targetRect.size)
        } else {
            err1 = setAXPoint(window, targetRect.origin)
            err2 = setAXSize(window, targetRect.size)
        }

        Thread.sleep(forTimeInterval: 0.06)
        var actual = axFrame(window)
        if verbose {
            print("  [pass 1] \(appBinding.label) enhancedUI=\(hadEnhancedUI) posErr=\(err1.rawValue) sizeErr=\(err2.rawValue) actual=\(String(describing: actual)) target=\(targetRect)")
        }
        var attempts = 1

        // Bounded verification & secondary correction passes (handles Electron async bounds / scale change)
        let maxCorrectionPasses = 3
        while attempts < maxCorrectionPasses {
            guard let current = actual else { break }
            let delta = GeometryEngine.FrameDelta(actual: current, target: targetRect)
            if delta.maxDelta <= 6.0 {
                break
            }

            attempts += 1
            if verbose {
                print("  [retry \(attempts)] \(appBinding.label) actual=\(current) target=\(targetRect) maxDelta=\(Int(delta.maxDelta))")
            }

            let rSizeErr = setAXSize(window, targetRect.size)
            Thread.sleep(forTimeInterval: 0.04)
            let rPosErr = setAXPoint(window, targetRect.origin)
            Thread.sleep(forTimeInterval: 0.04)
            let rSizeErr2 = setAXSize(window, targetRect.size)
            Thread.sleep(forTimeInterval: 0.08)
            actual = axFrame(window)
            if verbose {
                print("  [retry \(attempts) result] \(appBinding.label) sizeErr=\(rSizeErr.rawValue)/\(rSizeErr2.rawValue) posErr=\(rPosErr.rawValue) actual=\(String(describing: actual))")
            }
        }

        guard var finalRect = actual else {
            return WindowPlacementResult(
                role: role,
                app: appBinding,
                targetRect: targetRect,
                beforeRect: beforeRect,
                actualRect: nil,
                status: .noWindow,
                attempts: attempts,
                crossDisplayMoved: crossDisplayMoved,
                note: "无法读取窗口最终坐标"
            )
        }

        let delta = GeometryEngine.FrameDelta(actual: finalRect, target: targetRect)
        if delta.maxDelta <= 6.0 {
            return WindowPlacementResult(
                role: role,
                app: appBinding,
                targetRect: targetRect,
                beforeRect: beforeRect,
                actualRect: finalRect,
                status: .exact,
                attempts: attempts,
                crossDisplayMoved: crossDisplayMoved,
                note: nil
            )
        }

        // Check whether the app enforces a larger minimum width/height than the requested slot
        let widerThanTarget = finalRect.width > targetRect.width + 6.0
        let tallerThanTarget = finalRect.height > targetRect.height + 6.0
        if widerThanTarget || tallerThanTarget {
            let overflowsRight = finalRect.maxX > screenRect.maxX + 2.0
            let overflowsBottom = finalRect.maxY > screenRect.maxY + 2.0
            if overflowsRight || overflowsBottom {
                let nudged = GeometryEngine.clampedOriginInsideScreen(
                    actualSize: finalRect.size,
                    targetOrigin: targetRect.origin,
                    screenRect: screenRect
                )
                setAXPoint(window, nudged)
                Thread.sleep(forTimeInterval: 0.06)
                if let reRead = axFrame(window) {
                    finalRect = reRead
                }
            }
            return WindowPlacementResult(
                role: role,
                app: appBinding,
                targetRect: targetRect,
                beforeRect: beforeRect,
                actualRect: finalRect,
                status: .clampedByMinSize,
                attempts: attempts,
                crossDisplayMoved: crossDisplayMoved,
                note: "应用最小尺寸约 \(Int(finalRect.width))×\(Int(finalRect.height))"
            )
        }

        if delta.maxDelta <= 24.0 {
            return WindowPlacementResult(
                role: role,
                app: appBinding,
                targetRect: targetRect,
                beforeRect: beforeRect,
                actualRect: finalRect,
                status: .withinTolerance,
                attempts: attempts,
                crossDisplayMoved: crossDisplayMoved,
                note: "微差 \(Int(delta.maxDelta))pt"
            )
        }

        return WindowPlacementResult(
            role: role,
            app: appBinding,
            targetRect: targetRect,
            beforeRect: beforeRect,
            actualRect: finalRect,
            status: .drifted,
            attempts: attempts,
            crossDisplayMoved: crossDisplayMoved,
            note: "偏差 \(Int(delta.maxDelta))pt"
        )
    }

    // MARK: Stage Manager Support (Preserved & Upgraded from v1.0.0)

    private struct StripButtonInfo {
        let element: AXUIElement
        let rect: CGRect
        let windowIDs: Set<Int>
        let spaceFrame: CGRect
    }

    private static func windowIDs(for pid: pid_t) -> Set<Int> {
        let opts: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var ids = Set<Int>()
        for w in list {
            if (w[kCGWindowOwnerPID as String] as? Int32) == pid,
               (w[kCGWindowLayer as String] as? Int) == 0,
               let num = w[kCGWindowNumber as String] as? Int {
                ids.insert(num)
            }
        }
        return ids
    }

    private static func allStripButtons() -> [StripButtonInfo] {
        guard let wm = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first else {
            return []
        }
        let axWM = AXUIElementCreateApplication(wm.processIdentifier)
        var spacesRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axWM, kAXChildrenAttribute as CFString, &spacesRef) == .success,
              let spaces = spacesRef as? [AXUIElement] else {
            return []
        }

        var result: [StripButtonInfo] = []
        for space in spaces {
            let spaceFrame = axFrame(space) ?? .zero
            var listsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(space, kAXChildrenAttribute as CFString, &listsRef) == .success,
                  let lists = listsRef as? [AXUIElement] else {
                continue
            }
            for list in lists {
                var btnsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &btnsRef) == .success,
                      let btns = btnsRef as? [AXUIElement] else {
                    continue
                }
                for btn in btns {
                    var idsRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(btn, "AXWindowsIDs" as CFString, &idsRef)
                    let ids = Set((idsRef as? [NSNumber] ?? []).map { $0.intValue })
                    let rect = axFrame(btn) ?? .zero
                    result.append(StripButtonInfo(element: btn, rect: rect, windowIDs: ids, spaceFrame: spaceFrame))
                }
            }
        }
        return result
    }

    private static func stripButton(for pid: pid_t, in screenRect: CGRect) -> StripButtonInfo? {
        let ids = windowIDs(for: pid)
        guard !ids.isEmpty else { return nil }
        let buttons = allStripButtons()
        if let match = buttons.first(where: {
            $0.spaceFrame.intersects(screenRect) && !$0.windowIDs.isDisjoint(with: ids)
        }) {
            return match
        }
        return buttons.first(where: { !$0.windowIDs.isDisjoint(with: ids) })
    }

    static func activeStagePIDs(in screenRect: CGRect) -> Set<pid_t> {
        let stripIDs = allStripButtons().reduce(into: Set<Int>()) { acc, b in
            acc.formUnion(b.windowIDs)
        }
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var pids = Set<pid_t>()
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let num = w[kCGWindowNumber as String] as? Int,
                  !stripIDs.contains(num),
                  let bounds = w[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let width = bounds["Width"] as? Double,
                  let height = bounds["Height"] as? Double,
                  width >= 200, height >= 200,
                  let pid = w[kCGWindowOwnerPID as String] as? Int32 else {
                continue
            }
            let rect = CGRect(x: x, y: y, width: width, height: height)
            if rect.intersects(screenRect) {
                pids.insert(pid)
            }
        }
        return pids
    }

    private static func waitForSettledStripButton(for pid: pid_t, in screenRect: CGRect, timeout: TimeInterval) -> CGRect? {
        let deadline = Date().addingTimeInterval(timeout)
        var lastRect: CGRect?
        while Date() < deadline {
            if let info = stripButton(for: pid, in: screenRect),
               GeometryEngine.isStripButtonVisible(info.rect, in: screenRect) {
                if let prev = lastRect,
                   abs(prev.origin.x - info.rect.origin.x) < 1.5,
                   abs(prev.origin.y - info.rect.origin.y) < 1.5 {
                    return info.rect
                }
                lastRect = info.rect
            } else {
                lastRect = nil
            }
            Thread.sleep(forTimeInterval: 0.10)
        }
        return lastRect
    }

    private static func revealStripButton(for pid: pid_t, in screenRect: CGRect, activeWindows: [AXUIElement]) -> CGRect? {
        if let settled = waitForSettledStripButton(for: pid, in: screenRect, timeout: 0.25) {
            return settled
        }

        let safeLeft = screenRect.minX + 280
        for win in activeWindows {
            if let frame = axFrame(win), frame.minX < safeLeft {
                let maxW = max(400, screenRect.maxX - safeLeft)
                if frame.width > maxW {
                    setAXSize(win, CGSize(width: maxW, height: frame.height))
                }
                setAXPoint(win, CGPoint(x: safeLeft, y: frame.origin.y))
            }
        }

        if let settled = waitForSettledStripButton(for: pid, in: screenRect, timeout: 1.0) {
            return settled
        }

        let src = CGEventSource(stateID: .hidSystemState)
        let edgePoint = CGPoint(x: screenRect.minX + 1, y: screenRect.midY)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: edgePoint, mouseButton: .left)?
            .post(tap: .cghidEventTap)

        return waitForSettledStripButton(for: pid, in: screenRect, timeout: 1.2)
    }

    private static func shiftClick(at point: CGPoint, restoreCursorTo oldMouse: CGPoint?) {
        let src = CGEventSource(stateID: .hidSystemState)
        let shiftKeyCode: CGKeyCode = 56

        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.08)

        if let shiftDown = CGEvent(keyboardEventSource: src, virtualKey: shiftKeyCode, keyDown: true) {
            shiftDown.flags = .maskShift
            shiftDown.post(tap: .cghidEventTap)
        }
        defer {
            if let shiftUp = CGEvent(keyboardEventSource: src, virtualKey: shiftKeyCode, keyDown: false) {
                shiftUp.flags = []
                shiftUp.post(tap: .cghidEventTap)
            }
            if let old = oldMouse {
                Thread.sleep(forTimeInterval: 0.05)
                CGWarpMouseCursorPosition(old)
            }
        }

        Thread.sleep(forTimeInterval: 0.06)
        if let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
           let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
            down.flags = .maskShift
            up.flags = .maskShift
            down.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.07)
            up.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.05)
    }

    static func mergeStageManagerGroup(
        ready: [(AppBinding, NSRunningApplication, AXUIElement, CGRect)],
        in screenRect: CGRect
    ) {
        for item in ready {
            if let f = axFrame(item.2), !f.intersects(screenRect) {
                setAXPoint(item.2, item.3.origin)
                Thread.sleep(forTimeInterval: 0.06)
                setAXSize(item.2, item.3.size)
            }
        }

        var active = activeStagePIDs(in: screenRect)
        if ready.allSatisfy({ active.contains($0.1.processIdentifier) }) {
            return
        }

        var anchor = ready.first(where: { active.contains($0.1.processIdentifier) })
        if anchor == nil, let fallback = ready.last {
            bringAppToFront(fallback.1, window: fallback.2)
            Thread.sleep(forTimeInterval: 0.6)
            anchor = fallback
            active = activeStagePIDs(in: screenRect)
            if ready.allSatisfy({ active.contains($0.1.processIdentifier) }) {
                return
            }
        }

        guard let anchorItem = anchor else { return }
        let savedCursor = CGEvent(source: nil)?.location

        for item in ready {
            if active.contains(item.1.processIdentifier) { continue }
            if stripButton(for: item.1.processIdentifier, in: screenRect) == nil {
                bringAppToFront(item.1, window: item.2)
                Thread.sleep(forTimeInterval: 0.45)
                setAXPoint(item.2, item.3.origin)
                setAXSize(item.2, item.3.size)
                Thread.sleep(forTimeInterval: 0.15)
                bringAppToFront(anchorItem.1, window: anchorItem.2)
                Thread.sleep(forTimeInterval: 0.6)
                active = activeStagePIDs(in: screenRect)
                if active.contains(item.1.processIdentifier) { continue }
            }

            for _ in 1...2 {
                let currentActiveWins = ready
                    .filter { active.contains($0.1.processIdentifier) }
                    .map { $0.2 }

                if let btnRect = revealStripButton(for: item.1.processIdentifier, in: screenRect, activeWindows: currentActiveWins) {
                    let clickPt = CGPoint(
                        x: btnRect.minX + min(btnRect.width * 0.45, 42.0),
                        y: btnRect.midY
                    )
                    shiftClick(at: clickPt, restoreCursorTo: savedCursor)
                    Thread.sleep(forTimeInterval: 0.65)
                    active = activeStagePIDs(in: screenRect)
                    if active.contains(item.1.processIdentifier) {
                        break
                    }
                } else {
                    break
                }
            }
        }
    }
}
