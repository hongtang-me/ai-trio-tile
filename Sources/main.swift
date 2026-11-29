import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct AppTarget {
    let label: String
    let bundleID: String
    let fallbackPath: String
}

let targets: [AppTarget] = [
    AppTarget(label: "Codex", bundleID: "com.openai.codex", fallbackPath: "/Applications/ChatGPT.app"),
    AppTarget(label: "Gemini", bundleID: "com.google.GeminiMacOS", fallbackPath: "/Applications/Gemini.app"),
    AppTarget(label: "Antigravity", bundleID: "com.google.antigravity", fallbackPath: "/Applications/Antigravity.app"),
]

let twoColumnTargets: [AppTarget] = [
    targets[0], // Codex
    targets[2], // Antigravity
]

let geminiTarget = targets[1]

struct CLIOptions: Equatable {
    var verbose = false
    var forceTwoColumns = false
    var forceThreeColumns = false
    var displayQuery: String? = nil
    var runUnitTests = false
    var showHelp = false
}

func parseCLIOptions(_ args: [String]) -> CLIOptions {
    var opts = CLIOptions()
    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--verbose":
            opts.verbose = true
        case "--2":
            opts.forceTwoColumns = true
        case "--3":
            opts.forceThreeColumns = true
        case "--unit-test":
            opts.runUnitTests = true
        case "-h", "--help":
            opts.showHelp = true
        case "--display":
            if i + 1 < args.count {
                let next = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !next.isEmpty {
                    opts.displayQuery = next
                }
                i += 1
            }
        default:
            if arg.hasPrefix("--display=") {
                let value = String(arg.dropFirst("--display=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    opts.displayQuery = value
                }
            }
        }
        i += 1
    }
    return opts
}

func printUsage() {
    print("""
    AI Trio Tile (AI三等分) — One-click 3-column / 2-column tiler for Codex, Gemini, and Antigravity

    Usage:
      AITrioTile [options]

    Options:
      --3                 Force 3-column layout (Codex + Gemini + Antigravity)
      --2                 Force 2-column layout (Codex + Antigravity, hides Gemini)
      --display <name>    Prefer the display whose localized name contains <name>
      --verbose           Print diagnostic logs and final window frames
      --unit-test         Run built-in unit tests without touching desktop windows
      -h, --help          Show this help message

    Default behavior (no --2/--3 flag):
      If all 3 apps are already tiled into 3 columns, switch to 2-column mode;
      otherwise launch/restore and tile all 3 apps into 3 equal vertical columns.
    """)
}

let cliOptions = parseCLIOptions(CommandLine.arguments)
let verbose = cliOptions.verbose

func log(_ msg: String) {
    if verbose {
        print(msg)
        fflush(stdout)
    }
}

func ensureAccessibilityPermission() -> Bool {
    if AXIsProcessTrusted() {
        log("AXTrusted: true")
        return true
    }

    log("AXTrusted: false — prompting user")

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)

    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    let opts = [key: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(opts)

    if AXIsProcessTrusted() {
        return true
    }

    if #available(macOS 14.0, *) {
        app.activate()
    } else {
        app.activate(ignoringOtherApps: true)
    }
    let alert = NSAlert()
    alert.alertStyle = .informational
    alert.messageText = "需要开启「辅助功能」权限"
    alert.informativeText = """
    macOS 要求授权后才能移动和调整 Codex、Gemini、Antigravity 的窗口。

    1. 点击下方「打开辅助功能设置」
    2. 在列表中打开「AI三等分」的开关（若已开启仍提示，请先删掉旧条目，再点左下角 ＋ 重新添加「AI三等分.app」）
    3. 开启后会自动立即完成三等分排列，以后每次点击直接生效。
    """
    alert.addButton(withTitle: "打开辅助功能设置")
    alert.addButton(withTitle: "取消")
    alert.window.level = .floating

    let response = alert.runModal()
    guard response == .alertFirstButtonReturn else {
        return false
    }

    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
        NSWorkspace.shared.open(url)
    }

    let deadline = Date().addingTimeInterval(120.0)
    while Date() < deadline {
        if AXIsProcessTrusted() {
            log("AXTrusted granted! Proceeding to tile...")
            Thread.sleep(forTimeInterval: 0.25)
            return true
        }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.4))
    }

    return false
}

