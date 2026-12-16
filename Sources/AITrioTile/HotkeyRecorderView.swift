import AITileCore
import AppKit
import SwiftUI

@MainActor
private final class HotkeyRecorderState: ObservableObject {
    @Published var isRecording = false
    private var monitor: Any?

    func start(onChange: @escaping @MainActor (HotkeyCombo?) -> Void) {
        stop()
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let keyCode = UInt32(event.keyCode)
            if keyCode == 53 {
                self.stop()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if (keyCode == 51 || keyCode == 117) && flags.isEmpty {
                self.stop()
                onChange(nil)
                return nil
            }
            let hasPrimaryModifier = flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
            guard hasPrimaryModifier else {
                NSSound.beep()
                return nil
            }
            let carbonMods = GlobalHotkeyManager.carbonModifiers(from: flags)
            let display = GlobalHotkeyManager.displayString(keyCode: keyCode, modifiers: carbonMods)
            let newCombo = HotkeyCombo(keyCode: keyCode, modifiers: carbonMods, displayString: display)
            self.stop()
            onChange(newCombo)
            return nil
        }
    }

    func stop() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

struct HotkeyRecorderView: View {
    let scopeID: String
    let combo: HotkeyCombo?
    let placeholder: String
    var onChange: @MainActor (HotkeyCombo?) -> Void

    @StateObject private var recorder = HotkeyRecorderState()

    init(
        scopeID: String = "",
        combo: HotkeyCombo?,
        placeholder: String = "点击录制快捷键",
        onChange: @escaping @MainActor (HotkeyCombo?) -> Void
    ) {
        self.scopeID = scopeID
        self.combo = combo
        self.placeholder = placeholder
        self.onChange = onChange
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if recorder.isRecording {
                    recorder.stop()
                } else {
                    recorder.start(onChange: onChange)
                }
            } label: {
                HStack(spacing: 5) {
                    if recorder.isRecording {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                        Text("按下组合键… (Esc 取消)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    } else if let combo {
                        Text(combo.displayString)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                    } else {
                        Text(placeholder)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(minWidth: 132)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(recorder.isRecording ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(
                            recorder.isRecording ? Color.accentColor : Color(nsColor: .separatorColor),
                            lineWidth: recorder.isRecording ? 1.5 : 1
                        )
                )
            }
            .buttonStyle(.plain)

            if combo != nil && !recorder.isRecording {
                Button {
                    onChange(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除快捷键")
                .accessibilityLabel("清除快捷键")
            }
        }
        .onChange(of: scopeID) { _ in
            recorder.stop()
        }
        .onDisappear {
            recorder.stop()
        }
    }
}
