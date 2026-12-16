import AITileCore
import AppKit
import CoreGraphics
import Foundation

enum RunningWindowState: Int, Hashable, Sendable, Comparable {
    case onScreen = 0
    case openWindow = 1
    case noWindow = 2

    static func < (lhs: RunningWindowState, rhs: RunningWindowState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var shortLabel: String {
        switch self {
        case .onScreen: return "当前桌面"
        case .openWindow: return "已有窗口"
        case .noWindow: return "无窗口"
        }
    }
}

struct RunningAppItem: Identifiable, Hashable, Sendable {
    var id: String { bundleID }
    let label: String
    let bundleID: String
    let path: String
    let windowState: RunningWindowState

    var binding: AppBinding {
        AppBinding(label: label, bundleID: bundleID, fallbackPath: path)
    }
}

struct DiscoveredApp: Identifiable, Hashable, Sendable {
    var id: String { bundleID }
    let label: String
    let bundleID: String
    let path: String
    let isRunning: Bool

    var binding: AppBinding {
        AppBinding(label: label, bundleID: bundleID, fallbackPath: path)
    }
}

enum InstalledAppsCatalog {
    private struct RawRunningApp: Sendable {
        let bundleID: String
        let pid: pid_t
        let localizedName: String?
        let bundleURL: URL?
    }

    private struct CachedURLEntry {
        let url: URL?
        let cachedAt: CFAbsoluteTime
    }

    private static let discoveryQueue = DispatchQueue(
        label: "io.github.hongtang-me.ai-trio-tile.app-discovery",
        qos: .userInitiated
    )
    private static let negativeURLCacheTTL: CFAbsoluteTime = 30.0
    private static let discoveredAppsCacheTTL: CFAbsoluteTime = 60.0

    @MainActor private static var iconCache: [String: NSImage] = [:]
    @MainActor private static var resolvedURLCache: [String: CachedURLEntry] = [:]
    @MainActor private static var bindingCache: [String: AppBinding] = [:]
    @MainActor private static var cachedAppsList: [DiscoveredApp]?
    @MainActor private static var cachedAppsTimestamp: CFAbsoluteTime = 0
    @MainActor private static let fallbackIconImage: NSImage = {
        if let sym = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: "应用") {
            return sym
        }
        let raw = NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Terminal.app")
        return makeDownsampledIcon(from: raw, pointSize: 32, scale: 2.0)
    }()

    // MARK: - Snapshot & Async Running App Discovery

