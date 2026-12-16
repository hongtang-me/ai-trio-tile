import AITileCore
import AppKit
import Foundation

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
    /// Returns running regular apps + installed macOS apps from standard Applications folders,
    /// deduplicated by Bundle ID with running apps prioritized.
    static func discoverApps() -> [DiscoveredApp] {
        var byBundleID: [String: DiscoveredApp] = [:]

        // 1. Running regular applications first
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
        for app in running {
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { continue }
            let path = app.bundleURL?.path
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path
                ?? ""
            let name = friendlyDisplayName(
                bundleID: bundleID,
                localizedName: app.localizedName,
                bundleURL: app.bundleURL
            )
            byBundleID[bundleID] = DiscoveredApp(
                label: name,
                bundleID: bundleID,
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
                    registerApp(at: item, into: &byBundleID)
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if let subItems = try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles]
                    ) {
                        for sub in subItems where sub.pathExtension.lowercased() == "app" {
                            registerApp(at: sub, into: &byBundleID)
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

    private static func registerApp(at url: URL, into map: inout [String: DiscoveredApp]) {
        guard let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              !bundleID.isEmpty else {
            return
        }
        // Skip self
        if bundleID == Bundle.main.bundleIdentifier { return }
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

    @MainActor
    static func icon(for binding: AppBinding) -> NSImage {
        if let url = AccessibilityEngine.resolvedAppURL(for: binding) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app.dashed", accessibilityDescription: binding.label)
            ?? NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Terminal.app")
    }
}
