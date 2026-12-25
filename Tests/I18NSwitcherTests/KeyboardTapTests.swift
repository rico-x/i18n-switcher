import AppKit
import CoreGraphics
import Foundation
import I18NCore
import Testing
@testable import I18NSwitcher

/// Drive the real tap synchronously, without a system event tap, TIS or a focused application.
/// The main queue is advanced explicitly and the injector only records events in memory.
private final class Harness {
    let shared = SharedState()
    let metrics = Metrics()
    var pid: pid_t? = 42
    var main: [@Sendable () -> Void] = []
    var sent: [CGEvent] = []
    var selections: [String] = []
    var toggles = 0
    var onSelect: () -> Bool = { true }
    let board = NSPasteboard.withUniqueName()
    var delayed: [@Sendable () -> Void] = []
    var delays: [TimeInterval] = []

    lazy var tap = KeyboardTap(
        shared: shared, metrics: metrics, probe: FocusProbe(metrics: metrics),
        notify: { [unowned self] notice in
            if case .toggleAutoSwitch = notice { toggles += 1 }
        },
        injector: Injector { [unowned self] in sent.append($0) },
        onMain: { [unowned self] in main.append($0) },
        frontmostPID: { [unowned self] in pid },
        pasteboard: board,
        later: { [unowned self] delay, work in delays.append(delay); delayed.append(work) },
        selectLayout: { [unowned self] id in
            selections.append(id)
            return onSelect()
        })

    init() {
        shared.update {
            $0.frontmostPID = 42
            $0.layouts = [.fixtureUS, .fixtureRussianPC]
            $0.current = 0
            $0.systemCurrent = 0
            $0.strictField = false
            $0.acceptSynthetic = true
            $0.keycodeTyping = true
            $0.midWord = false
        }
    }

    deinit { board.releaseGlobally() }

    @discardableResult
    func press(_ code: UInt16) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        event.flags = []
        var c = UniChar(KeyLayout.fixtureUS.scalarValue(KeyStroke(keyCode: code, shift: false)))
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
        return tap.handle(.keyDown, event) != nil
    }

    @discardableResult
    func release(_ code: UInt16) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)!
        event.flags = []
        return tap.handle(.keyUp, event) != nil
    }

    func codes(_ events: [CGEvent]) -> [Int64] { events.map { $0.getIntegerValueField(.keyboardEventKeycode) } }

    func correct() throws {
        for stroke in KeyLayout.fixtureUS.strokes(for: "ghbdtn")! {
            let passed = press(stroke.keyCode)
            try #require(passed)
        }
        let passed = press(MacKey.space)
        try #require(!passed)
        try #require(main.count == 1)
    }

    func runMain() { main.removeFirst()() }

    func deliver() -> [Bool] {
        let events = sent
        sent.removeAll()
        return events.map { tap.handle($0.type, $0) != nil }
    }

    func flags(_ code: UInt16, _ bits: UInt64) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: bits != 0)!
        event.flags = bits == 0 ? [] : CGEventFlags(rawValue: bits).union(.maskShift)
        _ = tap.handle(.flagsChanged, event)
    }

    func bothShifts() {
        flags(56, 2)
        flags(60, 6)
        flags(60, 2)
        flags(56, 0)
    }

    func click() {
        _ = tap.handle(.leftMouseDown, CGEvent(source: nil)!)
    }

    func beginSelection(serial: UInt32) {
        shared.update {
            $0.selection = SelectionRequest(serial: serial, pid: $0.frontmostPID, appVersion: $0.appVersion,
                                            layoutsVersion: $0.layoutsVersion)
        }
        // Publish the snapshot to the tap without synthesizing a real selection gesture.
        let up = CGEvent(keyboardEventSource: nil, virtualKey: MacKey.c, keyDown: false)!
        _ = tap.handle(.keyUp, up)
    }

    func copy(serial: UInt32) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: MacKey.c, keyDown: true)!
        event.flags = .maskCommand
        event.setIntegerValueField(.eventSourceUserData, value: Injector.copyTag << 32 | Int64(serial))
        return tap.handle(.keyDown, event) != nil
    }

    func pump(_ seconds: TimeInterval) {
        CFRunLoopRunInMode(.defaultMode, seconds, false)
    }
}

