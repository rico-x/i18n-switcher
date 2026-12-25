import AppKit
import Carbon
import I18NCore

/// What the tap asks the main thread to do.
enum TapNotice: Sendable {
    /// Left + right Shift: toggle auto-correction.
    case toggleAutoSwitch
    /// Double Shift undid an automatic correction of this word.
    case rejected(String, scope: String)
}

/// What to do with the selected text.
enum SelectionAction: String, Sendable {
    /// Double Shift: convert between the layouts.
    case pair = "Пара"
    case convert = "⇧⇧"
    /// ⌃⌥C: lower → Sentence → UPPER, Caps Lock typing fixed.
    case changeCase = "⌃⌥C"
    /// ⌃⌥T: Latin ↔ Cyrillic.
    case transliterate = "⌃⌥T"
}

/// Session event tap on its own `userInteractive` thread. Per key it does table lookups and
/// O(1) buffer updates; Accessibility, Text Input Sources and logging stay off this thread.
final class KeyboardTap: @unchecked Sendable {
    private let shared: SharedState
    private let metrics: Metrics
    private let probe: FocusProbe
    private let onMain: (@escaping @Sendable () -> Void) -> Void
    private let frontmostPID: () -> pid_t?
    private let selectLayout: (String) -> Bool
    private let notify: (TapNotice) -> Void
    /// The clipboard of "paste without formatting", and how its formats are given back later.
    private let pasteboard: NSPasteboard
    private let later: (TimeInterval, @escaping @Sendable () -> Void) -> Void
    /// The formats come back this long after the plain text was first read, but not before the
    /// shortest wait after ⌘V (the first reader may be a clipboard tool), and at the longest wait
    /// if nothing reads it.
    static let plainPasteAfterRead: TimeInterval = 0.5
    static let plainPasteShortest: TimeInterval = 1
    static let plainPasteHold: TimeInterval = 5
    /// One "paste without formatting", on the main thread.
    final class PlainPaste {
        fileprivate let serial: UInt32
        fileprivate let pid: pid_t
        fileprivate(set) var plain: Clipboard.PlainText?
        fileprivate var posted: UInt64 = 0
        fileprivate var readAt: UInt64 = 0
        fileprivate var done = false
        fileprivate init(serial: UInt32, pid: pid_t) {
            self.serial = serial
            self.pid = pid
        }
    }
    /// Main thread; lets tests see that a finished paste lets go of the saved clipboard.
    private(set) weak var lastPlainPaste: PlainPaste?
    /// Main thread: the paste whose ⌘V may still be dropped, so its formats come back at once.
    private var postedPlainPaste: PlainPaste?
    private var nextPlainPaste: UInt32 = 0
    /// Tap thread: the paste whose ⌘V down went through; its up goes the same way.
    private var plainPasteDown: UInt32 = 0
    /// Self-test mode: events tagged by SelfTest count as the user's typing.
    private let acceptsTestInput: Bool
    /// Set while a callback posts events, to keep its time out of the plain-event histogram.
    private var posted = false
    private var nextSelection: UInt32 = 0

    // Tap-thread state.
    private var engine = TypingEngine(detector: .app)
    private var sequencer = KeySequencer()
    private var singleShift = SingleTapDetector()
    private var shiftTaps = ShiftTapDetector()
    private var optionTaps = SingleTapDetector()
    private var shiftChord = ShiftChordDetector()
    private let injector: Injector
    private var nextBatch: UInt32 = 0
    private var exceptionsVersion = -1
    private var snapshot = SharedSnapshot()
    private var layoutsVersion = -1
    private var appVersion = -1
    private var activeContext: UInt64 = 0
    /// The app the last character key went to: double Shift reads the word before the caret only there.
    private var typedPID: pid_t = 0
    private var swallowKeyUp: UInt16?
    /// The key down being processed, with its arrival number; nil outside `process`.
    private var currentKey: HeldKey?
    /// The key that started the pending key-code replacement. Its character is part of the
    /// replacement, so a replacement cancelled before posting must give the key back.
    private var pendingTrigger: HeldKey?
    private var injectStartedAt: UInt64 = 0
    private var unicode = [UniChar](repeating: 0, count: 4)
    private var port: CFMachPort?
    /// A layout switch this tap made, while the system may still give keys the previous layout's
    /// characters: Electron apps do for 100 ms and more. Without it such a key looks like a switch
    /// back by hand, and the word in the middle of which the layout was switched is lost.
    /// Once the system has reported the new layout it holds until a key comes in that layout:
    /// with "Automatically switch to a document's input source" keys in the address bar of
    /// Firefox keep the previous layout's characters for many seconds, while Firefox prints the
    /// new layout.
    private struct OwnSwitch {
        var from: Int
        var to: Int
        /// When the switch was made or a key was last rewritten for it.
        var lastUse: UInt64
        /// The last report of the system seen: one for another layout ends the switch.
        var systemVersion: Int
        /// The system has reported the new layout.
        var confirmed = false
    }
    private var ownSwitch: OwnSwitch?
    /// How long an unconfirmed switch waits for its first key in the new layout.
    var ownSwitchWindow: UInt64 = 1_500_000_000
    /// A layout the characters of the keys showed while the system reported another one, with
    /// the report it was seen against. When "Automatically switch to a document's input source"
    /// gives an application its own layout back, macOS may send no report: keys without a
    /// character (space, Return, Backspace) then went to the reported layout, and every word was
    /// dropped as switched in the middle.
    private var observed: (layout: Int, systemVersion: Int)?

    /// Events kept, without text, for the report of a word dropped because one of its keys came
    /// in another layout than the first ones.
    private struct LayoutEvent {
        enum Kind: UInt8 { case key, own, system, app, apply, ownEnded }
        /// How the tap chose the layout of a key.
        enum Resolve: UInt8 { case current, special, noCharacter, replay, rewritten, caughtUp, match, ambiguous }
        var kind: Kind
        var time: UInt64
        /// Key: the layout chosen; own: the target; system: the layout reported; apply: the target.
        var layout = -1
        /// Key: the selected layout before; own: the previous one.
        var other = -1
        var resolve = Resolve.current
        /// Key: the word length after it; apply: the Backspaces.
        var count = 0
        /// Key: 0 a character, 1 Space, 2 Return, 3 Backspace; system: 1 if it followed our switch;
        /// apply: 1 if it was posted.
        var flag = 0
    }
    private var layoutEvents: [LayoutEvent] = []
    private var lastResolve = LayoutEvent.Resolve.current
    private var seenSystemVersion = 0
    private static let layoutEventCount = 40
    private var timeoutTimer: CFRunLoopTimer?