struct ScreenCandidateInfo {
    let name: String
    let diagInches: Double
    let visWidth: CGFloat
}

func selectTargetScreenIndex(
    from candidates: [ScreenCandidateInfo],
    preferredDisplayName: String? = nil
) -> Int? {
    guard !candidates.isEmpty else { return nil }
    let indexed = Array(candidates.enumerated())

    if let query = preferredDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !query.isEmpty {
        let matched = indexed.filter { $0.element.name.localizedCaseInsensitiveContains(query) }
        if let best = matched.max(by: { $0.element.visWidth < $1.element.visWidth }) {
            return best.offset
        }
    }

    // Prefer desktop/external monitors (>= 24" diagonal) with the widest visible frame
    let externalDesktop = indexed.filter { $0.element.diagInches >= 24.0 }
    if let bestDesktop = externalDesktop.max(by: { $0.element.visWidth < $1.element.visWidth }) {
        return bestDesktop.offset
    }

    // Fallback to the widest visible screen overall
    return indexed.max(by: { $0.element.visWidth < $1.element.visWidth })?.offset ?? 0
}

func findTargetScreenFrameAX(preferredDisplayName: String? = nil) -> (name: String, rect: CGRect)? {
    let screens = NSScreen.screens
    guard let primary = screens.first else { return nil }
    let primaryHeight = primary.frame.height

    let candidates: [ScreenCandidateInfo] = screens.map { s in
        let num = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let mm = CGDisplayScreenSize(num)
        let diag = (mm.width > 0 && mm.height > 0)
            ? hypot(Double(mm.width), Double(mm.height)) / 25.4
            : 0.0
        return ScreenCandidateInfo(
            name: s.localizedName,
            diagInches: diag,
            visWidth: s.visibleFrame.width
        )
    }

    guard let chosenIdx = selectTargetScreenIndex(
        from: candidates,
        preferredDisplayName: preferredDisplayName
    ) else {
        return nil
    }

    let chosenScreen = screens[chosenIdx]
    let chosenInfo = candidates[chosenIdx]
    let vis = chosenScreen.visibleFrame
    let axRect = CGRect(
        x: round(vis.origin.x),
        y: round(primaryHeight - (vis.origin.y + vis.size.height)),
        width: round(vis.size.width),
        height: round(vis.size.height)
    )
    log("Target screen: \(chosenInfo.name) (\(String(format: "%.1f", chosenInfo.diagInches))\") AX rect=\(axRect)")
    return (chosenInfo.name, axRect)
}

func axString(_ elem: AXUIElement, _ attr: String) -> String? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success else { return nil }
    return ref as? String
}

func axBool(_ elem: AXUIElement, _ attr: String) -> Bool? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success else { return nil }
    return (ref as? NSNumber)?.boolValue
}

func axPoint(_ elem: AXUIElement, _ attr: String) -> CGPoint? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success,
          let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
    var pt = CGPoint.zero
    guard AXValueGetValue(val as! AXValue, .cgPoint, &pt) else { return nil }
    return pt
}

func axSize(_ elem: AXUIElement, _ attr: String) -> CGSize? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr as CFString, &ref) == .success,
          let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
    var sz = CGSize.zero
    guard AXValueGetValue(val as! AXValue, .cgSize, &sz) else { return nil }
    return sz
}

func axFrame(_ elem: AXUIElement) -> CGRect? {
    guard let pt = axPoint(elem, kAXPositionAttribute as String),
          let sz = axSize(elem, kAXSizeAttribute as String) else {
        return nil
    }
    return CGRect(origin: pt, size: sz)
}

func setAXPoint(_ elem: AXUIElement, _ pt: CGPoint) {
    var p = pt
    if let val = AXValueCreate(.cgPoint, &p) {
        AXUIElementSetAttributeValue(elem, kAXPositionAttribute as CFString, val)
    }
}

func setAXSize(_ elem: AXUIElement, _ sz: CGSize) {
    var s = sz
    if let val = AXValueCreate(.cgSize, &s) {
        AXUIElementSetAttributeValue(elem, kAXSizeAttribute as CFString, val)
    }
}