struct KeyboardTapTests {
    @Test func autoGestureInDisabledAppHonoursPause() {
        let h = Harness()
        h.shared.update { $0.appMode = .off }
        h.bothShifts()
        #expect(h.toggles == 1)
        h.shared.update { $0.paused = true }
        h.bothShifts()
        #expect(h.toggles == 1)
        #expect(h.sent.isEmpty && h.shared.read().selection == nil)
    }

    @Test func autoGesturePreservesDeferredReplacement() throws {
        let h = Harness()
        try h.correct()
        let batch = try #require(h.shared.read().pendingKeycodes?.batch)
        h.bothShifts()
        #expect(h.toggles == 1)
        #expect(h.shared.read().pendingKeycodes?.batch == batch)
        h.runMain()
        #expect(!h.sent.isEmpty)
    }

    @Test func singleShiftRespectsTypingAndDisabledApp() {
        let h = Harness()
        h.shared.update { $0.bindings.set(.left, .auto); $0.bindings.set(.right, .fix) }
        h.flags(56, 2)
        h.flags(56, 0)
        #expect(h.toggles == 1)
        h.flags(56, 2)
        h.press(0)
        h.release(0)
        h.flags(56, 0)
        #expect(h.toggles == 1)
        h.shared.update { $0.appMode = .off }
        h.flags(60, 4)
        h.flags(60, 0)
        #expect(h.sent.isEmpty && h.shared.read().selection == nil)
    }

