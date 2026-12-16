import AITileCore
import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class GlobalHotkeyManager {
    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [UInt32: EventHotKeyRef] = [:]
    private var actionsByID: [UInt32: @MainActor () -> Void] = [:]
    private let signature: OSType = 0x4149544C // 'AITL'

    private(set) var lastRegistrationError: String?

    init() {
        installHandlerIfNeeded()
    }

    func shutdown() {
        unregisterAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return status }
            let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            let id = hotKeyID.id
            Task { @MainActor in
                manager.handleHotKey(id: id)
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
    }

    private func handleHotKey(id: UInt32) {
        actionsByID[id]?()
    }

    func unregisterAll() {
        for ref in registeredRefs.values {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        actionsByID.removeAll()
        lastRegistrationError = nil
    }

    @discardableResult
    func register(
        globalHotkey: HotkeyCombo?,
        onGlobalTrigger: @escaping @MainActor () -> Void,
        presetHotkeys: [(UUID, HotkeyCombo)],
        onPresetTrigger: @escaping @MainActor (UUID) -> Void
    ) -> Bool {
        unregisterAll()
        var allSucceeded = true
        var errors: [String] = []

        if let combo = globalHotkey {
            if !registerSingle(id: 1, combo: combo, action: onGlobalTrigger) {
                allSucceeded = false
                errors.append("全局快捷键 \(combo.displayString) 注册失败（可能被其他应用占用）")
            }
        }

        var nextID: UInt32 = 100
        for (presetID, combo) in presetHotkeys {
            if let global = globalHotkey, global.keyCode == combo.keyCode && global.modifiers == combo.modifiers {
                errors.append("场景快捷键 \(combo.displayString) 与全局快捷键冲突")
                allSucceeded = false
                continue
            }
            let currentID = nextID
            nextID += 1
            if !registerSingle(id: currentID, combo: combo, action: { onPresetTrigger(presetID) }) {
                allSucceeded = false
                errors.append("场景快捷键 \(combo.displayString) 注册失败")
            }
        }

        lastRegistrationError = errors.isEmpty ? nil : errors.joined(separator: "；")
        return allSucceeded
    }

    private func registerSingle(
        id: UInt32,
        combo: HotkeyCombo,
        action: @escaping @MainActor () -> Void
    ) -> Bool {
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard status == noErr, let ref = hotKeyRef else {
            return false
        }
        registeredRefs[id] = ref
        actionsByID[id] = action
        return true
    }

    // MARK: Modifier & KeyCode Formatting Helpers

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= HotkeyCombo.cmdMask }
        if flags.contains(.option) { mask |= HotkeyCombo.optionMask }
        if flags.contains(.control) { mask |= HotkeyCombo.controlMask }
        if flags.contains(.shift) { mask |= HotkeyCombo.shiftMask }
        return mask
    }

    static func displayString(keyCode: UInt32, modifiers: UInt32) -> String {
        var parts = ""
        if (modifiers & HotkeyCombo.controlMask) != 0 { parts += "⌃" }
        if (modifiers & HotkeyCombo.optionMask) != 0 { parts += "⌥" }
        if (modifiers & HotkeyCombo.shiftMask) != 0 { parts += "⇧" }
        if (modifiers & HotkeyCombo.cmdMask) != 0 { parts += "⌘" }
        parts += keyName(for: keyCode)
        return parts
    }

    static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
            27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
            36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space", 50: "`",
            96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
            103: "F11", 109: "F10", 111: "F12", 118: "F4", 120: "F2", 122: "F1",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return map[keyCode] ?? "Key(\(keyCode))"
    }
}
