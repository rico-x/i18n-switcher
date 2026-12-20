import AppKit
import Testing
@testable import I18NSwitcher

/// A private system pasteboard per test. No access to .general and no posted keys.
@MainActor
struct ClipboardTests {
    private func write(_ value: String, on board: NSPasteboard) throws {
        board.clearContents()
        try #require(board.setString(value, forType: .string))
    }

    private func start(_ board: NSPasteboard) throws -> Clipboard.Saved {
        try #require(Clipboard.begin(on: board, isCurrent: { true }, send: { true }))
    }

    @Test func restoresAllItemsAndFormats() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        let binary = NSPasteboard.PasteboardType("local.i18n-switcher.test")
        let bytes = Data([0, 1, 255, 0, 2])
        first.setString("первый", forType: .string)
        first.setData(bytes, forType: binary)
        second.setString("second", forType: .string)
        board.clearContents()
        try #require(board.writeObjects([first, second]))
        let saved = try start(board)
        try write("выделение", on: board)
        var observed: Int?
        #expect(Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { true }) == nil)
        let result = Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { true })
        #expect(result == .selection("выделение"))
        let items = try #require(board.pasteboardItems)
        try #require(items.count == 2)
        #expect(items[0].string(forType: .string) == "первый")
        #expect(items[0].data(forType: binary) == bytes)
        #expect(items[1].string(forType: .string) == "second")
        #expect(items.allSatisfy { $0.types.contains(.init("org.nspasteboard.TransientType")) })
    }

    @Test func staleSnapshotNeverSendsCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try write("original", on: board)
        var calls = 0, sent = false
        let saved = Clipboard.begin(on: board, isCurrent: {
            calls += 1
            if calls == 2 {
                board.clearContents()
                board.setString("new", forType: .string)
            }
            return true
        }, send: { sent = true; return true })
        #expect(saved == nil)
        #expect(!sent)
        #expect(board.string(forType: .string) == "new")
    }

    @Test(arguments: [false, true])
    func concurrentWriteWins(afterFirstPoll: Bool) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try write("original", on: board)
        let saved = try start(board)
        try write("copied", on: board)
        var observed: Int?
        if afterFirstPoll {
            #expect(Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { true }) == nil)
        }
        try write("external", on: board)
        let version = board.changeCount
        let result = Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { true })
        #expect(result == .cancelled)
        #expect(board.changeCount == version)
        #expect(board.string(forType: .string) == "external")
    }

    @Test func changeDuringReadCancelsRestore() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try write("original", on: board)
        let saved = try start(board)
        try write("copied", on: board)
        var observed: Int? = board.changeCount
        var checks = 0
        let result = Clipboard.poll(saved, on: board, observed: &observed, expired: false) {
            checks += 1
            if checks == 2 {
                board.clearContents()
                board.setString("newer", forType: .string)
            }
            return true
        }
        #expect(result == .cancelled)
        #expect(board.string(forType: .string) == "newer")
    }

    @Test func focusLossCancelsWithoutClearing() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var sent = false
        let start = Clipboard.begin(on: board, isCurrent: { false }, send: { sent = true; return true })
        #expect(start == nil)
        #expect(!sent)
        let saved = try self.start(board)
        try write("another app", on: board)
        var observed: Int? = board.changeCount
        let result = Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { false })
        #expect(result == .cancelled)
        #expect(board.string(forType: .string) == "another app")
    }

    @Test func timeoutDoesNotTouchTheClipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try write("original", on: board)
        let saved = try start(board)
        var observed: Int?
        #expect(Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { true }) == nil)
        #expect(Clipboard.poll(saved, on: board, observed: &observed, expired: true, isCurrent: { true }) == .selection(nil))
        #expect(board.changeCount == saved.version)
        try write("late", on: board)
        #expect(Clipboard.poll(saved, on: board, observed: &observed, expired: true, isCurrent: { true }) == .cancelled)
        #expect(board.string(forType: .string) == "late")
    }

    @Test func singleWriteBeforeShortcutDeliveryIsNotOurSelection() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let saved = try start(board)
        var observed: Int?
        let waiting = Clipboard.poll(saved, on: board, observed: &observed, expired: false,
                                     copyDelivered: { false }, isCurrent: { true })
        #expect(waiting == nil)
        try write("external", on: board)
        let result = Clipboard.poll(saved, on: board, observed: &observed, expired: false,
                                    copyDelivered: { false }, isCurrent: { true })
        #expect(result == .cancelled)
        #expect(board.string(forType: .string) == "external")
    }

    @Test func rejectsNonTextAndConcealedData() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for concealed in [false, true] {
            let saved = try start(board)
            board.clearContents()
            let item = NSPasteboardItem()
            if concealed {
                item.setString("private", forType: .string)
                item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
            } else {
                item.setData(Data([42]), forType: .init("local.i18n-switcher.binary"))
            }
            try #require(board.writeObjects([item]))
            let version = board.changeCount
            var observed: Int? = version
            let result = Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { true })
            #expect(result == .cancelled)
            #expect(board.changeCount == version)
        }
    }

    @Test func neverCopiesOverConcealedClipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString("sensitive test value", forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        try #require(board.writeObjects([item]))
        let version = board.changeCount
        var sent = false
        let saved = Clipboard.begin(on: board, isCurrent: { true }, send: { sent = true; return true })
        #expect(saved == nil)
        #expect(!sent)
        #expect(board.changeCount == version)
    }

    @Test func emptyBoardAndFilteredSelections() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for text in ["", "line\n", "line\r", "line\r\n", String(repeating: "я", count: 4097)] {
            let saved = try start(board)
            try write(text, on: board)
            var observed: Int? = board.changeCount
            let result = Clipboard.poll(saved, on: board, observed: &observed, expired: false, isCurrent: { true })
            #expect(result == .selection(nil))
            #expect(board.pasteboardItems?.isEmpty == true)
        }
    }

    private func writeRich(_ text: String, on board: NSPasteboard) throws -> Data {
        let rtf = try #require(NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
            .rtf(from: NSRange(location: 0, length: (text as NSString).length), documentAttributes: [:]))
        let item = NSPasteboardItem()
        item.setData(rtf, forType: .rtf)
        item.setString(text, forType: .string)
        board.clearContents()
        try #require(board.writeObjects([item]))
        return rtf
    }

    /// Only the plain text stays for ⌘V, then every format comes back.
    @Test func plainTextLeavesOnlyTextThenRestores() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let rtf = try writeRich("жирный текст", on: board)
        let plain = try #require(Clipboard.preparePlainText(on: board))
        let items = try #require(board.pasteboardItems)
        #expect(items.count == 1)
        #expect(items[0].string(forType: .string) == "жирный текст")
        #expect(!items[0].types.contains(.rtf))
        #expect(Clipboard.finishPlainText(plain, on: board))
        let restored = try #require(board.pasteboardItems?.first)
        #expect(restored.data(forType: .rtf) == rtf)
        #expect(restored.string(forType: .string) == "жирный текст")
    }

    /// Plain text is pasted as it is: the clipboard is not touched.
    @Test func plainTextAlreadyPlainIsLeftAlone() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try write("просто текст", on: board)
        let version = board.changeCount
        let plain = try #require(Clipboard.preparePlainText(on: board))
        #expect(plain.saved == nil)
        #expect(Clipboard.finishPlainText(plain, on: board))
        #expect(board.changeCount == version)
    }

    /// No text, or formats that cannot be saved whole (a password manager's entry): nothing changes.
    @Test func plainTextRefusesWithoutTextOrSafeCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let binary = NSPasteboardItem()
        binary.setData(Data([1, 2]), forType: .init("local.i18n-switcher.binary"))
        board.clearContents()
        try #require(board.writeObjects([binary]))
        var version = board.changeCount
        #expect(Clipboard.preparePlainText(on: board) == nil)
        #expect(board.changeCount == version)

        let secret = NSPasteboardItem()
        secret.setString("sensitive test value", forType: .string)
        secret.setData(Data([7]), forType: .rtf)
        secret.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        try #require(board.writeObjects([secret]))
        version = board.changeCount
        #expect(Clipboard.preparePlainText(on: board) == nil)
        #expect(board.changeCount == version)
    }

    /// A password manager's entry of nothing but text is refused too, before its text is read.
    @Test func plainTextRefusesAConcealedString() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let secret = NSPasteboardItem()
        secret.setString("sensitive test value", forType: .string)
        secret.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        try #require(board.writeObjects([secret]))
        let version = board.changeCount
        #expect(Clipboard.preparePlainText(on: board) == nil)
        #expect(board.changeCount == version)
    }

    /// The write fails: the saved formats go back, but never over a copy made in the meantime.
    @Test func plainTextFailedWriteKeepsANewerCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        _ = try writeRich("old", on: board)
        #expect(Clipboard.preparePlainText(on: board, write: { _, _ in false }) == nil)
        #expect(board.pasteboardItems?.first?.types.contains(.rtf) == true)
        #expect(board.string(forType: .string) == "old")

        _ = try writeRich("old", on: board)
        #expect(Clipboard.preparePlainText(on: board, write: { board, _ in
            board.clearContents()
            board.setString("newer", forType: .string)
            return false
        }) == nil)
        #expect(board.string(forType: .string) == "newer")
        #expect(board.pasteboardItems?.first?.types.contains(.rtf) == false)

        _ = try writeRich("old", on: board)
        #expect(Clipboard.preparePlainText(on: board, write: { board, item in
            _ = board.writeObjects([item])
            board.clearContents()
            board.setString("newer", forType: .string)
            return true
        }) == nil)
        #expect(board.string(forType: .string) == "newer")
    }

    /// A copy made after ⌘V wins: the old formats are not written over it.
    @Test func plainTextKeepsANewerCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        _ = try writeRich("старое", on: board)
        let plain = try #require(Clipboard.preparePlainText(on: board))
        try write("новое", on: board)
        #expect(!Clipboard.finishPlainText(plain, on: board))
        #expect(board.string(forType: .string) == "новое")
        #expect(board.pasteboardItems?.first?.types.contains(.rtf) == false)
    }
}