    @Test func directLayoutGestureNeverReadsSelectionOrEditsWord() throws {
        let h = Harness()
        h.shared.update { $0.bindings.set(.option, .toggle) }
        h.press(0)
        h.release(0)
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: true))
        event.flags = .maskAlternate
        _ = h.tap.handle(.flagsChanged, event)
        event.flags = []
        _ = h.tap.handle(.flagsChanged, event)
        #expect(h.sent.isEmpty && h.shared.read().selection == nil)
        try #require(h.main.count == 1)
        h.runMain()
        #expect(h.selections == [KeyLayout.fixtureRussianPC.id])
    }

    @Test func delayedCopyOnlyPassesForCurrentRequest() {
        let h = Harness()
        h.beginSelection(serial: 1)
        h.beginSelection(serial: 2)
        #expect(!h.copy(serial: 1))
        #expect(h.shared.read().selection?.copyDelivered == false)
        #expect(h.copy(serial: 2))
        #expect(h.shared.read().selection?.copyDelivered == true)
        h.click()
        #expect(!h.copy(serial: 2))
    }

    @Test func typingOrReactivationInvalidatesCopy() {
        let h = Harness()
        h.beginSelection(serial: 3)
        h.press(MacKey.space) // Leaves the word buffer empty, but invalidates the request.
        #expect(!h.copy(serial: 3))
        h.beginSelection(serial: 4)
        h.shared.update { $0.appVersion += 2 }
        #expect(!h.copy(serial: 4))
    }

    @Test func watchdogSurvivesIdleFireAndRearmsInsideRecovery() throws {
        let h = Harness()
        try h.correct()
        h.runMain()
        try #require(!h.sent.isEmpty)
        #expect(h.deliver().allSatisfy { $0 })
        #expect(h.shared.read().current == 1)
        h.pump(0.35) // The first timer fires with an already idle sequencer.
        h.shared.update {
            $0.current = 0
            $0.systemVersion += 1
        }
        try h.correct()
        h.runMain()
        h.sent.removeAll() // Lose every acknowledgement.
        #expect(!h.press(0))
        h.pump(0.35)
        try #require(h.sent.count == 1)
        #expect(h.sent[0].getIntegerValueField(.eventSourceUserData) >> 32 == Injector.replayTag)
        h.sent.removeAll() // Lose the replay too. Its timer was armed inside the timeout callback.
        h.pump(0.35)
        #expect(h.press(1))
    }

    @Test func applicationChangedBeforeSelection() throws {
        let h = Harness()
        try h.correct()
        #expect(!h.press(0))
        h.pid = 99 // Activation notification has not arrived yet.
        h.runMain()
        h.pump(0.02)
        #expect(h.selections.isEmpty)
        #expect(h.sent.isEmpty)
        #expect(h.shared.read().pendingKeycodes == nil)
        #expect(h.shared.read().current == 0)
        #expect(h.press(1))
    }

    @Test func activationRoundTripDuringSelection() throws {
        let h = Harness()
        try h.correct()
        h.onSelect = { [unowned h] in
            h.shared.update { $0.appVersion += 2 }
            return true
        }
        h.runMain()
        h.pump(0.02)
        #expect(h.selections.count == 1)
        #expect(h.sent.isEmpty)
        #expect(h.shared.read().pendingKeycodes == nil)
        #expect(h.press(1))
    }

    @Test func clickInvalidatesDeferredWorkEvenInSameApp() throws {
        let h = Harness()
        try h.correct()
        h.click()
        h.runMain()
        #expect(h.selections.isEmpty)
        #expect(h.sent.isEmpty)
        #expect(h.press(1))
    }

    @Test func activationAfterPostingRejectsTheEntireBatch() throws {
        let h = Harness()
        try h.correct()
        h.runMain()
        try #require(!h.sent.isEmpty)
        h.shared.update {
            $0.frontmostPID = 99
            $0.appVersion += 1
        }
        #expect(h.deliver().allSatisfy { !$0 })
        #expect(h.shared.read().pendingKeycodes == nil)
        #expect(h.press(1))
    }

    @Test func clickDropsTheRestOfAnUnnumberedReplacement() throws {
        let h = Harness()
        h.shared.update { $0.keycodeTyping = false }
        for stroke in KeyLayout.fixtureUS.strokes(for: "ghbdtn")! {
            let passed = h.press(stroke.keyCode)
            try #require(passed)
        }
        let passed = h.press(MacKey.space)
        try #require(!passed)
        let events = h.sent
        h.sent.removeAll()
        try #require(events.count > 2)
        #expect(h.tap.handle(events[0].type, events[0]) != nil) // reached the old field
        h.click()
        #expect(events.dropFirst().allSatisfy { h.tap.handle($0.type, $0) == nil })
        #expect(h.metrics.report()?.contains("Замен, прерванных щелчком (остаток не доставлен): 1") == true)
        #expect(h.press(1))
    }

    @Test func clickAfterAnUnnumberedReplacementChangesNothing() throws {
        let h = Harness()
        h.shared.update { $0.keycodeTyping = false }
        for stroke in KeyLayout.fixtureUS.strokes(for: "ghbdtn ")! { h.press(stroke.keyCode) }
        #expect(h.deliver().allSatisfy { $0 })
        h.click()
        #expect(h.metrics.report()?.contains("Замен, прерванных щелчком (остаток не доставлен): 0") == true)
        #expect(h.press(1))
    }

    @Test func clickAfterReplacementDiscardsOnlyOldReplays() throws {
        let h = Harness()
        try h.correct()
        #expect(!h.press(0))
        h.runMain()
        #expect(h.deliver().allSatisfy { $0 })
        try #require(h.sent.count == 1)
        h.click()
        #expect(h.deliver() == [false])
        #expect(h.press(1))
    }

    @Test func staleReplayKeepsTheNewFieldsSelectionRequest() throws {
        let h = Harness()
        try h.correct()
        #expect(!h.press(0))
        h.runMain()
        #expect(h.deliver().allSatisfy { $0 })
        try #require(h.sent.count == 1) // The held key, replayed but not delivered yet.
        h.click()
        h.beginSelection(serial: 5)
        #expect(h.deliver() == [false])
        #expect(h.shared.read().selection?.serial == 5)
        #expect(h.copy(serial: 5))
    }

    @Test func currentReplayStillCancelsAnOlderSelectionRequest() throws {
        let h = Harness()
        try h.correct()
        #expect(!h.press(0)) // Typed after the request below was made.
        h.runMain()
        #expect(h.deliver().allSatisfy { $0 })
        try #require(h.sent.count == 1)
        h.beginSelection(serial: 6)
        #expect(h.deliver() == [true])
        #expect(h.shared.read().selection == nil)
        #expect(!h.copy(serial: 6))
    }

    @Test func pauseBeforeDispatchCancelsSelection() throws {
        let h = Harness()
        try h.correct()
        h.shared.update { $0.paused = true }
        h.runMain()
        h.pump(0.02)
        #expect(h.selections.isEmpty)
        #expect(h.sent.isEmpty)
        #expect(h.shared.read().pendingKeycodes == nil)
        #expect(h.press(1))
    }

    @Test func successfulSwitchKeepsReplaysInOrder() throws {
        let h = Harness()
        try h.correct()
        #expect(!h.press(0))
        #expect(!h.press(1))
        h.runMain()
        #expect(h.selections == [KeyLayout.fixtureRussianPC.id])
        #expect(h.sent.count == 26) // Six Backspaces, six letters, space. Down and up for each.
        #expect(h.deliver().allSatisfy { $0 })
        #expect(h.shared.read().current == 1)
        #expect(h.sent.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [0, 1])
        #expect(h.deliver() == [true, true])
        #expect(h.press(2))
    }

    /// Presses a key that comes with the US character, as the system gives it before it catches
    /// up with a switch; returns the character the event carries after the tap.
    private func pressStale(_ h: Harness, _ code: UInt16) -> String {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        event.flags = []
        var c = UniChar(KeyLayout.fixtureUS.scalarValue(KeyStroke(keyCode: code, shift: false)))
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
        _ = h.tap.handle(.keyDown, event)
        var length = 0
        var out = [UniChar](repeating: 0, count: 2)
        event.keyboardGetUnicodeString(maxStringLength: 2, actualStringLength: &length, unicodeString: &out)
        return String(utf16CodeUnits: out, count: length)
    }

    /// Corrects "ghbdtn " by a plain replacement and lets the system report Russian or not.
    private func switchToRussian(confirmed: Bool) throws -> Harness {
        let h = Harness()
        h.shared.update { $0.keycodeTyping = false }
        h.tap.ownSwitchWindow = 1_000_000
        try h.correct()
        h.runMain()
        #expect(h.selections == [KeyLayout.fixtureRussianPC.id])
        #expect(h.deliver().allSatisfy { $0 })
        if confirmed {
            h.shared.update {
                $0.current = 1
                $0.systemCurrent = 1
                $0.systemVersion += 1
            }
        }
        Thread.sleep(forTimeInterval: 0.01)
        return h
    }

    /// Firefox's address bar with per-document input sources: the system has reported Russian and
    /// Firefox prints it, but for seconds the keys still carry the US characters. The word stays
    /// Russian and is not dropped at the space.
    @Test func confirmedSwitchOutlastsTheWindow() throws {
        let h = try switchToRussian(confirmed: true)
        let typed = KeyLayout.fixtureUS.strokes(for: "ghbdtn")!.map { pressStale(h, $0.keyCode) }.joined()
        #expect(typed == "привет")
        #expect(h.press(MacKey.space))
        let report = try #require(h.metrics.report())
        #expect(!report.contains(TypingEngine.layoutChangedReason))
    }

    /// A digit is the same in both layouts: it does not end the switch.
    @Test func sharedKeyKeepsTheSwitch() throws {
        let h = try switchToRussian(confirmed: true)
        #expect(pressStale(h, KeyLayout.fixtureUS.stroke(for: "1")!.keyCode) == "1")
        #expect(pressStale(h, KeyLayout.fixtureUS.stroke(for: "g")!.keyCode) == "п")
    }

    /// Without a report of the system the switch is not trusted past the window: the keys are
    /// taken as typed.
    @Test func unconfirmedSwitchEndsAfterTheWindow() throws {
        let h = try switchToRussian(confirmed: false)
        #expect(pressStale(h, KeyLayout.fixtureUS.stroke(for: "g")!.keyCode) == "g")
    }

    /// Presses a key that carries the character of `layout`, whatever layout the system reported.
    @discardableResult
    private func press(_ h: Harness, _ code: UInt16, in layout: KeyLayout) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        event.flags = []
        var c = UniChar(layout.scalarValue(KeyStroke(keyCode: code, shift: false)))
        event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
        return h.tap.handle(.keyDown, event) != nil
    }

    private func type(_ h: Harness, _ word: String, in layout: KeyLayout) {
        for stroke in KeyLayout.fixtureUS.strokes(for: word)! { press(h, stroke.keyCode, in: layout) }
    }

    /// Sublime with "Automatically switch to a document's input source": the application comes
    /// forward with its own Russian layout and the system sends no report, so it still says US.
    /// The spaces must not drop each word: ⌃⌥P converts the whole line, not the last word.
    @Test func unreportedLayoutKeepsTheLine() throws {
        let h = Harness()
        h.shared.update {
            $0.keycodeTyping = false
            $0.appMode = .manualOnly
            $0.bindings.set(.p, .phrase)
            $0.appVersion += 1
        }
        type(h, "hello", in: .fixtureRussianPC)
        h.press(MacKey.space)
        type(h, "world", in: .fixtureRussianPC)
        let report = try #require(h.metrics.report())
        #expect(!report.contains(TypingEngine.layoutChangedReason))
        #expect(report.contains("по символам клавиш 1"))
        let hotkey = CGEvent(keyboardEventSource: nil, virtualKey: 35, keyDown: true)!
        hotkey.flags = [.maskControl, .maskAlternate]
        _ = h.tap.handle(.keyDown, hotkey)
        while !h.main.isEmpty { h.runMain() }
        let backspaces = h.sent.filter {
            $0.type == .keyDown && $0.getIntegerValueField(.keyboardEventKeycode) == Int64(MacKey.delete)
        }
        #expect(backspaces.count == 11)
        #expect(h.selections == [KeyLayout.fixtureUS.id])
        let after = try #require(h.metrics.report())
        #expect(after.contains("⌃⌥P, последние слова: слов 2"))
    }

    /// A report of the system ends the layout the keys showed: a space after it belongs to the
    /// reported layout, as after a switch by hand in the middle of a word.
    @Test func reportEndsTheUnreportedLayout() throws {
        let h = Harness()
        h.shared.update { $0.appMode = .manualOnly }
        type(h, "hel", in: .fixtureRussianPC)
        h.shared.update { $0.systemVersion += 1 }
        h.press(MacKey.space)
        let report = try #require(h.metrics.report())
        #expect(report.contains(TypingEngine.layoutChangedReason))
    }
}

