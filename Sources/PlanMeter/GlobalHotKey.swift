import Carbon.HIToolbox
import Foundation

/// Registers a system-wide macOS hotkey (`⌥⌘P`) via Carbon's `RegisterEventHotKey`.
/// Unlike `CGEventTap`, this requires zero Accessibility permissions.
@MainActor
final class GlobalHotKeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    // Signature 'PMTR'
    private static let signature: OSType = 0x504D5452
    private static let hotKeyID: UInt32 = 1

    func setEnabled(_ enabled: Bool, onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        if enabled {
            self.register()
        } else {
            self.unregister()
        }
    }

    private func register() {
        guard self.hotKeyRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed))

        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let userData, let eventRef else { return noErr }
                var incomingID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &incomingID)
                guard err == noErr,
                      incomingID.signature == GlobalHotKeyManager.signature,
                      incomingID.id == GlobalHotKeyManager.hotKeyID
                else { return noErr }

                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.onTrigger?()
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPointer,
            &self.eventHandlerRef)

        guard installStatus == noErr else { return }

        let keyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let modifiers = UInt32(cmdKey | optionKey)
        let keyCode = UInt32(kVK_ANSI_P)
        RegisterEventHotKey(
            keyCode,
            modifiers,
            keyID,
            GetApplicationEventTarget(),
            0,
            &self.hotKeyRef)
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }
}
