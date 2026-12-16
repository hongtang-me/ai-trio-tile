import AITileCore
import AppKit
import SwiftUI

final class SettingsWindowState: ObservableObject {
    @Published var initialSlotToEdit: SlotRole?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let reopenNotificationName = Notification.Name("io.github.hongtang-me.ai-trio-tile.reopen")

    let coordinator = TilingCoordinator()
    private let settingsState = SettingsWindowState()

    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var settingsWindow: NSWindow?
    private var workspaceObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()
        setupPopover()
        setupObservers()

        coordinator.onActivePresetChanged = { [weak self] preset in
            self?.updateStatusItemIcon(for: preset.layoutMode)
        }
        updateStatusItemIcon(for: coordinator.activePreset.layoutMode)
        writeLaunchDiagnosticLog()

        // Pre-warm pre-downsampled 64x64 icon cache for the active preset so even the very first
        // popover open is 100% cache-hit with zero LaunchServices/IconServices stall.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for slot in self.coordinator.activePreset.slots {
                if let app = slot.app {
                    _ = InstalledAppsCatalog.icon(for: app)
                }
            }
        }
    }

    private func writeLaunchDiagnosticLog() {
        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        let logFile = logDir.appendingPathComponent("AITrioTile.log")
        let disp = coordinator.activeResolvedDisplay?.screen.name ?? "none"
        let hotKeyStr = coordinator.config.globalHotkey?.displayString ?? "none"
        let hkErr = coordinator.hotkeyError ?? "ok"
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] launched pid=\(ProcessInfo.processInfo.processIdentifier) bundle=\(Bundle.main.bundleIdentifier ?? "nil") axTrusted=\(coordinator.axTrusted) preset=\(coordinator.activePreset.name) display=\(disp) screens=\(coordinator.screens.count) hotkey=\(hotKeyStr) hotkeyStatus=\(hkErr) statusItemReady=\(statusItem?.button != nil)\n"
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logFile.path),
               let handle = try? FileHandle(forWritingTo: logFile) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: logFile, options: [.atomic])
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
        coordinator.hotkeyManager.shutdown()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    // MARK: - Status Item & Popover

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "AI分屏 — 左键打开四分屏面板，右键快速菜单"
    }

    private func updateStatusItemIcon(for mode: LayoutMode) {
        guard let button = statusItem?.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: "AI分屏")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        let rootView = MenuBarPopoverView(
            coordinator: coordinator,
            onOpenSettings: { [weak self] slotToEdit in
                self?.closePopover()
                self?.openSettingsWindow(initialSlot: slotToEdit)
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp {
            closePopover()
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        coordinator.refreshLightweightState()
        if !popover.isShown {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
        activateApp()
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func showContextMenu() {
        coordinator.refreshLightweightState()
        let menu = NSMenu()

        let active = coordinator.activePreset
        let hotkeySuffix = coordinator.config.globalHotkey.map { "  (\($0.displayString))" } ?? ""
        let tileTitle = "立即排布「\(active.name)」\(hotkeySuffix)"
        let tileItem = NSMenuItem(title: tileTitle, action: #selector(menuTileActive), keyEquivalent: "")
        tileItem.target = self
        menu.addItem(tileItem)

        menu.addItem(.separator())

        let presetsItem = NSMenuItem(title: "切换场景预设", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for preset in coordinator.config.presets {
            let item = NSMenuItem(title: "\(preset.name)（\(preset.layoutMode.shortName)）", action: #selector(menuSelectPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id.uuidString
            item.state = (preset.id == coordinator.config.activePresetID) ? .on : .off
            sub.addItem(item)
        }
        presetsItem.submenu = sub
        menu.addItem(presetsItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置与场景管理…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 AI分屏", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuTileActive() {
        coordinator.tileActivePreset()
    }

    @objc private func menuSelectPreset(_ sender: NSMenuItem) {
        guard let str = sender.representedObject as? String,
              let id = UUID(uuidString: str) else { return }
        coordinator.selectPreset(id)
        coordinator.tileActivePreset()
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow(initialSlot: nil)
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - Settings Window

    func openSettingsWindow(initialSlot: SlotRole? = nil) {
        settingsState.initialSlotToEdit = initialSlot

        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            activateApp()
            return
        }

        let binding = Binding<SlotRole?>(
            get: { [weak self] in self?.settingsState.initialSlotToEdit },
            set: { [weak self] in self?.settingsState.initialSlotToEdit = $0 }
        )

        let rootView = SettingsWindowView(coordinator: coordinator, initialSlotToEdit: binding)
        let hosting = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hosting)
        window.title = "AI分屏 — 偏好设置与场景管理"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 860, height: 660))
        window.minSize = NSSize(width: 780, height: 560)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self

        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        activateApp()
    }

    private func activateApp() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - System Observers

    private func setupObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChangeNotification),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        let wsCenter = NSWorkspace.shared.notificationCenter
        let launchObs = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                if let bundleID {
                    self?.coordinator.handleApplicationLaunched(bundleID: bundleID)
                }
            }
        }
        let termObs = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.coordinator.handleApplicationTerminated()
            }
        }
        let activateObs = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let bundleID = app?.bundleIdentifier, let pid = app?.processIdentifier else { return }
            Task { @MainActor [weak self] in
                self?.coordinator.handleApplicationActivated(bundleID: bundleID, pid: pid)
            }
        }
        workspaceObservers = [launchObs, termObs, activateObs]

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleRemoteReopenNotification),
            name: Self.reopenNotificationName,
            object: nil
        )
    }

    @objc private func handleScreenChangeNotification() {
        coordinator.handleScreenParametersChanged()
    }

    @objc private func handleRemoteReopenNotification() {
        showPopover()
    }
}