/// Harness.runMain() runs inline. Fulfil pasteboard promises on the main thread as in the app.
@MainActor
extension KeyboardTapTests {
    private func pressPlainPaste(_ h: Harness) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: MacKey.v, keyDown: true)!
        event.flags = [.maskControl, .maskAlternate]
        return h.tap.handle(.keyDown, event) != nil
    }

    /// ⌃⌥V: ⌘V alone, with only the plain text in the clipboard; the formats come back later.
    @Test func plainPastePostsCommandVAndRestores() throws {
        let h = Harness()
        let item = NSPasteboardItem()
        item.setData(Data("{\\rtf1 bold}".utf8), forType: .rtf)
        item.setString("bold", forType: .string)
        h.board.clearContents()
        try #require(h.board.writeObjects([item]))
        #expect(!pressPlainPaste(h))
        try #require(h.main.count == 1)
        h.runMain()
        #expect(h.codes(h.sent) == [Int64(MacKey.v), Int64(MacKey.v)])
        #expect(h.sent.allSatisfy { $0.flags.contains(.maskCommand) && !$0.flags.contains(.maskControl) })
        #expect(h.sent.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) >> 32 == Injector.shortcutTag })
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == false)
        #expect(h.deliver().allSatisfy { $0 })
        // Only the longest wait is set until the application reads the text.
        try #require(h.delayed.count == 1)
        let read = h.board.string(forType: .string)
        #expect(read == "bold")
        try #require(h.delayed.count == 2)
        // Read at once: the shortest wait after ⌘V still holds, a clipboard tool may have read first.
        #expect(h.delays.last ?? 0 > KeyboardTap.plainPasteShortest - 0.1)
        h.delayed.removeLast()()
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)
        let report = h.metrics.report() ?? ""
        #expect(report.contains("вставок без форматирования 1"))
        #expect(report.contains("текст впервые прочитан через"))
        #expect(report.contains("форматы возвращены"))
        // The longest wait finds the work done and changes nothing.
        let version = h.board.changeCount
        h.delayed.removeFirst()()
        #expect(h.board.changeCount == version)
    }

    /// An application that never reads the text: the formats come back at the longest wait.
    @Test func plainPasteUnreadRestoresAtTheLongestWait() throws {
        let h = Harness()
        let item = NSPasteboardItem()
        item.setData(Data("{\\rtf1 bold}".utf8), forType: .rtf)
        item.setString("bold", forType: .string)
        h.board.clearContents()
        try #require(h.board.writeObjects([item]))
        #expect(!pressPlainPaste(h))
        h.runMain()
        try #require(h.delayed.count == 1)
        h.delayed.removeFirst()()
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)
        #expect(h.metrics.report()?.contains("текст не прочитан") == true)
    }

    /// Another application in front by the time the main thread runs: nothing is pasted or changed.
    @Test func plainPasteSkipsAfterAnotherApplicationCameForward() throws {
        let h = Harness()
        h.board.clearContents()
        h.board.setString("text", forType: .string)
        let version = h.board.changeCount
        #expect(!pressPlainPaste(h))
        h.pid = 43
        h.runMain()
        #expect(h.sent.isEmpty)
        #expect(h.board.changeCount == version)
    }

    /// A click into another field before the main thread runs: nothing is pasted or changed.
    @Test func plainPasteSkipsAfterAClick() throws {
        let h = Harness()
        try writeRich(on: h.board)
        let version = h.board.changeCount
        #expect(!pressPlainPaste(h))
        _ = h.tap.handle(.leftMouseDown, CGEvent(source: nil)!)
        h.runMain()
        #expect(h.sent.isEmpty)
        #expect(h.board.changeCount == version)
        #expect(h.delayed.isEmpty)
        #expect(h.metrics.report()?.contains("вставка без форматирования:") != true)
    }

    /// A finished paste lets go of the saved clipboard: after the read, at the longest wait, and
    /// when another application came forward.
    @Test(arguments: ["read", "unread", "cancelled"])
    func plainPasteReleasesTheSavedClipboard(ending: String) throws {
        let h = Harness()
        weak var paste: KeyboardTap.PlainPaste?
        weak var promise: Clipboard.PlainTextPromise?
        try autoreleasepool {
            try writeRich(on: h.board)
            #expect(!pressPlainPaste(h))
            if ending == "cancelled" { h.pid = 43 }
            h.runMain()
            paste = h.tap.lastPlainPaste
            promise = paste?.plain?.promise
            if ending != "cancelled" { try #require(promise != nil) }
            if ending == "read" { _ = h.board.string(forType: .string) }
            while !h.delayed.isEmpty { h.delayed.removeFirst()() }
        }
        #expect(paste == nil)
        #expect(promise == nil)
    }

    private func writeRich(on board: NSPasteboard) throws {
        let item = NSPasteboardItem()
        item.setData(Data("{\\rtf1 bold}".utf8), forType: .rtf)
        item.setString("bold", forType: .string)
        board.clearContents()
        try #require(board.writeObjects([item]))
    }

    /// Unbound, ⌃⌥V is the application's own shortcut.
    @Test func plainPasteUnboundPassesTheShortcut() {
        let h = Harness()
        h.shared.update { $0.bindings.set(.v, .off) }
        #expect(pressPlainPaste(h))
        #expect(h.main.isEmpty)
    }
}

