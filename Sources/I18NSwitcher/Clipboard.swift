import AppKit

/// Cancellation must not be interpreted as "no selection" (⇧⇧ would switch layouts).
enum SelectionResult: Sendable, Equatable {
    case cancelled
    case selection(String?)
    /// Nothing selected; the field's text before the caret, read through Accessibility.
    case beforeCaret(String)
}

enum Clipboard {
    struct Saved {
        let version: Int
        fileprivate let items: [[(NSPasteboard.PasteboardType, Data)]]
    }

    private static let copyKey: UInt16 = 8
    private static let wait: UInt64 = 300_000_000
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Off the main thread. All pasteboard access and foreground checks run on main.
    /// No marker is written to the user's clipboard. A single ownership change is
    /// necessary, but changeCount alone cannot identify the writer.
    static func copySelection(serial: UInt32, copyDelivered: () -> Bool,
                              isCurrent: () -> Bool) -> SelectionResult {
        let saved = DispatchQueue.main.sync {
            begin(on: .general, isCurrent: isCurrent) {
                postShortcut(keyCode: copyKey, serial: serial)
            }
        }
        guard let saved else { return .cancelled }
        let deadline = monotonicNow() &+ wait
        var observed: Int?
        repeat {
            usleep(5_000)
            let result = DispatchQueue.main.sync {
                poll(saved, on: .general, observed: &observed, expired: monotonicNow() >= deadline,
                     copyDelivered: copyDelivered, isCurrent: isCurrent)
            }
            if let result { return result }
        } while true
    }

    /// Main thread. Reading promised formats can take time and change the pasteboard.
    static func begin(on board: NSPasteboard, isCurrent: () -> Bool, send: () -> Bool) -> Saved? {
        guard isCurrent(), let saved = save(board), isCurrent(), board.changeCount == saved.version,
              send() else { return nil }
        return saved
    }

    /// Wait one poll after clearContents so the writer can supply its data. A second
    /// owner, an unknown payload or a stale request must never trigger a restore.
    static func poll(_ saved: Saved, on board: NSPasteboard, observed: inout Int?, expired: Bool,
                     copyDelivered: () -> Bool = { true },
                     isCurrent: () -> Bool) -> SelectionResult? {
        guard isCurrent() else { return .cancelled }
        let version = board.changeCount
        // A write that precedes the tagged ⌘C cannot have been caused by this request.
        guard copyDelivered() else {
            return expired || version != saved.version ? .cancelled : nil
        }
        if version == saved.version {
            return expired ? .selection(nil) : nil
        }
        guard version == (saved.version &+ 1), !expired else { return .cancelled }
        guard let first = observed else {
            observed = version
            return nil
        }
        guard first == version else { return .cancelled }
        guard let items = board.pasteboardItems, !items.isEmpty else { return nil }
        guard items.count == 1, let item = items.first,
              !item.types.contains(.fileURL), !item.types.contains(concealed),
              !item.types.contains(transient), let text = item.string(forType: .string),
              isCurrent(), restore(saved, to: board, replacing: version) else { return .cancelled }
        guard !text.isEmpty, text.count <= 4096,
              text.last != "\n", text.last != "\r", text.last != "\r\n" else { return .selection(nil) }
        return .selection(text)
    }