    init(shared: SharedState, metrics: Metrics, probe: FocusProbe, acceptsTestInput: Bool = false,
         notify: @escaping (TapNotice) -> Void = { _ in },
         injector: Injector = Injector(),
         onMain: @escaping (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         frontmostPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         pasteboard: NSPasteboard = .general,
         later: @escaping (TimeInterval, @escaping @Sendable () -> Void) -> Void = {
             DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
         },
         selectLayout: @escaping (String) -> Bool) {
        self.shared = shared
        self.metrics = metrics
        self.probe = probe
        self.acceptsTestInput = acceptsTestInput
        self.notify = notify
        self.injector = injector
        self.onMain = onMain
        self.frontmostPID = frontmostPID
        self.pasteboard = pasteboard
        self.later = later
        self.selectLayout = selectLayout
    }

    /// Creates the tap and its thread; false without Accessibility permission.
    func start() -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: tapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.port = port
        let thread = Thread { [self] in run(port) }
        thread.name = "i18n-switcher.tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    private func run(_ port: CFMachPort) {
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)

        // Drops the word buffer after the idle lifetime; a rare, tolerant wake-up.
        let expiry = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 5, 5, 0, 0) { [unowned self] _ in
            engine.expire(now: monotonicNow())
        }
        CFRunLoopTimerSetTolerance(expiry, 2)
        CFRunLoopAddTimer(loop, expiry, .commonModes)

        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopRun()
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let started = monotonicNow()
        posted = false
        let result = route(type, event)
        metrics.callback(monotonicNow() &- started, posted: posted)
        return result
    }

    private func route(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .keyDown:
            return key(event, down: true)
        case .keyUp:
            return key(event, down: false)
        case .flagsChanged:
            flagsChanged(event)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            metrics.update { $0.tapReenabled += 1 }
            resetContext("tap отключён системой")
            sequencer.timeout()
            injectStartedAt = 0
            flush()
        default:
            // A click may move the caret or focus.
            resetContext("щелчок мыши", focusChanged: true)
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: Keys

    private func key(_ event: CGEvent, down: Bool) -> Unmanaged<CGEvent>? {
        let userData = event.getIntegerValueField(.eventSourceUserData)
        let tag = userData >> 32
        if tag == Injector.copyTag {
            let serial = UInt32(truncatingIfNeeded: userData)
            if serial == 0 { return Unmanaged.passUnretained(event) } // --copy-test
            let state = shared.read()
            guard let request = state.selection, request.serial == serial, request.matches(state) else { return nil }
            if down { shared.update { $0.selection?.copyDelivered = true } }
            return Unmanaged.passUnretained(event)
        }
        if tag == Injector.shortcutTag {
            let serial = UInt32(truncatingIfNeeded: userData)
            if serial != 0 { return plainPasteKey(event, serial: serial, down: down) }
            if down { resetContext("сочетание от i18n-switcher") }
            return Unmanaged.passUnretained(event)
        }
        if tag == Injector.injectTag {
            let batch = UInt32(truncatingIfNeeded: userData)
            if batch != 0 {
                // A click or activation can also arrive *after* posting, before delivery.
                let state = shared.read()
                guard let pending = state.pendingKeycodes, pending.batch == batch else { return nil }
                guard pending.matches(state) else {
                    resetContext("изменился адресат замены")
                    return nil
                }
                if sequencer.injectPending == 1 {
                    shared.update { $0.pendingKeycodes = nil }
                    pendingTrigger = nil
                    recordSwitch(from: pending.source, to: pending.target)
                }
            } else if shared.read().pendingKeycodes != nil {
                // An older unnumbered event cannot acknowledge a numbered batch.
                return Unmanaged.passUnretained(event)
            }
            // The rest of a replacement cut short by a click.
            guard sequencer.injectedSeen() else { return nil }
            if sequencer.injectPending == 0 && injectStartedAt != 0 {
                metrics.appendSample(monotonicNow() &- injectStartedAt, to: \.injectRoundTrips)
                injectStartedAt = 0
            }
            flush()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let isReplay = tag == Injector.replayTag
        // A key while a modifier is down: a shortcut or a capital, not a gesture. A replay counts
        // only once it is known to be current: a stale one, dropped below, must not cancel the
        // selection request or the gesture of the field the user moved to.
        if down && !isReplay {
            cancelSelection()
            cancelPlainPaste()
            interruptGestures()
        }
        refresh()

        if isReplay {
            let held = HeldKey(keyCode: keyCode, down: down, flags: flags.rawValue, autorepeat: autorepeat,
                               sequence: UInt32(truncatingIfNeeded: userData))
            guard sequencer.replaySeen(held) else { return nil }
            if down {
                cancelSelection()
                cancelPlainPaste()
                interruptGestures()
            }
            currentKey = down ? held : nil
            let result = process(event, keyCode: keyCode, down: down, flags: flags)
            currentKey = nil
            flush()
            return result
        }

        let isTest = acceptsTestInput && tag == SelfTest.tag
        if !isTest && isForeignSynthetic(event) && !snapshot.acceptSynthetic {
            // Text expanders, remote control: not the user's typing.
            let pid = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
            resetContext("нажатие от другой программы (pid \(pid))")
            metrics.update {
                $0.foreignKeys += 1
                $0.lastForeignPID = pid
            }
            return Unmanaged.passUnretained(event)
        }
        guard sequencer.user(HeldKey(keyCode: keyCode, down: down, flags: flags.rawValue, autorepeat: autorepeat)) else {
            metrics.update { $0.heldKeys += 1 }
            return nil
        }
        currentKey = down ? HeldKey(keyCode: keyCode, down: true, flags: flags.rawValue, autorepeat: autorepeat,
                                    sequence: sequencer.lastSequence) : nil
        let result = process(event, keyCode: keyCode, down: down, flags: flags)
        currentKey = nil
        return result
    }

    private func process(_ event: CGEvent, keyCode: UInt16, down: Bool, flags: CGEventFlags) -> Unmanaged<CGEvent>? {
        if !down {
            if swallowKeyUp == keyCode {
                swallowKeyUp = nil
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        if let gesture = hotkey(keyCode: keyCode, flags: flags) {
            swallowKeyUp = keyCode
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                perform(gesture)
            }
            return nil
        }
        // "Without auto-correction" apps keep the word buffer for double Shift.
        if snapshot.paused || snapshot.appMode == .off {
            engine.resetContext("пауза или приложение отключено", now: monotonicNow())
            return Unmanaged.passUnretained(event)
        }

        let info = KeyEventInfo(keyCode: keyCode, shift: flags.contains(.maskShift),
                                capsLock: flags.contains(.maskAlphaShift),
                                shortcutModifier: !flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate]),
                                timestamp: monotonicNow())
        let current = snapshot.current
        let layout = resolveLayout(event, keyCode: keyCode, info: info)
        let wasEmpty = engine.currentWordLength == 0
        let length = engine.currentWordLength, finished = engine.wordsFinished
        activeContext = engine.contextGeneration
        let swallow = engine.keyDown(info, layout: layout) { self.apply($0) }
        if !info.shortcutModifier && !MacKey.isNavigation(keyCode) { typedPID = snapshot.frontmostPID }
        noteLayoutEvent(LayoutEvent(kind: .key, time: info.timestamp, layout: layout ?? -1, other: current ?? -1,
                                    resolve: lastResolve, count: engine.currentWordLength,
                                    flag: keyCode == MacKey.space ? 1 : keyCode == MacKey.returnKey ? 2
                                        : keyCode == MacKey.delete ? 3 : 0))
        if engine.lastClear == TypingEngine.layoutChangedReason && engine.lastClearAt == info.timestamp {
            reportLayoutIncident(length: length, now: info.timestamp)
        }
        if engine.wordsFinished != finished { noteWord(length: length, layout: layout) }
        if acceptsTestInput {
            SelfTest.trace.add("tap   key kc=\(keyCode) layout=\(layout.map(String.init) ?? "-") current=\(snapshot.current.map(String.init) ?? "-") word=\(engine.currentWordLength) swallow=\(swallow)")
        }
        if wasEmpty && engine.currentWordLength == 1 &&
            (snapshot.strictField || snapshot.manualAddressBar) {
            probe.ensure(context: engine.contextGeneration, pid: snapshot.frontmostPID)
        }
        if swallow {
            swallowKeyUp = keyCode
            metrics.update { $0.corrections += 1 }
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func flagsChanged(_ event: CGEvent) {
        let tag = event.getIntegerValueField(.eventSourceUserData) >> 32
        if tag == Injector.injectTag || tag == Injector.replayTag || tag == Injector.copyTag { return }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if keyCode == MacKey.capsLock {
            interruptGestures()
            return
        }
        let flags = event.flags
        let now = monotonicNow()
        let command: CGEventFlags = [.maskCommand, .maskControl, .maskSecondaryFn]

        // Left + right Shift toggles auto-correction; while both are down it is no double Shift.
        let chord = shiftChord.flagsChanged(left: flags.rawValue & Self.leftShiftBit != 0,
                                            right: flags.rawValue & Self.rightShiftBit != 0,
                                            otherModifiers: !flags.isDisjoint(with: command.union(.maskAlternate)))
        if chord || shiftChord.isChord {
            singleShift.interrupt()
            shiftTaps.interrupt()
            optionTaps.interrupt()
            if chord {
                refresh()
                perform(.chord)
                if acceptsTestInput { SelfTest.trace.add("tap   ⇧+⇧ chord") }
            }
            return
        }

        let doubleShift = shiftTaps.flagsChanged(shift: flags.contains(.maskShift),
                                                 otherModifiers: !flags.isDisjoint(with: command.union(.maskAlternate)), now: now)
        let optionTap = optionTaps.flagsChanged(pressed: flags.contains(.maskAlternate),
                                                otherModifiers: !flags.isDisjoint(with: command.union(.maskShift)), now: now)
        let single = singleShift.flagsChanged(pressed: flags.contains(.maskShift),
            otherModifiers: !flags.isDisjoint(with: command.union(.maskAlternate)), now: now)
        guard doubleShift || optionTap || single else { return }
        refresh()
        if optionTap { perform(.option) }
        else if doubleShift && snapshot.bindings[.doubleShift] != .off { perform(.doubleShift) }
        else if single && (keyCode == 56 || keyCode == 60) { perform(keyCode == 56 ? .left : .right) }
    }

    /// Non-editing commands stay available during a replacement and in disabled apps.
    private func allows(_ action: Binding) -> Bool {
        guard !snapshot.paused else { return false }
        switch action {
        case .off: return false
        case .auto, .toggle, .english, .russian: return true
        default: return snapshot.appMode != .off && sequencer.isIdle
        }
    }

    private func perform(_ gesture: Gesture) {
        let action = snapshot.bindings[gesture]
        guard allows(action) else { return }
        switch action {
        case .off: return
        case .fix: manualFix(gesture: gesture.title)
        case .auto: notify(.toggleAutoSwitch)
        case .changeCase, .transliterate:
            resetContext("сочетание " + gesture.title)
            requestSelection(action == .changeCase ? .changeCase : .transliterate)
        case .pair:
            guard snapshot.manualPair.count == 2 else { return }
            resetContext("ручная пара")
            requestSelection(.pair)
        case .phrase: fixPhrase(gesture: gesture.title)
        case .plainPaste:
            resetContext("вставка без форматирования")
            pastePlain(gesture: gesture.title)
        case .toggle, .english, .russian:
            let target = action == .toggle ? snapshot.current.flatMap { engine.counterpart(of: $0) }
                : snapshot.layouts.firstIndex { $0.language == (action == .english ? .english : .russian) }
            guard let target else { return }
            cancelSelection()
            engine.resetContext("смена раскладки " + gesture.title, now: monotonicNow())
            guard target != snapshot.current else { return }
            switchLayout(to: target)
            metrics.update { $0.manualSwitches += 1 }
        }
    }

    private static let leftShiftBit: UInt64 = 0x02  // NX_DEVICELSHIFTKEYMASK
    private static let rightShiftBit: UInt64 = 0x04 // NX_DEVICERSHIFTKEYMASK

    /// Double Shift or a single Option: undo the last correction, convert the word or the selection.
    private func manualFix(gesture: String) {
        guard !snapshot.paused, snapshot.appMode != .off, sequencer.isIdle else { return }
        activeContext = engine.contextGeneration
        let fixed = engine.fixLast(now: monotonicNow(), apply: { self.apply($0, manual: true) })
        if acceptsTestInput { SelfTest.trace.add("tap   \(gesture) fixLast=\(fixed)") }
        if fixed {
            noteManualFix(gesture)
            if let word = engine.takeRejected(), snapshot.learnFromUndo, !word.isEmpty {
                if let scope = snapshot.learningScope { notify(.rejected(word, scope: scope)) }
            }
        } else {
            let line = "\(gesture): \(engine.diagnosis(now: monotonicNow())), режим \(snapshot.appMode.rawValue)"
            let pid = snapshot.frontmostPID
            metrics.update { data in
                data.manualMisses.append((pid, line))
                if data.manualMisses.count > 10 { data.manualMisses.removeFirst() }
            }
            requestSelection(.convert)
        }
    }

    /// Which gesture worked, where and on how many words, without the text.
    private func noteManualFix(_ gesture: String) {
        let pid = snapshot.frontmostPID, words = engine.lastFixedWords, time = Date()
        metrics.update { data in
            data.manualFixes += 1
            data.manualLog.append((pid, time, "\(gesture): слов \(words)"))
            if data.manualLog.count > 20 { data.manualLog.removeFirst() }
        }
    }

    /// "Последние слова": the words typed last, from the buffer; the field is not read.
    private func fixPhrase(gesture: String) {
        activeContext = engine.contextGeneration
        let fixed = engine.fixPhrase(now: monotonicNow(), apply: { self.apply($0, manual: true) })
        if acceptsTestInput { SelfTest.trace.add("tap   \(gesture) fixPhrase=\(fixed)") }
        if fixed {
            noteManualFix("\(gesture), последние слова")
        } else {
            let line = "\(gesture), последние слова: \(engine.diagnosis(now: monotonicNow())), режим \(snapshot.appMode.rawValue)"
            let pid = snapshot.frontmostPID
            metrics.update { data in
                data.manualMisses.append((pid, line))
                if data.manualMisses.count > 10 { data.manualMisses.removeFirst() }
            }
        }
    }

    /// "Paste without formatting": ⌘V with only the plain text of the clipboard in it; the other
    /// formats come back once the application has read it. The text is never typed.
    private func pastePlain(gesture: String) {
        let pid = snapshot.frontmostPID, app = snapshot.appVersion
        nextPlainPaste = nextPlainPaste == .max ? 1 : nextPlainPaste + 1
        let request = PlainPasteRequest(serial: nextPlainPaste, pid: pid, appVersion: app)
        snapshot.plainPaste = request
        shared.update { $0.plainPaste = request }
        onMain { [self] in
            // A click or a key, Tab included, clears the request.
            func current() -> Bool { frontmostPID() == pid && request.matches(shared.read()) }
            guard current() else {
                shared.takePlainPaste(serial: request.serial)
                return
            }
            let paste = PlainPaste(serial: request.serial, pid: pid)
            lastPlainPaste = paste
            let previous = postedPlainPaste
            guard let plain = Clipboard.preparePlainText(on: pasteboard, reusing: previous?.plain,
                                                        onRead: { [weak self, weak paste] in
                guard let self, let paste, !paste.done else { return }
                paste.readAt = monotonicNow()
                // Read before ⌘V: another program; the application's own read cannot be seen now.
                guard paste.posted != 0 else { return }
                let since = TimeInterval(paste.readAt &- paste.posted) / 1e9
                let delay = max(Self.plainPasteAfterRead, Self.plainPasteShortest - since)
                later(delay) { [self, weak paste] in
                    if let paste { self.finishPlainPaste(paste) }
                }
            }) else {
                shared.takePlainPaste(serial: request.serial)
                let line = "\(gesture), вставка без форматирования: в буфере обмена нет текста, запись конфиденциальная или её нельзя сохранить"
                metrics.update { data in
                    data.manualMisses.append((pid, line))
                    if data.manualMisses.count > 10 { data.manualMisses.removeFirst() }
                }
                return
            }
            // Only the newest paste owns the saved formats. The previous request may still
            // have a cancellation or a timer queued on main, even after its ⌘V was dropped.
            if let previous, previous.plain?.version == plain.version {
                paste.readAt = previous.readAt
                previous.done = true
                previous.plain = nil
                postedPlainPaste = nil
            }
            guard current(), pasteboard.changeCount == plain.version else {
                paste.done = true
                Clipboard.finishPlainText(plain, on: pasteboard)
                shared.takePlainPaste(serial: request.serial)
                return
            }
            paste.posted = monotonicNow()
            // The tap checks the request again when the events reach it, and clears it then.
            injector.shortcut(MacKey.v, flags: .maskCommand, serial: request.serial)
            if acceptsTestInput { SelfTest.trace.add("tap   \(gesture) вставка без форматирования") }
            guard plain.saved != nil else {
                // Plain text needs no restore, but its undelivered shortcut must still expire.
                later(Self.plainPasteHold) { [shared] in
                    shared.takePlainPaste(serial: request.serial)
                }
                return
            }
            paste.plain = plain
            postedPlainPaste = paste
            later(Self.plainPasteHold) { [self, weak paste] in
                if let paste { finishPlainPaste(paste) }
            }
        }
    }

    /// Tap thread: the ⌘V of a "paste without formatting" reaches the tap. It goes on only while
    /// its request stands for the same application; otherwise it is dropped, unless its down
    /// already went through, so the pair stays whole. A late event of an old paste leaves the
    /// current request alone.
    private func plainPasteKey(_ event: CGEvent, serial: UInt32, down: Bool) -> Unmanaged<CGEvent>? {
        guard down else {
            guard plainPasteDown == serial else { return nil }
            plainPasteDown = 0
            return Unmanaged.passUnretained(event)
        }
        refresh() // an application switch clears the request
        let accepted = shared.takePlainPaste(serial: serial)
        if snapshot.plainPaste?.serial == serial { snapshot.plainPaste = nil }
        guard accepted else {
            metrics.update { $0.cancelledPlainPastes += 1 }
            onMain { [self] in cancelPlainPaste(serial: serial) }
            return nil
        }
        plainPasteDown = serial
        resetContext("сочетание от i18n-switcher")
        metrics.update { $0.plainPastes += 1 }
        return Unmanaged.passUnretained(event)
    }

    /// Tap thread: a key, a click or a reset; a request not yet delivered is void.
    private func cancelPlainPaste() {
        guard let request = snapshot.plainPaste else { return }
        snapshot.plainPaste = nil
        shared.takePlainPaste(serial: request.serial)
    }

    /// Main thread: the ⌘V of this paste was dropped; the formats come back at once.
    private func cancelPlainPaste(serial: UInt32) {
        guard let paste = postedPlainPaste, paste.serial == serial else { return }
        finishPlainPaste(paste, cancelled: true)
    }

    /// Main thread: the formats go back once, and the report says when the text was read.
    private func finishPlainPaste(_ paste: PlainPaste, cancelled: Bool = false) {
        if postedPlainPaste === paste { postedPlainPaste = nil }
        guard !paste.done, let plain = paste.plain else { return }
        paste.done = true
        paste.plain = nil
        shared.takePlainPaste(serial: paste.serial)
        let restored = Clipboard.finishPlainText(plain, on: pasteboard)
        var line = cancelled ? "отменена: адресат сменился до доставки ⌘V"
            : paste.readAt == 0 ? "текст не прочитан за \(Int(Self.plainPasteHold)) с"
            : paste.readAt < paste.posted ? "первое чтение было до ⌘V"
            : "текст впервые прочитан через \((paste.readAt &- paste.posted) / 1_000_000) мс"
        line += restored ? ", форматы возвращены" : ", буфер уже изменён, форматы не возвращены"
        metrics.update { data in
            data.plainPasteLog.append((paste.pid, line))
            if data.plainPasteLog.count > 10 { data.plainPasteLog.removeFirst() }
        }
    }

    /// Match by physical key. Pass through shortcuts whose actions cannot run.
    private func hotkey(keyCode: UInt16, flags: CGEventFlags) -> Gesture? {
        guard flags.contains(.maskControl), flags.contains(.maskAlternate),
              flags.isDisjoint(with: [.maskCommand, .maskShift]) else { return nil }
        switch keyCode {
        case MacKey.c where allows(snapshot.bindings[.c]): return .c
        case MacKey.t where allows(snapshot.bindings[.t]): return .t
        case MacKey.v where allows(snapshot.bindings[.v]): return .v
        case 35 where allows(snapshot.bindings[.p]): return .p
        default: return nil
        }
    }

    private func interruptGestures() {
        singleShift.interrupt()
        shiftTaps.interrupt()
        optionTaps.interrupt()
        shiftChord.interrupt()
    }

    // MARK: Selection

    private func cancelSelection() {
        guard snapshot.selection != nil else { return }
        snapshot.selection = nil
        shared.update { $0.selection = nil }
    }

    /// Nothing typed to fix: asks Accessibility for the selection off this thread; the answer
    /// comes back to this thread's run loop.
    private func requestSelection(_ action: SelectionAction) {
        guard snapshot.frontmostPID > 0 else { return }
        nextSelection = nextSelection == .max ? 1 : nextSelection + 1
        let request = SelectionRequest(serial: nextSelection, pid: snapshot.frontmostPID,
                                       appVersion: snapshot.appVersion, layoutsVersion: snapshot.layoutsVersion)
        snapshot.selection = request
        shared.update { $0.selection = request }
        let loop = CFRunLoopGetCurrent()!
        let context = engine.contextGeneration
        let recover = action == .convert && typedPID == snapshot.frontmostPID && engine.mayReadFieldWord(now: monotonicNow())
        probe.readSelection(request, origin: recover ? engine.caretOrigin : nil, deadline: engine.caretDeadline, isCurrent: { [self] in
            !IsSecureEventInputEnabled() && frontmostPID() == request.pid && request.matches(shared.read())
        }, copyDelivered: { [shared] in
            let current = shared.read().selection
            return current?.serial == request.serial && current?.copyDelivered == true
        }) { [weak self] result, viaClipboard in
            guard let self else { return }
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
                let state = self.shared.read()
                guard state.selection?.serial == request.serial else { return }
                self.cancelSelection()
                guard request.matches(state) else { return }
                switch result {
                case .selection(let text):
                    self.finishSelection(text, viaClipboard: viaClipboard, context: context, action: action)
                case .beforeCaret(let before):
                    self.finishSelection(nil, beforeCaret: before, viaClipboard: false, context: context, action: action)
                case .cancelled:
                    return
                }
            }
            CFRunLoopWakeUp(loop)
        }
    }

    /// Converts the selection and selects the result again, so another press converts it back
    /// (or, for the case, on to the next one). Without a selection, ⇧⇧ converts the word before the
    /// caret if only Right arrow or End dropped the buffer (`mayReadFieldWord`), otherwise switches
    /// the layout.
    private func finishSelection(_ text: String?, beforeCaret: String? = nil, viaClipboard: Bool,
                                 context: UInt64, action: SelectionAction) {
        refresh()
        // Typing or a click since the request: the user moved on.
        guard engine.contextGeneration == context, engine.currentWordLength == 0,
              !snapshot.paused, snapshot.appMode != .off, sequencer.isIdle else { return }
        if acceptsTestInput {
            SelfTest.trace.add("tap   \(action.rawValue) selection=\(text?.debugDescription ?? "nil") clipboard=\(viaClipboard) caret=\(beforeCaret.map { "\($0.count) симв." } ?? "-")")
        }
        if action == .pair {
            guard let text, let source = snapshot.current, snapshot.layouts.indices.contains(source),
                  let other = snapshot.manualPair.first(where: { $0 != snapshot.layouts[source].id }),
                  snapshot.manualPair.contains(snapshot.layouts[source].id),
                  let target = snapshot.layouts.firstIndex(where: { $0.id == other }) else { return }
            let converted = Transforms.mapKeys(text, from: snapshot.layouts[source], to: snapshot.layouts[target])
            guard converted != text else { return }
            activeContext = context
            if apply(Replacement(remove: 0, text: converted, boundary: nil, switchTo: target,
                                 selectBack: snapshot.reselect(converted.count)), manual: true) {
                engine.resetContext("ручная пара", now: monotonicNow())
                metrics.update { $0.selectionFixes += 1 }
            }
            return
        }
        if action != .convert {
            guard let text else { return }
            let converted = action == .changeCase ? Transforms.cycleCase(text)
                : Transforms.transliterateSelection(text, russian: Detector.app.model(.russian))
            guard converted != text else { return }
            activeContext = engine.contextGeneration
            let replacement = Replacement(remove: 0, text: converted, boundary: nil, switchTo: nil,
                                          selectBack: snapshot.reselect(converted.count))
            if apply(replacement, manual: true) {
                engine.resetContext("заменено выделение (\(action.rawValue))", now: monotonicNow())
                metrics.update {
                    if action == .changeCase { $0.caseChanges += 1 } else { $0.transliterations += 1 }
                    if viaClipboard { $0.selectionViaClipboard += 1 }
                }
            }
            return
        }
        let layouts = snapshot.layouts
        guard let current = snapshot.current, let other = engine.counterpart(of: current), other < layouts.count else {
            return
        }
        if let text {
            let converted = Transforms.convertSelection(text, first: layouts[current], second: layouts[other])
            if converted != text {
                var target = other
                for scalar in converted.unicodeScalars.reversed() {
                    if layouts[current].language?.isLetter(scalar) == true { target = current; break }
                    if layouts[other].language?.isLetter(scalar) == true { target = other; break }
                }
                activeContext = engine.contextGeneration
                let replacement = Replacement(remove: 0, text: converted, boundary: nil, switchTo: target,
                                              selectBack: snapshot.reselect(converted.count))
                if apply(replacement, manual: true) {
                    engine.resetContext("заменено выделение", now: monotonicNow())
                    metrics.update {
                        $0.selectionFixes += 1
                        if viaClipboard { $0.selectionViaClipboard += 1 }
                    }
                    return
                }
            }
        }
        if text == nil, let beforeCaret, typedPID == snapshot.frontmostPID, engine.mayReadFieldWord(now: monotonicNow()) {
            activeContext = engine.contextGeneration
            if engine.fixText(beforeCaret, current: current, now: monotonicNow(), apply: { self.apply($0, manual: true) }) {
                noteManualFix("Слово перед курсором из поля")
                metrics.update { $0.caretFixes += 1 }
                return
            }
        }
        switchLayout(to: other)
        metrics.update { $0.manualSwitches += 1 }
    }

    // MARK: Replacement

    /// Called from inside the engine; must not touch `engine`.
    /// A manual action (double Shift) works in every app and skips the field check: the user
    /// asked for it. Secure fields never reach the tap.
    private func apply(_ replacement: Replacement, manual: Bool = false) -> Bool {
        if acceptsTestInput {
            SelfTest.trace.add("tap   apply remove=\(replacement.remove) text=\(replacement.text.debugDescription) switchTo=\(replacement.switchTo.map(String.init) ?? "-") field=\(probe.allows(context: activeContext, pid: snapshot.frontmostPID))")
        }
        if !manual && ((snapshot.strictField && !probe.allows(context: activeContext, pid: snapshot.frontmostPID))
            || (snapshot.manualAddressBar && !probe.outsideAddressBar(context: activeContext))) {
            metrics.update { $0.blockedByField += 1 }
            return false
        }
        let target = replacement.switchTo.flatMap { $0 < snapshot.layouts.count ? $0 : nil }
        if snapshot.keycodeTyping, let typing = target ?? snapshot.current, typing < snapshot.layouts.count {
            // Key codes take their characters from the layout selected when the events are made:
            // switch first, then post from the main thread. The count is known now, so user keys
            // pressed meanwhile are held behind them.
            let steps = Injector.plan(replacement, keyLayout: snapshot.layouts[typing])
            guard !steps.isEmpty else { return false }
            if let target {
                guard snapshot.frontmostPID > 0 else { return false }
                deferKeycodes(steps, target: target)
                return true
            }
            return postImmediately(steps)
        }
        let posted = postImmediately(Injector.plan(replacement))
        noteLayoutEvent(LayoutEvent(kind: .apply, time: monotonicNow(), layout: target ?? -1,
                                    count: replacement.remove, flag: posted ? 1 : 0))
        guard posted else { return false }
        if let target { switchLayout(to: target) }
        return true
    }

    private func postImmediately(_ steps: [Injector.Step]) -> Bool {
        let count = injector.post(steps)
        guard count > 0 else { return false }
        posted = true
        sequencer.injected(count: count)
        injectStartedAt = monotonicNow()
        armTimeout()
        return true
    }

    private func deferKeycodes(_ steps: [Injector.Step], target: Int) {
        nextBatch = nextBatch == .max ? 1 : nextBatch + 1
        let pending = PendingKeycodes(batch: nextBatch, pid: snapshot.frontmostPID, appVersion: snapshot.appVersion,
                                      layoutsVersion: snapshot.layoutsVersion, source: snapshot.current, target: target)
        let id = snapshot.layouts[target].id
        let loop = CFRunLoopGetCurrent()!
        shared.update { $0.pendingKeycodes = pending }
        pendingTrigger = currentKey
        posted = true
        sequencer.injected(count: steps.count * 2)
        injectStartedAt = monotonicNow()
        armTimeout()
        onMain { [self] in
            // NSWorkspace may already have changed before the activation notification.
            func current() -> Bool { frontmostPID() == pending.pid && pending.matches(shared.read()) }
            let lostFocus: Bool
            if current() {
                let selected = selectLayout(id)
                lostFocus = !current()
                if selected && !lostFocus {
                    // Claim the batch under the lock: a tap that gave up on it meanwhile (timeout)
                    // has already given the trigger key back, and the events must not follow.
                    var claimed = false
                    shared.update {
                        if $0.pendingKeycodes?.batch == pending.batch {
                            $0.pendingKeycodes?.posted = true
                            claimed = true
                        }
                    }
                    if claimed { _ = injector.post(steps, batch: pending.batch) }
                    return
                }
            } else {
                lostFocus = true
            }
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [self] in
                let state = shared.read()
                guard state.pendingKeycodes?.batch == pending.batch else { return }
                cancelKeycodes(discardHeld: lostFocus || !pending.matches(state))
                resetContext("отменена отложенная замена")
                flush()
            }
            CFRunLoopWakeUp(loop)
        }
    }

    /// Tap thread only. Never replay a previous field's keystrokes into a new one.
    private func cancelKeycodes(discardHeld: Bool) {
        var posted = false
        shared.update {
            posted = $0.pendingKeycodes?.posted ?? false
            $0.pendingKeycodes = nil
        }
        sequencer.cancelInjection(discardHeld: discardHeld)
        // Nothing was posted and the field is the same: the space, punctuation or letter that
        // started the replacement goes out as typed, ahead of the keys held behind it.
        if !discardHeld && !posted, let trigger = pendingTrigger { sequencer.restore(trigger) }
        pendingTrigger = nil
        injectStartedAt = 0
        swallowKeyUp = nil
        ownSwitch = nil
    }

    private func switchLayout(to target: Int) {
        let id = snapshot.layouts[target].id
        recordSwitch(from: snapshot.current, to: target)
        onMain { [self] in _ = selectLayout(id) }
    }

    /// A deferred switch becomes visible only once its events have passed the tap.
    private func recordSwitch(from previous: Int?, to target: Int) {
        if let previous, previous != target {
            noteLayoutEvent(LayoutEvent(kind: .own, time: monotonicNow(), layout: target, other: previous))
            ownSwitch = OwnSwitch(from: previous, to: target, lastUse: monotonicNow(),
                                  systemVersion: shared.read().systemVersion)
        } else {
            ownSwitch = nil
        }
        snapshot.current = target
        shared.update {
            if $0.appVersion == snapshot.appVersion && $0.layoutsVersion == snapshot.layoutsVersion {
                $0.current = target
            }
        }
    }

    private func flush() {
        let keys = sequencer.takeFlush()
        guard !keys.isEmpty else { return }
        var layout: KeyLayout?
        if let current = snapshot.current, current < snapshot.layouts.count {
            layout = snapshot.layouts[current]
        } else {
            metrics.update { $0.replayLayoutMisses += keys.count }
        }
        _ = injector.replay(keys, layout: layout)
        posted = true
        armTimeout()
    }

    private func armTimeout() {
        let deadline = CFAbsoluteTimeGetCurrent() + 0.25
        if let timeoutTimer {
            CFRunLoopTimerSetNextFireDate(timeoutTimer, deadline)
            return
        }
        // A fired one-shot cannot be reused. Clear it *before* flushing: the replay
        // may need its own watchdog while this callback is still on the stack.
        timeoutTimer = CFRunLoopTimerCreateWithHandler(nil, deadline, 0, 0, 0) { [weak self] _ in
            self?.timeoutTimer = nil
            self?.sequencerTimeout()
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timeoutTimer, .commonModes)
    }

    private func sequencerTimeout() {
        guard !sequencer.isIdle else { return }
        metrics.update { $0.timeouts += 1 }
        let state = shared.read()
        if let pending = state.pendingKeycodes {
            cancelKeycodes(discardHeld: !pending.matches(state))
            resetContext("истекло время отложенной замены")
        }
        sequencer.timeout()
        injectStartedAt = 0
        flush()
    }

    // MARK: Helpers

    private func refresh() {
        let state = shared.read()
        if let pending = state.pendingKeycodes, !pending.matches(state) {
            resetContext("изменился адресат замены")
        }
        if state.layoutsVersion != layoutsVersion {
            layoutsVersion = state.layoutsVersion
            engine.setLayouts(state.layouts)
            observed = nil
        }
        if state.appVersion != appVersion {
            noteLayoutEvent(LayoutEvent(kind: .app, time: monotonicNow()))
            appVersion = state.appVersion
            ownSwitch = nil
            observed = nil
            resetContext("другое приложение", focusChanged: true)
            engine.keepsPhrase = state.bindings.actions.values.contains(.phrase)
        }
        if state.exceptionsVersion != exceptionsVersion {
            exceptionsVersion = state.exceptionsVersion
            engine.exceptions = state.wordExceptions
        }
        engine.autoSwitch = state.autoSwitch && state.appMode == .normal
        engine.correctsMidWord = state.midWord && !state.boundaryOnly
        engine.commandLine = state.terminal
        // The system reported a layout: ours confirms the switch, any other one (⌃Space, the menu,
        // another app's layout) ends it, even with no key typed in between.
        if state.systemVersion != seenSystemVersion {
            seenSystemVersion = state.systemVersion
            noteLayoutEvent(LayoutEvent(kind: .system, time: state.systemReportedAt, layout: state.systemCurrent ?? -1,
                                        flag: state.systemReportAnswered ? 1 : 0))
        }
        if let own = ownSwitch, state.systemVersion != own.systemVersion {
            if state.systemCurrent == own.to {
                ownSwitch?.systemVersion = state.systemVersion
                ownSwitch?.confirmed = true
            } else {
                noteLayoutEvent(LayoutEvent(kind: .ownEnded, time: monotonicNow(), layout: own.to))
                ownSwitch = nil
            }
        }
        snapshot = state
        if let own = ownSwitch, own.to < state.layouts.count { snapshot.current = own.to }
        if let seen = observed {
            if ownSwitch == nil, seen.systemVersion == state.systemVersion, seen.layout < state.layouts.count {
                snapshot.current = seen.layout
            } else {
                observed = nil
            }
        }
    }

    private func resetContext(_ reason: String, focusChanged: Bool = false) {
        cancelSelection()
        cancelPlainPaste()
        if injectStartedAt != 0 && shared.read().pendingKeycodes != nil {
            cancelKeycodes(discardHeld: true)
        } else if focusChanged && sequencer.injectPending > 0 {
            // Posted, but the click is ahead of the rest: it must not reach the place clicked.
            sequencer.discardInFlight()
            injectStartedAt = 0
            metrics.update { $0.cutReplacements += 1 }
        } else if focusChanged && sequencer.replayPending > 0 && sequencer.injectPending == 0 {
            // The replacement finished, but its held keys have not reached the field yet.
            sequencer.cancelInjection(discardHeld: true)
        }
        let length = engine.currentWordLength, finished = engine.wordsFinished
        engine.resetContext(reason, now: monotonicNow())
        if engine.wordsFinished != finished { noteWord(length: length, layout: snapshot.current) }
        interruptGestures()
    }

    /// Once per word, off the per-key path: what the engine decided and why.
    private func noteWord(length: Int, layout: Int?) {
        let name = layout.flatMap { $0 < snapshot.layouts.count ? snapshot.layouts[$0].language : nil }
            .map { $0 == .english ? "EN" : "RU" } ?? "-"
        let line = "\(length) зн., \(name), \(snapshot.appMode.rawValue)\(snapshot.autoSwitch ? "" : ", авто выкл") → \(engine.lastOutcome)"
        let pid = snapshot.frontmostPID
        metrics.update { data in
            data.recentWords.append((pid, line))
            if data.recentWords.count > 20 { data.recentWords.removeFirst() }
        }
    }

    /// The layout that produced this key: the selected one, unless the character in the event
    /// matches exactly one other layout (the notification about a switch has not arrived yet).
    private func resolveLayout(_ event: CGEvent, keyCode: UInt16, info: KeyEventInfo) -> Int? {
        lastResolve = .current
        guard let current = snapshot.current, current < snapshot.layouts.count else { return nil }
        if keyCode == MacKey.space || keyCode == MacKey.returnKey || keyCode == MacKey.delete {
            lastResolve = .special
            return current
        }
        var length = 0
        unicode.withUnsafeMutableBufferPointer { buffer in
            event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length,
                                           unicodeString: buffer.baseAddress)
        }
        guard length == 1 else {
            lastResolve = .noCharacter
            return current
        }
        let typed = UInt32(unicode[0])
        let stroke = KeyStroke(keyCode: keyCode, shift: info.shift, capsLock: info.capsLock)
        let layouts = snapshot.layouts
        if let own = ownSwitch, own.from < layouts.count, own.to < layouts.count {
            // Held keys come back with the characters the tap gave them: no sign the system caught up.
            if event.getIntegerValueField(.eventSourceUserData) >> 32 == Injector.replayTag {
                lastResolve = .replay
                return own.to
            }
            let intended = layouts[own.to].scalarValue(stroke)
            let previous = layouts[own.from].scalarValue(stroke)
            let now = monotonicNow()
            // A digit or a sign both layouts share tells nothing.
            if (typed == intended && intended != previous) || (!own.confirmed && now &- own.lastUse > ownSwitchWindow) {
                lastResolve = .caughtUp
                ownSwitch = nil // the system has caught up, or it is too late to tell
            } else if previous == typed, intended != previous, intended != 0, intended <= 0xFFFF,
                      !info.shortcutModifier {
                var value = UniChar(intended)
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &value)
                ownSwitch?.lastUse = now
                metrics.update { $0.rewrittenKeys += 1 }
                if acceptsTestInput { SelfTest.trace.add("tap   key kc=\(keyCode) переписана в раскладку \(own.to)") }
                lastResolve = .rewritten
                return own.to
            }
        }
        if layouts[current].scalarValue(stroke) == typed { return current }
        var match: Int?
        for index in layouts.indices where index != current && layouts[index].scalarValue(stroke) == typed {
            if match != nil {
                lastResolve = .ambiguous
                return current
            }
            match = index
        }
        if let match {
            snapshot.current = match
            if ownSwitch == nil && observed?.layout != match {
                observed = (match, snapshot.systemVersion)
                metrics.update { $0.observedLayouts += 1 }
            }
            lastResolve = .match
        }
        return match ?? current
    }

    private func noteLayoutEvent(_ event: LayoutEvent) {
        if layoutEvents.count == Self.layoutEventCount { layoutEvents.removeFirst() }
        layoutEvents.append(event)
    }

    /// The word of `length` keys was dropped at the key just noted: the events before it go to
    /// the report, timed from that key.
    private func reportLayoutIncident(length: Int, now: UInt64) {
        let layouts = snapshot.layouts
        func name(_ index: Int) -> String {
            index >= 0 && index < layouts.count ? layouts[index].language?.shortName ?? "?" : "—"
        }
        let keyNames = ["знак", "пробел", "Enter", "Backspace"]
        let resolveNames: [LayoutEvent.Resolve: String] = [
            .current: "символ выбранной", .special: "без символа, выбранная", .noCharacter: "без символа, выбранная",
            .replay: "повтор, наша", .rewritten: "символ прежней, переписан в нашу",
            .caughtUp: "символ нашей, система догнала", .match: "символ другой раскладки", .ambiguous: "символ нескольких, выбранная",
        ]
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        var lines = ["\(formatter.string(from: Date())), слово \(length) зн."]
        for event in layoutEvents.sorted(by: { $0.time < $1.time })
        where now &- event.time < 5_000_000_000 || event.time > now {
            let ms = (Int64(bitPattern: event.time) - Int64(bitPattern: now)) / 1_000_000
            let text: String
            switch event.kind {
            case .key:
                text = "клавиша (\(keyNames[event.flag])) → \(name(event.layout)): \(resolveNames[event.resolve] ?? "?"), выбрана была \(name(event.other)), слово \(event.count)"
            case .own: text = "наше переключение \(name(event.other)) → \(name(event.layout))"
            case .ownEnded: text = "наше переключение на \(name(event.layout)) снято отчётом системы"
            case .system: text = "система сообщила \(name(event.layout))\(event.flag == 1 ? " (после нашего запроса)" : " (не наш запрос)")"
            case .app: text = "другое приложение"
            case .apply: text = "замена: \(event.count) Backspace\(event.layout >= 0 ? ", переключить на \(name(event.layout))" : "")\(event.flag == 1 ? "" : ", не отправлена")"
            }
            lines.append(String(format: "%+6d мс  ", ms) + text)
        }
        let pid = snapshot.frontmostPID
        let report = lines.joined(separator: "\n    ")
        metrics.update { data in
            data.layoutIncidents.append((pid, report))
            if data.layoutIncidents.count > 5 { data.layoutIncidents.removeFirst() }
        }
    }

    /// Posted by another process: not from the HID system and with a source process.
    private func isForeignSynthetic(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceStateID) != Int64(CGEventSourceStateID.hidSystemState.rawValue) &&
            event.getIntegerValueField(.eventSourceUnixProcessID) != 0
    }
}

private let tapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyboardTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