extension KeyboardTapTests {
    @Test func staleEventsCannotCompleteANewBatch() throws {
        let h = Harness()
        try h.correct()
        h.runMain()
        try #require(!h.sent.isEmpty)
        h.click()
        try h.correct()
        #expect(h.deliver().allSatisfy { !$0 })
        #expect(!h.press(1))
        h.runMain()
        try #require(!h.sent.isEmpty)
        #expect(h.deliver().allSatisfy { $0 })
        #expect(h.sent.count == 1)
        #expect(h.deliver() == [true])
        #expect(h.press(2))
    }

    @Test func timedOutMainWorkCannotPostOrCancelItsSuccessor() throws {
        let h = Harness()
        try h.correct()
        let late = h.main.removeFirst()
        h.pump(0.35)
        // Nothing was posted: the space that started the replacement goes out as typed.
        #expect(h.codes(h.sent) == [Int64(MacKey.space)])
        #expect(h.deliver() == [true])
        try h.correct()
        late()
        h.pump(0.02)
        #expect(h.selections.isEmpty)
        #expect(h.sent.isEmpty)
        #expect(!h.press(0))
        h.runMain()
        #expect(h.selections == [KeyLayout.fixtureRussianPC.id])
        #expect(!h.sent.isEmpty)
    }

    @Test func failedLayoutSelectionReleasesKeysInOriginalLayout() throws {
        let h = Harness()
        try h.correct()
        #expect(!h.press(0))
        h.onSelect = { false }
        h.runMain()
        h.pump(0.02)
        // The space that started the replacement first, then the key held behind it.
        #expect(h.codes(h.sent) == [Int64(MacKey.space), 0])
        #expect(h.sent.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) >> 32 == Injector.replayTag })
        #expect(h.shared.read().current == 0)
        #expect(h.deliver() == [true, true])
        #expect(h.press(1))
    }