    /// An incomplete snapshot is not safe to restore. Refuse the copy instead
    /// of silently losing an item's unreadable formats.
    static func save(_ board: NSPasteboard) -> Saved? {
        let version = board.changeCount
        guard let items = board.pasteboardItems else { return nil }
        var contents: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in items {
            // Leave password-manager entries to their owner, including its expiry timer.
            guard !item.types.contains(concealed) else { return nil }
            var pairs: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                pairs.append((type, data))
            }
            guard !pairs.isEmpty else { return nil }
            contents.append(pairs)
        }
        guard board.changeCount == version else { return nil }
        return Saved(version: version, items: contents)
    }

    /// Prepare all formats before the last ownership check. NSPasteboard has no
    /// atomic compare-and-clear operation, so keep the check adjacent to clear.
    static func restore(_ saved: Saved, to board: NSPasteboard, replacing version: Int) -> Bool {
        var items: [NSPasteboardItem] = []
        for pairs in saved.items {
            let item = NSPasteboardItem()
            for (type, data) in pairs {
                guard item.setData(data, forType: type) else { return false }
            }
            guard item.setData(Data(), forType: transient) else { return false }
            items.append(item)
        }
        guard board.changeCount == version else { return false }
        let own = board.clearContents()
        guard board.changeCount == own else { return false }
        return (items.isEmpty || board.writeObjects(items)) && board.changeCount == own
    }

    /// The clipboard during "paste without formatting": what to give back, and the change of our
    /// plain text, after which any other write is someone else's.
    struct PlainText {
        let saved: Saved?
        let version: Int
        /// Kept alive while the clipboard may still ask it for the text.
        let promise: PlainTextPromise?
    }

    /// Gives the plain text out only when an application asks for it, and tells when: the formats
    /// must not come back before the application has read the text, however long it takes.
    /// The pasteboard cannot say who reads: the first reader may be a clipboard history tool that
    /// ignores the transient marker.
    final class PlainTextPromise: NSObject, NSPasteboardItemDataProvider {
        private let text: String
        /// Dropped after the first read, with whatever it holds.
        fileprivate var onRead: (() -> Void)?

        init(text: String, onRead: @escaping () -> Void) {
            self.text = text
            self.onRead = onRead
        }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                        provideDataForType type: NSPasteboard.PasteboardType) {
            item.setString(text, forType: type)
            let read = onRead
            onRead = nil
            read?()
        }
    }

    /// Formats that carry nothing but text, and markers of clipboard tools.
    private static let plainTypes: Set<NSPasteboard.PasteboardType> = [
        .string, .init("public.utf16-plain-text"), .init("public.utf16-external-plain-text"),
        .init("NSStringPboardType"), transient, .init("org.nspasteboard.AutoGeneratedType"),
        .init("org.nspasteboard.source"),
    ]

    /// Main thread, before ⌘V: leaves only the plain text of the clipboard, as one item, after
    /// saving every format. Text already plain is left as it is. Nil without text, or when the
    /// clipboard cannot be saved whole: nothing is changed then. A password manager's entry is
    /// refused before its text is read, as for ⇧⇧.
    /// `onRead` runs on the main thread when an application first reads the text.
    /// `write` is the pasteboard write, replaceable in tests.
    static func preparePlainText(on board: NSPasteboard, reusing previous: PlainText? = nil,
                                 onRead: @escaping () -> Void = {},
                                 write: (NSPasteboard, NSPasteboardItem) -> Bool = { $0.writeObjects([$1]) }) -> PlainText? {
        // A retry can use our own temporary item without reading it (which would fulfil the
        // promise ourselves). After its first read there is no further signal: use the deadline.
        if let previous, previous.version == board.changeCount, let promise = previous.promise {
            if promise.onRead != nil { promise.onRead = onRead }
            return previous
        }
        guard board.types?.contains(concealed) == false,
              let text = board.string(forType: .string), !text.isEmpty else { return nil }
        if let types = board.types, Set(types).isSubset(of: plainTypes), board.pasteboardItems?.count == 1 {
            return PlainText(saved: nil, version: board.changeCount, promise: nil)
        }
        guard let saved = save(board) else { return nil }
        let promise = PlainTextPromise(text: text, onRead: onRead)
        let item = NSPasteboardItem()
        guard item.setDataProvider(promise, forTypes: [.string]), item.setData(Data(), forType: transient),
              board.changeCount == saved.version else { return nil }
        let own = board.clearContents()
        guard write(board, item), board.changeCount == own else {
            // Someone else's write since the clear is newer than what was saved: it stays.
            if board.changeCount == own { _ = restore(saved, to: board, replacing: own) }
            return nil
        }
        return PlainText(saved: saved, version: own, promise: promise)
    }

    /// Main thread, once the application has read the clipboard: gives the formats back, unless
    /// someone has written to it since.
    @discardableResult
    static func finishPlainText(_ plain: PlainText, on board: NSPasteboard) -> Bool {
        guard let saved = plain.saved else { return true }
        return restore(saved, to: board, replacing: plain.version)
    }

    /// A separate tag keeps ⌘C out of the replacement acknowledgement count.
    @discardableResult
    static func postShortcut(keyCode: UInt16, serial: UInt32 = 0) -> Bool {
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: Injector.copyTag << 32 | Int64(serial))
            event.post(tap: .cghidEventTap)
        }
        return true
    }
}
