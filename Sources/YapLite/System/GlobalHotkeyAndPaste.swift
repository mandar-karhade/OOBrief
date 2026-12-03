import AppKit
import ApplicationServices
import Carbon
import Foundation

final class GlobalHotkeyManager {
    private var recordHotKeyRef: EventHotKeyRef?
    private var speakHotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    private var onRecordKeyDown: (() -> Void)?
    private var onRecordKeyUp: (() -> Void)?
    private var onSpeakKeyDown: (() -> Void)?

    private static let signature = OSType(0x59504C54) // 'YPLT'
    private static let recordHotKeyID: UInt32 = 1
    private static let speakHotKeyID: UInt32 = 2
    private static weak var sharedInstance: GlobalHotkeyManager?

    init() {
        Self.sharedInstance = self
        installCarbonEventHandler()
    }

    deinit {
        unregisterAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    func register(
        preset: HotkeyPreset,
        onKeyDown: @escaping () -> Void,
        onKeyUp: @escaping () -> Void
    ) {
        if let recordHotKeyRef {
            UnregisterEventHotKey(recordHotKeyRef)
            self.recordHotKeyRef = nil
        }
        self.onRecordKeyDown = onKeyDown
        self.onRecordKeyUp = onKeyUp

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.recordHotKeyID)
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
            recordHotKeyRef = ref
        }
    }

    func registerSpeak(
        preset: SpeakHotkeyPreset,
        onKeyDown: @escaping () -> Void
    ) {
        if let speakHotKeyRef {
            UnregisterEventHotKey(speakHotKeyRef)
            self.speakHotKeyRef = nil
        }
        self.onSpeakKeyDown = onKeyDown

        guard let keyCode = preset.carbonKeyCode else { return }
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.speakHotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            preset.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            speakHotKeyRef = ref
        }
    }

    func unregisterAll() {
        if let recordHotKeyRef {
            UnregisterEventHotKey(recordHotKeyRef)
            self.recordHotKeyRef = nil
        }
        if let speakHotKeyRef {
            UnregisterEventHotKey(speakHotKeyRef)
            self.speakHotKeyRef = nil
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
            var hkID = EventHotKeyID()
            let paramStatus = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            let resolvedID = (paramStatus == noErr) ? hkID.id : GlobalHotkeyManager.recordHotKeyID

            DispatchQueue.main.async {
                guard let mgr = GlobalHotkeyManager.sharedInstance else { return }
                if resolvedID == GlobalHotkeyManager.speakHotKeyID {
                    if kind == UInt32(kEventHotKeyPressed) {
                        mgr.onSpeakKeyDown?()
                    }
                } else {
                    if kind == UInt32(kEventHotKeyPressed) {
                        mgr.onRecordKeyDown?()
                    } else if kind == UInt32(kEventHotKeyReleased) {
                        mgr.onRecordKeyUp?()
                    }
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

enum SelectedTextResult: Sendable {
    case text(String)
    case needsAccessibilityPermission
    case empty
}

enum SelectedTextGrabber {
    private struct PasteboardSnapshotItem {
        let payloads: [(NSPasteboard.PasteboardType, Data)]
    }

    @MainActor
    static func grabSelectedText() async -> SelectedTextResult {
        // 1. If OO Brief itself is frontmost, inspect key window responder or perform in-app copy
        if NSApp.isActive {
            if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                let range = textView.selectedRange()
                if range.length > 0, let swiftRange = Range(range, in: textView.string) {
                    let sub = String(textView.string[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sub.isEmpty {
                        return .text(sub)
                    }
                }
            }
            if let inAppCopied = await copyPreservingPasteboard(inAppActionOnly: true) {
                return .text(inAppCopied)
            }
            return .empty
        }

        // 2. External app is frontmost: check macOS Accessibility permission
        if !AXIsProcessTrusted() {
            let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let options = [promptKey: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            return .needsAccessibilityPermission
        }

        // 3. Fast path: read kAXSelectedTextAttribute directly with zero clipboard touch
        if let axText = readAccessibilitySelectedText(), !axText.isEmpty {
            return .text(axText)
        }

        // 4. Universal fallback for Chrome / Electron / PDF / WebViews: synthetic ⌘C with full clipboard restore
        if let copied = await copyPreservingPasteboard(inAppActionOnly: false) {
            return .text(copied)
        }

        return .empty
    }

    private static func readAccessibilitySelectedText() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusErr == .success, let focusedElement = focusedRef else {
            return nil
        }

        let axElement = focusedElement as! AXUIElement
        var selectedTextRef: CFTypeRef?
        let selErr = AXUIElementCopyAttributeValue(
            axElement,
            kAXSelectedTextAttribute as CFString,
            &selectedTextRef
        )
        if selErr == .success, let str = selectedTextRef as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    @MainActor
    private static func copyPreservingPasteboard(inAppActionOnly: Bool) async -> String? {
        let pb = NSPasteboard.general
        let savedItems = snapshotPasteboard(pb)
        let beforeCount = pb.changeCount

        if inAppActionOnly {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        } else {
            // Brief settle delay so physical modifier keys from the global shortcut don't collide
            try? await Task.sleep(nanoseconds: 45_000_000)

            // `.privateState` isolates synthetic ⌘C from any held physical Option/Shift key
            guard let source = CGEventSource(stateID: .privateState),
                  let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
            else {
                return nil
            }
            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        var didChange = false
        for _ in 0..<14 {
            try? await Task.sleep(nanoseconds: 16_000_000)
            if pb.changeCount != beforeCount {
                didChange = true
                break
            }
        }

        let grabbed = didChange
            ? pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        if didChange {
            restorePasteboard(pb, items: savedItems)
        }

        if let grabbed, !grabbed.isEmpty {
            return grabbed
        }
        return nil
    }

    private static func snapshotPasteboard(_ pb: NSPasteboard) -> [PasteboardSnapshotItem] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.map { item in
            let pairs: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return PasteboardSnapshotItem(payloads: pairs)
        }
    }

    private static func restorePasteboard(_ pb: NSPasteboard, items: [PasteboardSnapshotItem]) {
        pb.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.compactMap { snap in
            guard !snap.payloads.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in snap.payloads {
                item.setData(data, forType: type)
            }
            return item
        }
        if !restored.isEmpty {
            pb.writeObjects(restored)
        }
    }
}