    @Test func cancelledReplacementReturnsTheTriggerWithItsRelease() throws {
        let h = Harness()
        try h.correct()
        #expect(!h.release(MacKey.space)) // held behind the replacement
        h.onSelect = { false }
        h.runMain()
        h.pump(0.02)
        #expect(h.codes(h.sent) == [Int64(MacKey.space), Int64(MacKey.space)])
        #expect(h.sent.map { $0.type } == [.keyDown, .keyUp])
        #expect(h.deliver() == [true, true])
        #expect(h.press(1))
    }

    @Test func postedReplacementNeverReturnsTheTrigger() throws {
        let h = Harness()
        try h.correct()
        h.runMain()
        let posted = h.sent.count
        try #require(posted == 26)
        h.sent.removeAll() // The batch went out, its acknowledgements are lost.
        h.pump(0.35)
        #expect(h.sent.isEmpty)
        #expect(h.press(1))
    }
}

/// ⌃⌥V is pasted only into the field and application it was pressed in.
@MainActor
extension KeyboardTapTests {
    /// Tab or Shift+Tab before the main thread runs: the key reaches the application, ⌘V is not
    /// sent and the clipboard is not touched.
    @Test(arguments: [false, true])
    func plainPasteTabBeforeMainCancels(shift: Bool) throws {
        let h = Harness()
        try writeRich(on: h.board)
        let version = h.board.changeCount
        try #require(!pressPlainPaste(h))
        _ = h.release(MacKey.v)
        let tab = CGEvent(keyboardEventSource: nil, virtualKey: MacKey.tab, keyDown: true)!
        tab.flags = shift ? .maskShift : []
        #expect(h.tap.handle(.keyDown, tab) != nil)
        try #require(h.main.count == 1)
        h.runMain()
        #expect(h.sent.isEmpty)
        #expect(h.board.changeCount == version)
        #expect(h.delayed.isEmpty)
    }

