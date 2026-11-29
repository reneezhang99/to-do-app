import Carbon.HIToolbox
import AppKit
import Observation

/// Registers the two configurable global shortcuts (show active sticky, new
/// sticky) using the Carbon Event Manager's hotkey APIs — still the standard
/// way to get a system-wide shortcut in an AppKit app, works while sandboxed,
/// and (unlike an `NSEvent` global monitor) needs no Accessibility/Input
/// Monitoring permission, since it's registering the app's own response to a
/// key combo rather than observing other apps' keystrokes.
@MainActor
@Observable
final class GlobalHotKeyManager {
    static let shared = GlobalHotKeyManager()

    @ObservationIgnored var onShowSticky: (() -> Void)?
    @ObservationIgnored var onNewSticky: (() -> Void)?

    /// Why the last registration of each shortcut failed, or nil if it took.
    /// Registration fails silently at the Carbon level (most commonly the
    /// combo is already owned by Spotlight/Raycast/another app) — without
    /// surfacing this, Settings happily shows a shortcut that never fires.
    private(set) var showStickyError: String?
    private(set) var newStickyError: String?

    @ObservationIgnored private var showRef: EventHotKeyRef?
    @ObservationIgnored private var newRef: EventHotKeyRef?
    @ObservationIgnored private var eventHandlerRef: EventHandlerRef?

    private static let signature: OSType = 0x546f_6479 // 'Tody'
    private let showID = EventHotKeyID(signature: GlobalHotKeyManager.signature, id: 1)
    private let newID = EventHotKeyID(signature: GlobalHotKeyManager.signature, id: 2)

    private init() {
        installEventHandler()
    }

    /// Re-reads the current shortcuts from `AppSettings` and re-registers.
    /// Call after either shortcut is changed, and once at launch.
    func reregister() {
        unregisterAll()
        let show = AppSettings.shared.showStickyShortcut
        let new = AppSettings.shared.newStickyShortcut

        showStickyError = register(show, id: showID, into: &showRef)
        if new == show {
            // Registering the same combo twice fails at the Carbon level
            // anyway — catch it here with a message that says what to do.
            newStickyError = "Same as Show Active Sticky — pick a different combo."
        } else {
            newStickyError = register(new, id: newID, into: &newRef)
        }
    }

    /// Returns a user-facing failure message, or nil on success.
    private func register(_ combo: KeyCombo, id: EventHotKeyID, into ref: inout EventHotKeyRef?) -> String? {
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, ref != nil else {
            NSLog("Tood: RegisterEventHotKey failed for %@ (OSStatus %d)", combo.displayString, status)
            if status == OSStatus(eventHotKeyExistsErr) {
                return "\(combo.displayString) is taken by another app — pick a different combo."
            }
            return "Couldn't register \(combo.displayString) — pick a different combo."
        }
        return nil
    }

    private func unregisterAll() {
        if let showRef { UnregisterEventHotKey(showRef) }
        if let newRef { UnregisterEventHotKey(newRef) }
        showRef = nil
        newRef = nil
    }

    private func installEventHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, eventRef, userData in
            guard let eventRef, let userData else { return noErr }
            var hkID = EventHotKeyID()
            GetEventParameter(eventRef, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            let id = hkID.id
            Task { @MainActor in
                if id == 1 { manager.onShowSticky?() }
                else if id == 2 { manager.onNewSticky?() }
            }
            return noErr
        }, 1, &spec, selfPtr, &eventHandlerRef)
        if status != noErr {
            // Both hotkeys would be dead with no other symptom — at least
            // leave a trace for debugging.
            NSLog("Tood: InstallEventHandler failed (OSStatus %d) — global shortcuts won't fire", status)
        }
    }
}
