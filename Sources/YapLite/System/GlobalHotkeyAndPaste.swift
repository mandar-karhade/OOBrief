import AppKit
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
    static func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