    /// A click in the window after ⌘V was sent, before it arrives: both events are dropped, the
    /// formats come back at once and the paste does not count.
    @Test func plainPasteClickBeforeDeliveryDrops() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        try #require(h.codes(h.sent) == [Int64(MacKey.v), Int64(MacKey.v)])
        h.click()
        #expect(h.deliver() == [false, false])
        try #require(h.main.count == 1)
        h.runMain()
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)
        let report = h.metrics.report() ?? ""
        #expect(report.contains("вставок без форматирования 0 (отменено до доставки ⌘V 1)"))
        #expect(report.contains("отменена: адресат сменился до доставки ⌘V, форматы возвращены"))
    }

    /// The user copies something new before the dropped paste is undone: the copy stays.
    @Test func plainPasteDroppedKeepsANewerCopy() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        h.click()
        #expect(h.deliver() == [false, false])
        h.board.clearContents()
        h.board.setString("newer", forType: .string)
        h.runMain()
        #expect(h.board.string(forType: .string) == "newer")
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == false)
    }

    /// Another application and back (A → B → A) before ⌘V arrives: dropped all the same; the next
    /// ⌃⌥V pastes once.
    @Test func plainPasteActivationBeforeDeliveryDropsAndTheNextOneWorks() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        try #require(h.sent.count == 2)
        h.pid = 43
        h.shared.update { $0.frontmostPID = 43; $0.appVersion += 1 }
        h.pid = 42
        h.shared.update { $0.frontmostPID = 42; $0.appVersion += 1 }
        #expect(h.deliver() == [false, false])
        while !h.main.isEmpty { h.runMain() }
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)

        try #require(!pressPlainPaste(h))
        h.runMain()
        #expect(h.deliver() == [true, true])
        #expect(h.metrics.report()?.contains("вставок без форматирования 1 (отменено до доставки ⌘V 1)") == true)
    }

    /// Run the old cancellation on main before the retry arrives. Only the retry can restore RTF.
    @Test func plainPasteLateEventLeavesTheNextPaste() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        let old = h.sent
        h.sent.removeAll()
        h.click()
        try #require(!pressPlainPaste(h))
        while !h.main.isEmpty { h.runMain() }
        let new = h.sent
        try #require(new.count == 2)
        h.sent = old
        #expect(h.deliver() == [false, false])
        while !h.main.isEmpty { h.runMain() }
        h.sent = new
        #expect(h.deliver() == [true, true])
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == false)
        let timerCount = h.delayed.count
        #expect(h.board.string(forType: .string) == "bold")
        try #require(h.delayed.count == timerCount + 1)
        h.delayed.removeLast()()
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)
        while !h.delayed.isEmpty { h.delayed.removeFirst()() }
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)
    }

    /// The first paste was read. Neither its short timer nor the two old deadlines may restore
    /// the rich data before the third paste is delivered.
    @Test func plainPasteThreeQuickPastesIgnoreOlderTimers() throws {
        let h = Harness()
        try writeRich(on: h.board)
        let rtf = try #require(h.board.data(forType: .rtf))
        for _ in 0..<2 {
            try #require(!pressPlainPaste(h))
            h.runMain()
            try #require(h.deliver() == [true, true])
            #expect(h.board.string(forType: .string) == "bold")
        }
        let oldTimers = h.delayed
        h.delayed.removeAll()
        try #require(!pressPlainPaste(h))
        h.runMain()
        for timer in oldTimers { timer() }
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == false)
        #expect(h.deliver() == [true, true])
        #expect(h.board.string(forType: .string) == "bold")
        while !h.delayed.isEmpty { h.delayed.removeFirst()() }
        #expect(h.board.data(forType: .rtf) == rtf)
        #expect(h.tap.lastPlainPaste == nil)
    }

    @Test func plainPasteRetryDoesNotInheritAnUnrelatedCopy() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        h.click()
        h.board.clearContents()
        h.board.setString("new", forType: .string)
        let version = h.board.changeCount
        try #require(!pressPlainPaste(h))
        h.runMain()
        #expect(h.deliver() == [false, false, true, true])
        while !h.main.isEmpty { h.runMain() }
        while !h.delayed.isEmpty { h.delayed.removeFirst()() }
        #expect(h.board.changeCount == version)
        #expect(h.board.string(forType: .string) == "new")
    }

    /// Once the formats are back, a queued ⌘V must not paste RTF. A clipboard tool can
    /// also trigger the short restore timer before the destination has received its event.
    @Test(arguments: [false, true])
    func plainPasteDeliveryAfterRestoreIsDropped(earlyRead: Bool) throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        try #require(h.sent.count == 2)
        try #require(h.delays == [KeyboardTap.plainPasteHold])
        if earlyRead {
            #expect(h.board.string(forType: .string) == "bold")
            try #require(h.delayed.count == 2)
        }
        h.delayed.removeLast()()
        try #require(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)
        #expect(h.shared.read().plainPaste == nil)
        #expect(h.deliver() == [false, false])
        #expect(h.metrics.report()?.contains("вставок без форматирования 0") == true)
    }

    @Test func plainPasteAlreadyPlainStillExpires() throws {
        let h = Harness()
        h.board.clearContents()
        h.board.setString("plain", forType: .string)
        let version = h.board.changeCount
        try #require(!pressPlainPaste(h))
        h.runMain()
        try #require(h.delays == [KeyboardTap.plainPasteHold])
        h.delayed.removeFirst()()
        #expect(h.deliver() == [false, false])
        #expect(h.board.changeCount == version)
    }

    @Test func plainPasteDeadlineCannotCancelANewerRequest() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        try #require(h.deliver() == [true, true])
        try #require(!pressPlainPaste(h))
        h.delayed.removeFirst()()
        h.runMain()
        #expect(h.deliver() == [true, true])
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == false)
        while !h.delayed.isEmpty { h.delayed.removeFirst()() }
        #expect(h.board.pasteboardItems?.first?.types.contains(.rtf) == true)
    }

    @Test func plainPasteUpAfterDeadlineStillPasses() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        try #require(h.sent.count == 2)
        try #require(h.tap.handle(.keyDown, h.sent[0]) != nil)
        h.delayed.removeFirst()()
        #expect(h.tap.handle(.keyUp, h.sent[1]) != nil)
        #expect(h.metrics.report()?.contains("вставок без форматирования 1") == true)
    }

    /// The down went through before the click: its up follows, the pair stays whole.
    @Test func plainPasteUpFollowsItsDown() throws {
        let h = Harness()
        try writeRich(on: h.board)
        try #require(!pressPlainPaste(h))
        h.runMain()
        let events = h.sent
        try #require(events.count == 2)
        #expect(h.tap.handle(events[0].type, events[0]) != nil)
        h.click()
        #expect(h.tap.handle(events[1].type, events[1]) != nil)
    }

    /// Other shortcuts of the app, Emoji & Symbols among them, carry no paste and pass as before.
    @Test func unnumberedShortcutStillPasses() {
        let h = Harness()
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down)!
            event.flags = [.maskControl, .maskCommand]
            event.setIntegerValueField(.eventSourceUserData, value: Injector.shortcutTag << 32)
            #expect(h.tap.handle(down ? .keyDown : .keyUp, event) != nil)
        }
    }
}
