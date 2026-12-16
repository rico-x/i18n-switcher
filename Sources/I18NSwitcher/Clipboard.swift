import AppKit

/// Reads a selection through ⌘C for applications that hide it from Accessibility (Sublime Text,
/// Java IDEs), and puts the user's clipboard back right after. Call off the main thread.
enum Clipboard {
    typealias Saved = [[(NSPasteboard.PasteboardType, Data)]]

    private static let copyKey: UInt16 = 8 // C on ANSI and ISO keyboards
    private static let wait: UInt64 = 300_000_000
    /// Clipboard managers skip items with this type (nspasteboard.org).
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// The selected text, or nil: nothing was copied, the copy is too long, or it ends with a line
    /// break (editors copy the whole line when nothing is selected).
    static func copySelection() -> String? {
        let pasteboard = NSPasteboard.general
        let (saved, before) = DispatchQueue.main.sync { (save(pasteboard), pasteboard.changeCount) }
        postShortcut(keyCode: copyKey)
        let deadline = monotonicNow() &+ wait
        var changed = false
        while monotonicNow() < deadline {
            if DispatchQueue.main.sync(execute: { pasteboard.changeCount }) != before {
                changed = true
                break
            }
            usleep(5_000)
        }
        guard changed else { return nil }
        let text = DispatchQueue.main.sync { () -> String? in
            let text = pasteboard.string(forType: .string)
            restore(saved, to: pasteboard)
            return text
        }
        guard let text, !text.isEmpty, text.count <= 4096, !text.hasSuffix("\n"), !text.hasSuffix("\r") else {
            return nil
        }
        return text
    }

    /// Main thread.
    static func save(_ pasteboard: NSPasteboard = .general) -> Saved {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    /// Main thread.
    static func restore(_ saved: Saved, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let items = saved.map { pairs -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in pairs { item.setData(data, forType: type) }
            item.setData(Data(), forType: transient)
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    /// ⌘ + key. No Unicode string on the event: with one, AppKit and others take the event for
    /// typed text and run no shortcut (checked in TextEdit). Without it the system derives the
    /// character from the layout, as for a real key, so ⌘C copies in the Russian layout too.
    static func postShortcut(keyCode: UInt16) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: Injector.injectTag << 32)
            event.post(tap: .cghidEventTap)
        }
    }
}
