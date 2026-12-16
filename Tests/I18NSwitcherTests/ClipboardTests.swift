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
}
