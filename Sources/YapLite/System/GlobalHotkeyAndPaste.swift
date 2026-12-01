import AppKit
import ApplicationServices
import Carbon
import Foundation

final class GlobalHotkeyManager {
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onKeyDown: (() -> Void)?
    private var onKeyUp: (() -> Void)?

    private static weak var sharedInstance: GlobalHotkeyManager?

    init() {
        Self.sharedInstance = self
        installCarbonEventHandler()
    }

    deinit {
        unregister()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    func register(
        preset: HotkeyPreset,
        onKeyDown: @escaping () -> Void,
        onKeyUp: @escaping () -> Void
    ) {
        unregister()
        self.onKeyDown = onKeyDown
        self.onKeyUp = onKeyUp

        let hotKeyID = EventHotKeyID(
            signature: OSType(0x59504C54), // 'YPLT'
            id: 1
        )

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            preset.carbonKeyCode,
            preset.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            hotKeyRef = ref
        }
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    private func installCarbonEventHandler() {
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            )
        ]

        let callback: EventHandlerUPP = { _, event, _ -> OSStatus in
            guard let event else { return noErr }
            let kind = GetEventKind(event)
            DispatchQueue.main.async {
                if kind == UInt32(kEventHotKeyPressed) {
                    GlobalHotkeyManager.sharedInstance?.onKeyDown?()
                } else if kind == UInt32(kEventHotKeyReleased) {
                    GlobalHotkeyManager.sharedInstance?.onKeyUp?()
                }
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            eventTypes.count,
            &eventTypes,
            nil,
            &eventHandlerRef
        )
    }
}

enum AutoPasteService {
    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func promptForAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Copies text to clipboard and, if Accessibility permission is granted, simulates Cmd+V
    /// in whichever application currently holds keyboard focus.
    @discardableResult
    static func copyAndPasteAtCursor(_ text: String, allowSimulatedPaste: Bool) -> Bool {
        guard !text.isEmpty else { return false }
        copyToClipboard(text)

        guard allowSimulatedPaste, isAccessibilityTrusted else {
            return false
        }

        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        // Small delay lets modifier keys from a global shortcut settle before Cmd+V posts
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }
        return true
    }
}