    @MainActor
    private static func snapshotRunningRegularApps() -> [RawRunningApp] {
        let selfBundleID = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty,
                  bundleID != selfBundleID else {
                return nil
            }
            return RawRunningApp(
                bundleID: bundleID,
                pid: app.processIdentifier,
                localizedName: app.localizedName,
                bundleURL: app.bundleURL
            )
        }
    }

    private static func buildRunningApps(from rawApps: [RawRunningApp]) -> [RunningAppItem] {
        var onScreenPIDs = Set<pid_t>()
        var openWindowPIDs = Set<pid_t>()

        if let winList = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in winList {
                guard (w[kCGWindowLayer as String] as? Int) == 0,
                      let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      let bounds = w[kCGWindowBounds as String] as? [String: Any],
                      let width = (bounds["Width"] as? NSNumber)?.doubleValue,
                      let height = (bounds["Height"] as? NSNumber)?.doubleValue,
                      width >= 200, height >= 160 else {
                    continue
                }
                openWindowPIDs.insert(pid)
                if (w[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true {
                    onScreenPIDs.insert(pid)
                }
            }
        }

        var byBundleID: [String: RunningAppItem] = [:]
        for app in rawApps {
            let state: RunningWindowState
            if onScreenPIDs.contains(app.pid) {
                state = .onScreen
            } else if openWindowPIDs.contains(app.pid) {
                state = .openWindow
            } else {
                state = .noWindow
            }

            if let existing = byBundleID[app.bundleID], existing.windowState <= state {
                continue
            }

            let path = app.bundleURL?.path
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)?.path
                ?? ""
            let name = friendlyDisplayName(
                bundleID: app.bundleID,
                localizedName: app.localizedName,
                bundleURL: app.bundleURL
            )
            byBundleID[app.bundleID] = RunningAppItem(
                label: name,
                bundleID: app.bundleID,
                path: path,
                windowState: state
            )
        }

        return byBundleID.values.sorted { a, b in
            if a.windowState != b.windowState { return a.windowState < b.windowState }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }
    }

    /// Synchronous running app list (used by headless/preview helpers).
    @MainActor
    static func discoverRunningApps() -> [RunningAppItem] {
        let raw = snapshotRunningRegularApps()
        let items = buildRunningApps(from: raw)
        seedURLCache(from: items)
        return items
    }

    /// Runs `CGWindowListCopyWindowInfo` and sorting off the main thread so opening the inline
    /// running-app picker never blocks a 160Hz UI frame.
    @MainActor
    static func discoverRunningAppsAsync(completion: @escaping @MainActor ([RunningAppItem]) -> Void) {
        let raw = snapshotRunningRegularApps()
        discoveryQueue.async {
            let items = buildRunningApps(from: raw)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    seedURLCache(from: items)
                    completion(items)
                }
            }
        }
    }

    // MARK: - Installed App Discovery (Cached + Async)

    @MainActor
    static func cachedDiscoveredAppsSnapshot(maxAge: CFAbsoluteTime = discoveredAppsCacheTTL) -> [DiscoveredApp]? {
        guard let cached = cachedAppsList else { return nil }
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let updated = cached.map { app in
            DiscoveredApp(
                label: app.label,
                bundleID: app.bundleID,
                path: app.path,
                isRunning: runningIDs.contains(app.bundleID)
            )
        }.sorted { a, b in
            if a.isRunning != b.isRunning { return a.isRunning }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }
        let age = CFAbsoluteTimeGetCurrent() - cachedAppsTimestamp
        return age <= maxAge ? updated : nil
    }

    /// Returns running regular apps + installed macOS apps from standard Applications folders,
    /// deduplicated by Bundle ID with running apps prioritized.
    @MainActor
    static func discoverApps() -> [DiscoveredApp] {
        let raw = snapshotRunningRegularApps()
        let selfBundleID = Bundle.main.bundleIdentifier
        let apps = buildInstalledApps(from: raw, selfBundleID: selfBundleID)
        cachedAppsList = apps
        cachedAppsTimestamp = CFAbsoluteTimeGetCurrent()
        seedURLCache(from: apps)
        return apps
    }

    /// Scans `/Applications`, `~/Applications`, and `/System/Applications` off the main thread
    /// and caches the result in memory to eliminate the ~1.2s main-thread freeze in `AppPickerSheet`.
    @MainActor
    static func discoverAppsAsync(
        forceRefresh: Bool = false,
        completion: @escaping @MainActor ([DiscoveredApp]) -> Void
    ) {
        if !forceRefresh, let cached = cachedDiscoveredAppsSnapshot() {
            completion(cached)
            return
        }
        let raw = snapshotRunningRegularApps()
        let selfBundleID = Bundle.main.bundleIdentifier
        discoveryQueue.async {
            let apps = buildInstalledApps(from: raw, selfBundleID: selfBundleID)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    cachedAppsList = apps
                    cachedAppsTimestamp = CFAbsoluteTimeGetCurrent()
                    seedURLCache(from: apps)
                    completion(apps)
                }
            }
        }
    }

    private static func buildInstalledApps(from rawApps: [RawRunningApp], selfBundleID: String?) -> [DiscoveredApp] {
        var byBundleID: [String: DiscoveredApp] = [:]

        // 1. Running regular applications first
        for app in rawApps {
            let path = app.bundleURL?.path
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)?.path
                ?? ""
            let name = friendlyDisplayName(
                bundleID: app.bundleID,
                localizedName: app.localizedName,
                bundleURL: app.bundleURL
            )
            byBundleID[app.bundleID] = DiscoveredApp(
                label: name,
                bundleID: app.bundleID,
                path: path,
                isRunning: true
            )
        }

        // 2. Scan standard Applications folders (shallow depth 2 to cover subfolders like Utilities)
        let roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        ]

        let fm = FileManager.default
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for item in items {
                if item.pathExtension.lowercased() == "app" {
                    registerApp(at: item, selfBundleID: selfBundleID, into: &byBundleID)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if let subItems = try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    ) {
                        for sub in subItems where sub.pathExtension.lowercased() == "app" {
                            registerApp(at: sub, selfBundleID: selfBundleID, into: &byBundleID)
                        }
                    }
                }
            }
        }

        return byBundleID.values.sorted { a, b in
            if a.isRunning != b.isRunning { return a.isRunning }
            return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
        }
    }

    static func appFromBundleURL(_ url: URL) -> DiscoveredApp? {
        guard let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty else {
            return nil
        }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let label = friendlyDisplayName(bundleID: bundleID, localizedName: nil, bundleURL: url)
        return DiscoveredApp(label: label, bundleID: bundleID, path: url.path, isRunning: running)
    }

    private static func registerApp(at url: URL, selfBundleID: String?, into map: inout [String: DiscoveredApp]) {
        guard let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty else {
            return
        }
        if let selfBundleID, bundleID == selfBundleID { return }
        if map[bundleID] != nil { return }
        let label = friendlyDisplayName(bundleID: bundleID, localizedName: nil, bundleURL: url)
        map[bundleID] = DiscoveredApp(
            label: label,
            bundleID: bundleID,
            path: url.path,
            isRunning: false
        )
    }

    private static func friendlyDisplayName(bundleID: String, localizedName: String?, bundleURL: URL?) -> String {
        // Explicit friendly names for well-known apps whose bundle filename differs from product name
        if bundleID == AppBinding.codex.bundleID { return "Codex" }
        if bundleID == AppBinding.douyin.bundleID { return "抖音" }
        if bundleID == AppBinding.antigravity.bundleID { return "Antigravity" }
        if bundleID == AppBinding.orca.bundleID { return "Orca" }
        if bundleID == AppBinding.gemini.bundleID { return "Gemini" }

        if let name = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let url = bundleURL, let bundle = Bundle(url: url) {
            if let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !display.isEmpty {
                return display
            }
            if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
                return name
            }
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID
    }

    // MARK: - In-Memory URL & Pre-Downsampled Icon Cache (64x64 px / 32pt@2x Singletons)

    @MainActor
    private static func cacheKey(for binding: AppBinding) -> String {
        binding.bundleID.isEmpty ? binding.fallbackPath : binding.bundleID
    }

    @MainActor
    private static func seedURLCache(from items: [RunningAppItem]) {
        let now = CFAbsoluteTimeGetCurrent()
        for item in items where !item.bundleID.isEmpty && !item.path.isEmpty {
            if resolvedURLCache[item.bundleID]?.url == nil {
                resolvedURLCache[item.bundleID] = CachedURLEntry(
                    url: URL(fileURLWithPath: item.path),
                    cachedAt: now
                )
            }
        }
    }

    @MainActor
    private static func seedURLCache(from apps: [DiscoveredApp]) {
        let now = CFAbsoluteTimeGetCurrent()
        for app in apps where !app.bundleID.isEmpty && !app.path.isEmpty {
            if resolvedURLCache[app.bundleID]?.url == nil {
                resolvedURLCache[app.bundleID] = CachedURLEntry(
                    url: URL(fileURLWithPath: app.path),
                    cachedAt: now
                )
            }
        }
    }

    /// Invalidates cached missing-app entries (e.g. when a newly installed app launches).
    @MainActor
    static func invalidateMissingEntry(for bundleID: String) {
        guard !bundleID.isEmpty else { return }
        if let entry = resolvedURLCache[bundleID], entry.url == nil {
            resolvedURLCache.removeValue(forKey: bundleID)
            iconCache.removeValue(forKey: bundleID)
            bindingCache.removeValue(forKey: bundleID)
        }
    }

    @MainActor
    static func invalidateAppDiscoveryCache() {
        cachedAppsList = nil
        cachedAppsTimestamp = 0
    }

    /// Fast, zero-disk-scan `AppBinding` resolution for a `bundleID` referenced by `HabitEngine`.
    /// Checks memory cache, well-known defaults, saved presets, running apps, cached discovery list,
    /// and memoized LaunchServices URL lookup so Popover rendering stays strictly < 1 ms.
    @MainActor
    static func resolveAppBinding(bundleID: String, knownPresets: [TilePreset] = []) -> AppBinding {
        if let cached = bindingCache[bundleID] {
            return cached
        }

        let wellKnown: [AppBinding] = [.douyin, .codex, .antigravity, .orca, .gemini]
        if let hit = wellKnown.first(where: { $0.bundleID == bundleID }) {
            bindingCache[bundleID] = hit
            return hit
        }

        for preset in knownPresets {
            for slot in preset.slots {
                if let app = slot.app, app.bundleID == bundleID {
                    bindingCache[bundleID] = app
                    return app
                }
            }
        }

        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            let path = running.bundleURL?.path ?? ""
            let name = friendlyDisplayName(
                bundleID: bundleID,
                localizedName: running.localizedName,
                bundleURL: running.bundleURL
            )
            let resolved = AppBinding(label: name, bundleID: bundleID, fallbackPath: path)
            bindingCache[bundleID] = resolved
            return resolved
        }

        if let discovered = cachedAppsList?.first(where: { $0.bundleID == bundleID }) {
            let binding = discovered.binding
            bindingCache[bundleID] = binding
            return binding
        }

        let probe = AppBinding(label: bundleID, bundleID: bundleID, fallbackPath: "")
        if let url = cachedResolvedAppURL(for: probe) {
            let name = friendlyDisplayName(bundleID: bundleID, localizedName: nil, bundleURL: url)
            let resolved = AppBinding(label: name, bundleID: bundleID, fallbackPath: url.path)
            bindingCache[bundleID] = resolved
            return resolved
        }

        let shortName = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        let fallback = AppBinding(label: shortName, bundleID: bundleID, fallbackPath: "")
        bindingCache[bundleID] = fallback
        return fallback
    }

    @MainActor
    static func cachedResolvedAppURL(for binding: AppBinding) -> URL? {
        let key = cacheKey(for: binding)
        let now = CFAbsoluteTimeGetCurrent()
        if let entry = resolvedURLCache[key] {
            if let url = entry.url {
                return url
            }
            if (now - entry.cachedAt) < negativeURLCacheTTL {
                return nil
            }
        }
        let resolved = AccessibilityEngine.resolvedAppURL(for: binding)
        resolvedURLCache[key] = CachedURLEntry(url: resolved, cachedAt: now)
        return resolved
    }

    /// Returns a stable, pre-downsampled `64×64` px (`32pt@2x`) `NSImage` singleton for `binding`.
    /// Guarantees identical object identity across SwiftUI body evaluations so SwiftUI never
    /// re-decodes 1024px `.icns` bitmaps or re-uploads GPU textures on hover/drag frames.
    @MainActor
    static func icon(for binding: AppBinding) -> NSImage {
        let key = cacheKey(for: binding)
        if let cached = iconCache[key] {
            return cached
        }
        guard let url = cachedResolvedAppURL(for: binding) else {
            return fallbackIconImage
        }
        let raw = NSWorkspace.shared.icon(forFile: url.path)
        let downsampled = makeDownsampledIcon(from: raw, pointSize: 32, scale: 2.0)
        iconCache[key] = downsampled
        return downsampled
    }

    private static func makeDownsampledIcon(from source: NSImage, pointSize: CGFloat, scale: CGFloat) -> NSImage {
        let pixelSize = max(Int(round(pointSize * scale)), 16)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return source
        }
        rep.size = NSSize(width: pointSize, height: pointSize)

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            ctx.imageInterpolation = .high
            NSGraphicsContext.current = ctx
            source.draw(
                in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                from: .zero,
                operation: .copy,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: NSSize(width: pointSize, height: pointSize))
        out.addRepresentation(rep)
        return out
    }
}
