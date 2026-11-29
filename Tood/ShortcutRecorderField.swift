import Carbon.HIToolbox
import AppKit
import SwiftUI

/// Click, then press a key combo (must include at least one modifier) to
/// set a global shortcut. Escape cancels. Captures through a local NSEvent
/// monitor rather than `.onKeyPress` — SwiftUI reports the *composed*
/// character (⌥S arrives as "ß"), which made most Option combos
/// unrecordable and left the field stuck on "Press keys…"; NSEvent's
/// `keyCode` is the raw Carbon virtual keycode this needs anyway.
struct ShortcutRecorderField: View {
    @Binding var combo: KeyCombo
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            isRecording ? stopRecording() : startRecording()
        } label: {
            Text(isRecording ? "Press keys…" : combo.displayString)
                .frame(minWidth: 130)
                .foregroundStyle(isRecording ? .secondary : .primary)
        }
        .buttonStyle(.bordered)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        guard monitor == nil else { return }
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            var mods: UInt32 = 0
            if event.modifierFlags.contains(.command) { mods |= UInt32(cmdKey) }
            if event.modifierFlags.contains(.option) { mods |= UInt32(optionKey) }
            if event.modifierFlags.contains(.control) { mods |= UInt32(controlKey) }
            if event.modifierFlags.contains(.shift) { mods |= UInt32(shiftKey) }
            let keyCode = UInt32(event.keyCode)
            // Swallow (but don't accept) anything without a modifier or
            // outside the recordable set, so stray keys neither beep nor
            // leak into the window while the field is armed.
            guard mods != 0, KeyCombo.isRecordable(keyCode) else { return nil }
            combo = KeyCombo(keyCode: keyCode, modifiers: mods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}
