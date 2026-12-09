import Carbon.HIToolbox
import Foundation

// MARK: - Global shortcut via Carbon hotkeys (public API)
//
// Why Carbon RegisterEventHotKey and not a CGEvent tap / global NSEvent monitor?
// Those observe the whole key stream and require Input Monitoring permission.
// A hotkey registration only fires for the one combination, needs no extra
// permission beyond the app itself, and delivers no key-repeat events (the OS
// sends exactly one press event), so key-repeat is inherently ignored.
//
// Tradeoff: the dedicated microphone (Fn/Globe) key and system-reserved
// combinations cannot be registered; a conventional modifier shortcut is used.

final class ShortcutManager {
    enum ShortcutError: LocalizedError, Equatable {
        case conflict
        case registrationFailed(OSStatus)
        case handlerFailed(OSStatus)

        var errorDescription: String? {
            switch self {
            case .conflict:
                return "That shortcut is already in use. Pick a different combination in Settings."
            case .registrationFailed(let status):
                return "Could not register the shortcut (OSStatus \(status))."
            case .handlerFailed(let status):
                return "Could not install the hotkey handler (OSStatus \(status))."
            }
        }
    }

    /// Called on the main queue when the hotkey fires.
    var onHotKey: (() -> Void)?
    /// Called on the main queue when Escape is pressed while the cancel key
    /// is registered.
    var onCancelKey: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var cancelKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private(set) var registered: ShortcutConfigLive?

    struct ShortcutConfigLive: Equatable {
        var keyCode: UInt32
        var carbonModifiers: UInt32
    }

    deinit {
        unregister()
        unregisterCancelKey()
    }

    /// Register `shortcut`, replacing any previous binding. Throws on conflict.
    func register(keyCode: UInt32, carbonModifiers: UInt32) throws {
        unregister()
        try installHandlerIfNeeded()

        var hotKeyID = EventHotKeyID(signature: OSType(0x4F704463), id: 1) // 'OpDc'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == eventHotKeyExistsErr {
            throw ShortcutError.conflict
        }
        guard status == noErr, let ref else {
            throw ShortcutError.registrationFailed(status)
        }
        hotKeyRef = ref
        registered = ShortcutConfigLive(keyCode: keyCode, carbonModifiers: carbonModifiers)
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        registered = nil
        // The handler stays installed for the app lifetime (cheap, one event type).
    }

    // MARK: Temporary cancel key (Escape)
    //
    // A second hotkey, registered only while a recording runs. Like the main
    // shortcut it fires for this one key and observes nothing else, so it
    // needs no Input Monitoring permission. While it is registered, Escape
    // does not reach the app in front: keep that time as short as possible.

    /// Returns false when Escape could not be registered (another app holds
    /// it): the caller must then not promise that Escape cancels.
    @discardableResult
    func registerCancelKey() -> Bool {
        if cancelKeyRef != nil { return true }
        do { try installHandlerIfNeeded() } catch { return false }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4F704463), id: 2)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        cancelKeyRef = ref
        return true
    }

    func unregisterCancelKey() {
        if let cancelKeyRef {
            UnregisterEventHotKey(cancelKeyRef)
            self.cancelKeyRef = nil
        }
    }

    private func installHandlerIfNeeded() throws {
        if handlerRef != nil { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var ref: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == OSType(0x4F704463) else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<ShortcutManager>.fromOpaque(userData).takeUnretainedValue()
                switch hotKeyID.id {
                case 1: DispatchQueue.main.async { manager.onHotKey?() }
                case 2: DispatchQueue.main.async { manager.onCancelKey?() }
                default: return OSStatus(eventNotHandledErr)
                }
                return noErr
            } as EventHandlerUPP,
            1,
            &eventType,
            userData,
            &ref
        )
        guard status == noErr, let ref else {
            throw ShortcutError.handlerFailed(status)
        }
        handlerRef = ref
    }
}
