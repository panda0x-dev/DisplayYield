import Foundation
import Carbon

/// Registers system-wide macOS hotkeys via Carbon Event Manager (no Accessibility permission required).
/// - Control + Option + Command + W: Quick Yield / Reclaim target display
/// - Control + Option + Command + R: Restore all displays back to macOS
final class HotkeyManager {
    static let shared = HotkeyManager()

    var onQuickToggle: (() -> Void)?
    var onRestoreAll: (() -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var quickToggleRef: EventHotKeyRef?
    private var restoreAllRef: EventHotKeyRef?
    private let signature: OSType = 0x44594C44 // 'DYLD'

    private init() {}

    func setEnabled(_ enabled: Bool) {
        if enabled {
            registerHotkeys()
        } else {
            unregisterHotkeys()
        }
    }

    private func registerHotkeys() {
        unregisterHotkeys()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            hotkeyEventCallback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )

        let modifiers = UInt32(controlKey | optionKey | cmdKey)

        // Ctrl + Opt + Cmd + W (kVK_ANSI_W = 13)
        let toggleID = EventHotKeyID(signature: signature, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_W),
            modifiers,
            toggleID,
            GetApplicationEventTarget(),
            0,
            &quickToggleRef
        )

        // Ctrl + Opt + Cmd + R (kVK_ANSI_R = 15)
        let restoreID = EventHotKeyID(signature: signature, id: 2)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_R),
            modifiers,
            restoreID,
            GetApplicationEventTarget(),
            0,
            &restoreAllRef
        )
    }

    private func unregisterHotkeys() {
        if let ref = quickToggleRef {
            UnregisterEventHotKey(ref)
            quickToggleRef = nil
        }
        if let ref = restoreAllRef {
            UnregisterEventHotKey(ref)
            restoreAllRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    fileprivate func handleHotkey(id: UInt32) {
        DispatchQueue.main.async { [weak self] in
            switch id {
            case 1:
                self?.onQuickToggle?()
            case 2:
                self?.onRestoreAll?()
            default:
                break
            }
        }
    }
}

private func hotkeyEventCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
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

    let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
    manager.handleHotkey(id: hotKeyID.id)
    return noErr
}