func bringAppToFront(_ app: NSRunningApplication, window: AXUIElement) {
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    if #available(macOS 14.0, *) {
        app.activate()
    } else {
        app.activate(options: [.activateIgnoringOtherApps])
    }
}

func bestWindow(for app: NSRunningApplication) -> AXUIElement? {
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    var winsRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
          let wins = winsRef as? [AXUIElement], !wins.isEmpty else {
        return nil
    }

    let standard = wins.filter { w in
        let subrole = axString(w, kAXSubroleAttribute as String) ?? ""
        if subrole == (kAXStandardWindowSubrole as String) { return true }
        if let sz = axSize(w, kAXSizeAttribute as String), sz.width >= 200 && sz.height >= 200 {
            return subrole.isEmpty || subrole == "AXDialog"
        }
        return false
    }

    let pool = standard.isEmpty ? wins : standard
    if let mainWin = pool.first(where: { axBool($0, kAXMainAttribute as String) == true }) {
        return mainWin
    }
    return pool.max(by: { a, b in
        let sa = axSize(a, kAXSizeAttribute as String) ?? .zero
        let sb = axSize(b, kAXSizeAttribute as String) ?? .zero
        return (sa.width * sa.height) < (sb.width * sb.height)
    })
}

func launchOrReopen(_ target: AppTarget, activates: Bool) {
    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleID)
        ?? URL(fileURLWithPath: target.fallbackPath)
    guard FileManager.default.fileExists(atPath: url.path) else {
        log("App not found: \(target.label) (\(url.path))")
        return
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = activates
    let sem = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + 5.0)
}

