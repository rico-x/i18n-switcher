import CoreGraphics
import I18NCore

/// Posts replacement and replay events. Every event carries a tag in `eventSourceUserData`
/// so the tap recognizes its own events; the clipboard is never used.
struct Injector {
    static let injectTag: Int64 = 0x4931_384E // "I18N"
    static let replayTag: Int64 = 0x4931_3852 // "I18R"
    static let copyTag: Int64 = 0x4931_3843 // "I18C"
    /// A shortcut pressed for the user (⌃⌘Space for Emoji & Symbols): passed on as it is.
    static let shortcutTag: Int64 = 0x4931_3853 // "I18S"
    private static let chunk = 20             // UTF-16 units per event, the documented safe size

    /// One key press (down and up): a key code with flags, or a Unicode fragment.
    enum Step: Sendable {
        case key(UInt16, UInt64)
        case text([UniChar])
    }

    private let source = CGEventSource(stateID: .privateState)
    private let send: (CGEvent) -> Void

    init(send: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.send = send
    }

    /// A shortcut pressed for the user, down and up, with exactly these flags. Serial 0: the tap
    /// passes it on; otherwise only while the "paste without formatting" of that serial stands.
    func shortcut(_ keyCode: UInt16, flags: CGEventFlags, serial: UInt32 = 0) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.shortcutTag << 32 | Int64(serial))
            send(event)
        }
    }

    /// Space if a dead key waits (`commitDead`), Backspace x `remove`, the text, the boundary key,
    /// then Shift+Left x `selectBack`.
    /// With `keyLayout` the text becomes the key presses that type it in that layout (as a real
    /// keyboard would); characters it lacks stay Unicode. Two events per step.
    static func plan(_ replacement: Replacement, keyLayout: KeyLayout? = nil) -> [Step] {
        var steps: [Step] = []
        steps.reserveCapacity(replacement.remove + replacement.text.utf16.count / chunk + replacement.selectBack + 4)
        // A dead key the app holds becomes its character, so the Backspaces below find it.
        if replacement.commitDead { steps.append(.key(MacKey.space, 0)) }
        for _ in 0..<replacement.remove { steps.append(.key(MacKey.delete, 0)) }
        if let keyLayout {
            var pending = ""
            for scalar in replacement.text.unicodeScalars {
                let stroke = scalar == "\n" ? KeyStroke(keyCode: MacKey.returnKey, shift: false) : keyLayout.stroke(for: scalar)
                guard let stroke else {
                    pending.unicodeScalars.append(scalar)
                    continue
                }
                appendText(pending, to: &steps)
                pending = ""
                var flags: CGEventFlags = []
                if stroke.shift { flags.insert(.maskShift) }
                if stroke.state & KeyStroke.capsBit != 0 { flags.insert(.maskAlphaShift) }
                steps.append(.key(stroke.keyCode, flags.rawValue))
            }
            appendText(pending, to: &steps)
        } else {
            appendText(replacement.text, to: &steps)
        }
        switch replacement.boundary {
        case .space: steps.append(.key(MacKey.space, 0))
        case .enter: steps.append(.key(MacKey.returnKey, 0))
        case nil: break
        }
        for _ in 0..<replacement.selectBack {
            steps.append(.key(MacKey.leftArrow, CGEventFlags.maskShift.rawValue))
        }
        return steps
    }

    private static func appendText(_ text: String, to steps: inout [Step]) {
        let units = Array(text.utf16)
        var start = 0
        while start < units.count {
            var end = min(start + chunk, units.count)
            // Do not split a surrogate pair across events.
            if end < units.count, (0xD800...0xDBFF).contains(units[end - 1]) { end -= 1 }
            steps.append(.text(Array(units[start..<end])))
            start = end
        }
    }

    /// Creates and posts the events. A key code gets its character from the layout selected
    /// at this moment, so key-code steps go after the layout switch. Returns the event count.
    func post(_ steps: [Step], batch: UInt32 = 0) -> Int {
        let tag = Self.injectTag << 32 | Int64(batch)
        var posted = 0
        for step in steps {
            for down in [true, false] {
                let event: CGEvent?
                switch step {
                case .key(let keyCode, let flags):
                    event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
                    event?.flags = CGEventFlags(rawValue: flags)
                case .text(let units):
                    event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    units.withUnsafeBufferPointer { pointer in
                        event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: pointer.baseAddress)
                    }
                }
                guard let event else { continue }
                event.setIntegerValueField(.eventSourceUserData, value: tag)
                send(event)
                posted += 1
            }
        }
        return posted
    }

    /// Re-posts held user keys in order. Characters are set from the layout now active,
    /// because the user pressed them after the layout switch.
    func replay(_ keys: [HeldKey], layout: KeyLayout?) -> Int {
        var posted = 0
        for key in keys {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key.keyCode, keyDown: key.down) else { continue }
            let flags = CGEventFlags(rawValue: key.flags)
            event.flags = flags
            if key.autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
            if let layout, !flags.contains(.maskCommand), !flags.contains(.maskControl) {
                let stroke = KeyStroke(keyCode: key.keyCode, shift: flags.contains(.maskShift),
                                       capsLock: flags.contains(.maskAlphaShift))
                var value = UniChar(truncatingIfNeeded: layout.scalarValue(stroke))
                if value != 0 && layout.scalarValue(stroke) <= 0xFFFF {
                    event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &value)
                }
            }
            event.setIntegerValueField(.eventSourceUserData, value: Self.replayTag << 32 | Int64(key.sequence))
            send(event)
            posted += 1
        }
        return posted
    }
}