func windowIDs(for pid: pid_t) -> Set<Int> {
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

struct StripButtonInfo {
    let element: AXUIElement
    let rect: CGRect
    let windowIDs: Set<Int>
    let spaceFrame: CGRect
}

func allStripButtons() -> [StripButtonInfo] {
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

func stripButton(for pid: pid_t, in screenRect: CGRect) -> StripButtonInfo? {
    let ids = windowIDs(for: pid)
    guard !ids.isEmpty else { return nil }
    let buttons = allStripButtons()
    // Prefer button inside the Stage Manager space matching our target display
    if let match = buttons.first(where: {
        $0.spaceFrame.intersects(screenRect) && !$0.windowIDs.isDisjoint(with: ids)
    }) {
        return match
    }
    return buttons.first(where: { !$0.windowIDs.isDisjoint(with: ids) })
}

func activeStagePIDs(in screenRect: CGRect) -> Set<pid_t> {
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

func isStripButtonVisible(_ rect: CGRect, in screenRect: CGRect) -> Bool {
    rect.width > 10 && rect.height > 10
        && rect.minX >= screenRect.minX + 8
        && rect.minX < screenRect.minX + 360
}

func waitForSettledStripButton(for pid: pid_t, in screenRect: CGRect, timeout: TimeInterval) -> CGRect? {
    let deadline = Date().addingTimeInterval(timeout)
    var lastRect: CGRect?
    while Date() < deadline {
        if let info = stripButton(for: pid, in: screenRect), isStripButtonVisible(info.rect, in: screenRect) {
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

func revealStripButton(for pid: pid_t, in screenRect: CGRect, activeWindows: [AXUIElement]) -> CGRect? {
    if let settled = waitForSettledStripButton(for: pid, in: screenRect, timeout: 0.25) {
        return settled
    }

    // Temporarily slide any active target window covering the left strip out of the way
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

    // Fallback (e.g. AutoHide=1 or another app covers the left edge): hover left screen edge
    let src = CGEventSource(stateID: .hidSystemState)
    let edgePoint = CGPoint(x: screenRect.minX + 1, y: screenRect.midY)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: edgePoint, mouseButton: .left)?
        .post(tap: .cghidEventTap)

    return waitForSettledStripButton(for: pid, in: screenRect, timeout: 1.2)
}

func shiftClick(at point: CGPoint, restoreCursorTo oldMouse: CGPoint?) {
    let src = CGEventSource(stateID: .hidSystemState)
    let shiftKeyCode: CGKeyCode = 56 // kVK_Shift (Left Shift)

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

func ensureReadyWindows(for targets: [AppTarget]) -> [(AppTarget, NSRunningApplication, AXUIElement)] {
    var needsWait = false

    var didUnhide = false
    for target in targets {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).first {
            if app.isHidden {
                app.unhide()
                didUnhide = true
            }
            if bestWindow(for: app) == nil {
                log("Reopening window for running app: \(target.label)")
                launchOrReopen(target, activates: false)
                needsWait = true
            }
        } else {
            log("Launching app: \(target.label)")
            launchOrReopen(target, activates: false)
            needsWait = true
        }
    }
    if didUnhide {
        Thread.sleep(forTimeInterval: 0.25)
    }

    if needsWait {
        let deadline = Date().addingTimeInterval(10.0)
        var activatedRetry = false
        while Date() < deadline {
            var allHaveWindows = true
            for target in targets {
                guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).first,
                      bestWindow(for: app) != nil else {
                    allHaveWindows = false
                    break
                }
            }
            if allHaveWindows { break }
            if !activatedRetry && Date().addingTimeInterval(7.0) > deadline {
                activatedRetry = true
                for target in targets {
                    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).first,
                       bestWindow(for: app) == nil {
                        launchOrReopen(target, activates: true)
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    var results: [(AppTarget, NSRunningApplication, AXUIElement)] = []
    var exitedFullScreen = false

    for target in targets {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).first,
              let win = bestWindow(for: app) else {
            log("Skipping unavailable target: \(target.label)")
            continue
        }
        if app.isHidden {
            app.unhide()
        }
        if axBool(win, kAXMinimizedAttribute as String) == true {
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            Thread.sleep(forTimeInterval: 0.2)
        }
        if axBool(win, "AXFullScreen") == true {
            AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, kCFBooleanFalse)
            exitedFullScreen = true
        }
        results.append((target, app, win))
    }

    if exitedFullScreen {
        Thread.sleep(forTimeInterval: 0.8)
    }

    return results
}

func applyRect(_ rect: CGRect, to win: AXUIElement) {
    let sz = rect.size
    let pt = rect.origin
    setAXSize(win, sz)
    setAXPoint(win, pt)
    setAXSize(win, sz)
    setAXPoint(win, pt)
}

func computeSlots(count: Int, in frame: CGRect) -> [CGRect] {
    guard count > 0 else { return [] }
    let baseW = floor(frame.width / CGFloat(count))
    let remainder = frame.width - baseW * CGFloat(count)
    var rects: [CGRect] = []
    var curX = frame.origin.x
    for i in 0..<count {
        let extra: CGFloat = (i == count / 2) ? remainder : 0
        let w = baseW + extra
        rects.append(CGRect(x: curX, y: frame.origin.y, width: w, height: frame.height))
        curX += w
    }
    return rects
}

func framesMatchSlots(_ frames: [CGRect], slots: [CGRect], tolerance: CGFloat = 35.0) -> Bool {
    guard frames.count == slots.count, !frames.isEmpty else { return false }
    for (frame, slot) in zip(frames, slots) {
        if abs(frame.minX - slot.minX) > tolerance
            || abs(frame.minY - slot.minY) > tolerance
            || abs(frame.width - slot.width) > tolerance
            || abs(frame.height - slot.height) > tolerance {
            return false
        }
    }
    return true
}

func resolveTwoColumnMode(forceTwo: Bool, forceThree: Bool, currentlyThreeColumn: Bool) -> Bool {
    if forceTwo { return true }
    if forceThree { return false }
    return currentlyThreeColumn
}

func mergeStageManagerGroup(
    ready: [(AppTarget, NSRunningApplication, AXUIElement)],
    slots: [CGRect],
    in screenRect: CGRect
) {
    // Move any target window located on another display onto the target display first
    for (idx, item) in ready.enumerated() {
        if let f = axFrame(item.2), !f.intersects(screenRect) {
            log("Moving \(item.0.label) onto target display first")
            applyRect(slots[idx], to: item.2)
        }
    }

    var active = activeStagePIDs(in: screenRect)
    if ready.allSatisfy({ active.contains($0.1.processIdentifier) }) {
        log("Stage Manager: all targets already in active stage")
        return
    }

    // Pick anchor (prefer one already on the active stage)
    var anchor = ready.first(where: { active.contains($0.1.processIdentifier) })
    if anchor == nil, let fallback = ready.last {
        log("Stage Manager: switching to anchor \(fallback.0.label)")
        bringAppToFront(fallback.1, window: fallback.2)
        Thread.sleep(forTimeInterval: 0.6)
        anchor = fallback
        active = activeStagePIDs(in: screenRect)
        log("Stage Manager: active after anchor switch = \(ready.filter { active.contains($0.1.processIdentifier) }.map { $0.0.label })")
        if ready.allSatisfy({ active.contains($0.1.processIdentifier) }) {
            log("Stage Manager: anchor brought all targets into active stage")
            return
        }
    }

    guard let anchorItem = anchor else { return }
    let savedCursor = CGEvent(source: nil)?.location

    for (idx, item) in ready.enumerated() {
        if active.contains(item.1.processIdentifier) { continue }
        log("Stage Manager: merging \(item.0.label) into active stage")

        // If target is not currently visible in the target display's Stage Manager strip,
        // briefly activate it and switch back to anchor so it becomes #1 in the strip.
        if stripButton(for: item.1.processIdentifier, in: screenRect) == nil {
            log("Stage Manager: promoting \(item.0.label) into strip recency list")
            bringAppToFront(item.1, window: item.2)
            Thread.sleep(forTimeInterval: 0.45)
            applyRect(slots[idx], to: item.2)
            Thread.sleep(forTimeInterval: 0.15)
            bringAppToFront(anchorItem.1, window: anchorItem.2)
            Thread.sleep(forTimeInterval: 0.6)
            active = activeStagePIDs(in: screenRect)
            if active.contains(item.1.processIdentifier) { continue }
        }

        for attempt in 1...2 {
            let currentActiveWins = ready
                .filter { active.contains($0.1.processIdentifier) }
                .map { $0.2 }

            if let btnRect = revealStripButton(for: item.1.processIdentifier, in: screenRect, activeWindows: currentActiveWins) {
                let clickPt = CGPoint(
                    x: btnRect.minX + min(btnRect.width * 0.45, 42.0),
                    y: btnRect.midY
                )
                log("Stage Manager: Shift-clicking \(item.0.label) strip button (attempt \(attempt)) rect=\(btnRect) pt=\(clickPt)")
                shiftClick(at: clickPt, restoreCursorTo: savedCursor)
                Thread.sleep(forTimeInterval: 0.65)
                active = activeStagePIDs(in: screenRect)
                log("Stage Manager: active after merge attempt \(attempt) = \(ready.filter { active.contains($0.1.processIdentifier) }.map { $0.0.label })")
                if active.contains(item.1.processIdentifier) {
                    break
                }
            } else {
                log("Stage Manager: could not reveal strip button for \(item.0.label) (attempt \(attempt))")
                break
            }
        }
    }
}

func isCurrentlyThreeColumnTiled(in screenRect: CGRect, stageManagerOn: Bool) -> Bool {
    let slots3 = computeSlots(count: targets.count, in: screenRect)
    let activePIDs = stageManagerOn ? activeStagePIDs(in: screenRect) : nil
    var frames: [CGRect] = []

    for target in targets {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleID).first,
              !app.isHidden,
              let win = bestWindow(for: app),
              let frame = axFrame(win) else {
            return false
        }
        if let active = activePIDs, !active.contains(app.processIdentifier) {
            return false
        }
        frames.append(frame)
    }

    return framesMatchSlots(frames, slots: slots3, tolerance: 35.0)
}

func runUnitTests() -> Int32 {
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

    // 1. Slot geometry (even division, remainder distribution, non-zero display origin)
    let slotsEven = computeSlots(count: 3, in: CGRect(x: 0, y: 25, width: 1920, height: 1055))
    check(slotsEven.count == 3, "computeSlots even count")
    check(slotsEven[0] == CGRect(x: 0, y: 25, width: 640, height: 1055), "computeSlots even col 0")
    check(slotsEven[1] == CGRect(x: 640, y: 25, width: 640, height: 1055), "computeSlots even col 1")
    check(slotsEven[2] == CGRect(x: 1280, y: 25, width: 640, height: 1055), "computeSlots even col 2")

    let slotsRem = computeSlots(count: 3, in: CGRect(x: 1512, y: 38, width: 2560, height: 1402))
    check(slotsRem.count == 3, "computeSlots remainder count")
    check(slotsRem[0].width == 853 && slotsRem[1].width == 854 && slotsRem[2].width == 853, "computeSlots remainder middle gets extra px")
    check(slotsRem[0].minX == 1512 && slotsRem[2].maxX == 1512 + 2560, "computeSlots remainder spans full width")

    let slots2 = computeSlots(count: 2, in: CGRect(x: -1920, y: 0, width: 1920, height: 1080))
    check(slots2.count == 2 && slots2[0].minX == -1920 && slots2[1].maxX == 0, "computeSlots negative-origin 2-col")
    check(computeSlots(count: 0, in: CGRect(x: 0, y: 0, width: 1000, height: 800)).isEmpty, "computeSlots zero count")

    // 2. Display selection (external >=24" preferred, --display override, fallback to widest)
    let laptopAndExternal = [
        ScreenCandidateInfo(name: "Built-in Retina Display", diagInches: 16.2, visWidth: 1728),
        ScreenCandidateInfo(name: "Studio Display", diagInches: 27.0, visWidth: 1600),
    ]
    check(selectTargetScreenIndex(from: laptopAndExternal) == 1, "selectTargetScreen prefers >=24\" external over built-in")
    check(selectTargetScreenIndex(from: laptopAndExternal, preferredDisplayName: "retina") == 0, "selectTargetScreen honors --display query")
    check(selectTargetScreenIndex(from: laptopAndExternal, preferredDisplayName: "NonExistent") == 1, "selectTargetScreen falls back when query misses")

    let dualExternal = [
        ScreenCandidateInfo(name: "Built-in Retina Display", diagInches: 14.2, visWidth: 1512),
        ScreenCandidateInfo(name: "27-inch Display", diagInches: 27.0, visWidth: 2560),
        ScreenCandidateInfo(name: "34-inch Ultrawide", diagInches: 34.0, visWidth: 3440),
    ]
    check(selectTargetScreenIndex(from: dualExternal) == 2, "selectTargetScreen chooses widest external monitor")

    let unknownSize = [
        ScreenCandidateInfo(name: "Small Virtual", diagInches: 0, visWidth: 1280),
        ScreenCandidateInfo(name: "Large Virtual", diagInches: 0, visWidth: 2560),
    ]
    check(selectTargetScreenIndex(from: unknownSize) == 1, "selectTargetScreen falls back to widest when physical size unavailable")
    check(selectTargetScreenIndex(from: []) == nil, "selectTargetScreen handles empty list")

    // 3. Stage Manager strip button visibility
    let screen = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
    check(isStripButtonVisible(CGRect(x: 1540, y: 300, width: 120, height: 90), in: screen), "strip button visible inside left band")
    check(!isStripButtonVisible(CGRect(x: 1515, y: 300, width: 120, height: 90), in: screen), "strip button clipped at left edge rejected")
    check(!isStripButtonVisible(CGRect(x: 1950, y: 300, width: 120, height: 90), in: screen), "strip button too far right rejected")
    check(!isStripButtonVisible(CGRect(x: 1540, y: 300, width: 8, height: 90), in: screen), "tiny strip button rejected")

    // 4. Three-column detection & mode toggle state machine
    let jittered = [
        CGRect(x: 10, y: 28, width: 630, height: 1045),
        CGRect(x: 645, y: 25, width: 635, height: 1055),
        CGRect(x: 1275, y: 30, width: 640, height: 1050),
    ]
    check(framesMatchSlots(jittered, slots: slotsEven, tolerance: 35.0), "framesMatchSlots accepts frames within tolerance")
    let shifted = [
        CGRect(x: 80, y: 25, width: 640, height: 1055),
        slotsEven[1],
        slotsEven[2],
    ]
    check(!framesMatchSlots(shifted, slots: slotsEven, tolerance: 35.0), "framesMatchSlots rejects out-of-tolerance frames")
    check(!framesMatchSlots(Array(slotsEven.prefix(2)), slots: slotsEven), "framesMatchSlots rejects count mismatch")

    check(resolveTwoColumnMode(forceTwo: true, forceThree: false, currentlyThreeColumn: false) == true, "resolveTwoColumnMode --2 forces 2-col")
    check(resolveTwoColumnMode(forceTwo: false, forceThree: true, currentlyThreeColumn: true) == false, "resolveTwoColumnMode --3 forces 3-col")
    check(resolveTwoColumnMode(forceTwo: false, forceThree: false, currentlyThreeColumn: true) == true, "resolveTwoColumnMode auto toggles 3->2")
    check(resolveTwoColumnMode(forceTwo: false, forceThree: false, currentlyThreeColumn: false) == false, "resolveTwoColumnMode auto defaults to 3-col")

    // 5. CLI option parsing
    let parsed1 = parseCLIOptions(["AITrioTile", "--verbose", "--display", "Studio Display", "--2"])
    check(parsed1.verbose && parsed1.forceTwoColumns && !parsed1.forceThreeColumns && parsed1.displayQuery == "Studio Display", "parseCLIOptions space-separated --display")
    let parsed2 = parseCLIOptions(["AITrioTile", "--display=DELL", "--3", "--unit-test"])
    check(parsed2.displayQuery == "DELL" && parsed2.forceThreeColumns && parsed2.runUnitTests, "parseCLIOptions equals-style --display")

    print("Unit tests: \(passed) passed, \(failed) failed")
    return failed == 0 ? 0 : 1
}

// Main entry
if cliOptions.showHelp {
    printUsage()
    exit(0)
}

if cliOptions.runUnitTests {
    exit(runUnitTests())
}

guard ensureAccessibilityPermission() else {
    exit(0)
}

guard let (_, screenRect) = findTargetScreenFrameAX(preferredDisplayName: cliOptions.displayQuery) else {
    exit(1)
}

let stageManagerOn = UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false

let useTwoColumns = resolveTwoColumnMode(
    forceTwo: cliOptions.forceTwoColumns,
    forceThree: cliOptions.forceThreeColumns,
    currentlyThreeColumn: isCurrentlyThreeColumnTiled(in: screenRect, stageManagerOn: stageManagerOn)
)

log("Mode: \(useTwoColumns ? "2-column (Codex + Antigravity)" : "3-column (Codex + Gemini + Antigravity)")")

if useTwoColumns {
    if let geminiApp = NSRunningApplication.runningApplications(withBundleIdentifier: geminiTarget.bundleID).first {
        log("Hiding Gemini for 2-column mode")
        geminiApp.hide()
        Thread.sleep(forTimeInterval: 0.15)
    }
}

let activeTargets = useTwoColumns ? twoColumnTargets : targets
let ready = ensureReadyWindows(for: activeTargets)
guard !ready.isEmpty else {
    exit(1)
}

let slots = computeSlots(count: ready.count, in: screenRect)

if stageManagerOn {
    mergeStageManagerGroup(ready: ready, slots: slots, in: screenRect)
}

for (idx, item) in ready.enumerated() {
    applyRect(slots[idx], to: item.2)
}

if !stageManagerOn {
    for item in ready {
        bringAppToFront(item.1, window: item.2)
    }
} else {
    for item in ready {
        AXUIElementPerformAction(item.2, kAXRaiseAction as CFString)
    }
}

if verbose {
    Thread.sleep(forTimeInterval: 0.25)
    let finalActive = activeStagePIDs(in: screenRect)
    for item in ready {
        let p = axPoint(item.2, kAXPositionAttribute as String) ?? .zero
        let s = axSize(item.2, kAXSizeAttribute as String) ?? .zero
        let onStage = finalActive.contains(item.1.processIdentifier)
        print("\(item.0.label) | onStage=\(onStage) | pos:(\(Int(p.x)),\(Int(p.y))) size:\(Int(s.width))x\(Int(s.height))")
    }
    if useTwoColumns,
       let geminiApp = NSRunningApplication.runningApplications(withBundleIdentifier: geminiTarget.bundleID).first {
        print("Gemini | onStage=\(finalActive.contains(geminiApp.processIdentifier)) | isHidden=\(geminiApp.isHidden)")
    }
}
