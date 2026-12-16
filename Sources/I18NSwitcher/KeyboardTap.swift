import AppKit
import Carbon
import I18NCore

/// What the tap asks the main thread to do.
enum TapNotice: Sendable {
    /// Left + right Shift: toggle auto-correction.
    case toggleAutoSwitch
    /// Double Shift undid an automatic correction of this word.
    case rejected(String)
}

/// What to do with the selected text.
enum SelectionAction: String, Sendable {
    /// Double Shift: convert between the layouts.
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
    /// Selects a layout on the main thread, then runs the closure there.
    private let selectLayout: (String, (@Sendable () -> Void)?) -> Void
    private let notify: (TapNotice) -> Void
    /// Self-test mode: events tagged by SelfTest count as the user's typing.
    private let acceptsTestInput: Bool
    /// Set while a callback posts events, to keep its time out of the plain-event histogram.
    private var posted = false
    private var runLoop: CFRunLoop?

    // Tap-thread state.
    private var engine = TypingEngine(detector: .app)
    private var sequencer = KeySequencer()
    private var shiftTaps = ShiftTapDetector()
    private var optionTaps = SingleTapDetector()
    private var shiftChord = ShiftChordDetector()
    private let injector = Injector()
    private var exceptionsVersion = -1
    private var snapshot = SharedSnapshot()
    private var layoutsVersion = -1
    private var appVersion = -1
    private var activeContext: UInt64 = 0
    private var swallowKeyUp: UInt16?
    private var injectStartedAt: UInt64 = 0
    private var unicode = [UniChar](repeating: 0, count: 4)
    private var port: CFMachPort?
    /// A layout switch this tap made, while the system may still give keys the previous layout's
    /// characters: Electron apps do for 100 ms and more. Without it such a key looks like a switch
    /// back by hand, and the word in the middle of which the layout was switched is lost.
    private struct OwnSwitch {
        var from: Int
        var to: Int
        /// When the switch was made or a key was last rewritten for it.
        var lastUse: UInt64
        /// The last report of the system seen: one for another layout ends the switch.
        var systemVersion: Int
    }
    private var ownSwitch: OwnSwitch?
    private static let ownSwitchWindow: UInt64 = 1_500_000_000
    private var timeoutTimer: CFRunLoopTimer?

    init(shared: SharedState, metrics: Metrics, probe: FocusProbe, acceptsTestInput: Bool = false,
         notify: @escaping (TapNotice) -> Void = { _ in },
         selectLayout: @escaping (String, (@Sendable () -> Void)?) -> Void) {
        self.shared = shared
        self.metrics = metrics
        self.probe = probe
        self.acceptsTestInput = acceptsTestInput
        self.notify = notify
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
        runLoop = loop
        CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)

        let timeout = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1e9, 0, 0, 0) { [unowned self] _ in
            sequencerTimeout()
        }
        CFRunLoopAddTimer(loop, timeout, .commonModes)
        timeoutTimer = timeout

        // Drops the word buffer after the idle lifetime; a rare, tolerant wake-up.
        let expiry = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 5, 5, 0, 0) { [unowned self] _ in
            engine.expire(now: monotonicNow())
        }
        CFRunLoopTimerSetTolerance(expiry, 2)
        CFRunLoopAddTimer(loop, expiry, .commonModes)

        CGEvent.tapEnable(tap: port, enable: true)
        CFRunLoopRun()
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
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
            sequencer.timeout()
            flush()
            resetContext("tap отключён системой")
        default:
            // A click may move the caret or focus.
            resetContext("щелчок мыши")
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: Keys

    private func key(_ event: CGEvent, down: Bool) -> Unmanaged<CGEvent>? {
        let userData = event.getIntegerValueField(.eventSourceUserData)
        let tag = userData >> 32
        if tag == Injector.shortcutTag {
            if down { resetContext("сочетание от i18n-switcher") }
            return Unmanaged.passUnretained(event)
        }
        if tag == Injector.injectTag {
            sequencer.injectedSeen()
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
        // A key while a modifier is down: a shortcut or a capital, not a gesture.
        if down { interruptGestures() }
        refresh()

        if tag == Injector.replayTag {
            let held = HeldKey(keyCode: keyCode, down: down, flags: flags.rawValue, autorepeat: autorepeat,
                               sequence: UInt32(truncatingIfNeeded: userData))
            guard sequencer.replaySeen(held) else { return nil }
            let result = process(event, keyCode: keyCode, down: down, flags: flags)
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
        return process(event, keyCode: keyCode, down: down, flags: flags)
    }

    private func process(_ event: CGEvent, keyCode: UInt16, down: Bool, flags: CGEventFlags) -> Unmanaged<CGEvent>? {
        if !down {
            if swallowKeyUp == keyCode {
                swallowKeyUp = nil
                return nil
            }
            return Unmanaged.passUnretained(event)
        }
        if let action = selectionHotkey(keyCode: keyCode, flags: flags) {
            swallowKeyUp = keyCode
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                resetContext("сочетание \(action.rawValue)")
                if acceptsTestInput { SelfTest.trace.add("tap   \(action.rawValue)") }
                requestSelection(action)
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
        let layout = resolveLayout(event, keyCode: keyCode, info: info)
        let wasEmpty = engine.currentWordLength == 0
        let length = engine.currentWordLength, finished = engine.wordsFinished
        activeContext = engine.contextGeneration
        let swallow = engine.keyDown(info, layout: layout) { self.apply($0) }
        if engine.wordsFinished != finished { noteWord(length: length, layout: layout) }
        if acceptsTestInput {
            SelfTest.trace.add("tap   key kc=\(keyCode) layout=\(layout.map(String.init) ?? "-") current=\(snapshot.current.map(String.init) ?? "-") word=\(engine.currentWordLength) swallow=\(swallow)")
        }
        if wasEmpty && engine.currentWordLength == 1 && snapshot.strictField && engine.autoSwitch {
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
        if tag == Injector.injectTag || tag == Injector.replayTag { return }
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
            shiftTaps.interrupt()
            optionTaps.interrupt()
            if chord {
                refresh()
                if snapshot.shiftChord && !snapshot.paused { notify(.toggleAutoSwitch) }
                if acceptsTestInput { SelfTest.trace.add("tap   ⇧+⇧ chord") }
            }
            return
        }

        let doubleShift = shiftTaps.flagsChanged(shift: flags.contains(.maskShift),
                                                 otherModifiers: !flags.isDisjoint(with: command.union(.maskAlternate)), now: now)
        let optionTap = optionTaps.flagsChanged(pressed: flags.contains(.maskAlternate),
                                                otherModifiers: !flags.isDisjoint(with: command.union(.maskShift)), now: now)
        guard doubleShift || optionTap else { return }
        refresh()
        if !doubleShift && !snapshot.optionTap { return }
        manualFix(gesture: doubleShift ? "⇧⇧" : "⌥")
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
            metrics.update { $0.manualFixes += 1 }
            if let word = engine.takeRejected(), snapshot.learnFromUndo, !word.isEmpty {
                notify(.rejected(word))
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

    /// ⌃⌥C or ⌃⌥T by key position, so they work on every layout; nil while paused, in an app
    /// where the switcher is off, or with the shortcut turned off.
    private func selectionHotkey(keyCode: UInt16, flags: CGEventFlags) -> SelectionAction? {
        guard flags.contains(.maskControl), flags.contains(.maskAlternate),
              flags.isDisjoint(with: [.maskCommand, .maskShift]),
              !snapshot.paused, snapshot.appMode != .off else { return nil }
        switch keyCode {
        case MacKey.c where snapshot.caseHotkey: return .changeCase
        case MacKey.t where snapshot.translitHotkey: return .transliterate
        default: return nil
        }
    }

    private func interruptGestures() {
        shiftTaps.interrupt()
        optionTaps.interrupt()
        shiftChord.interrupt()
    }

    // MARK: Selection

    /// Nothing typed to fix: asks Accessibility for the selection off this thread; the answer
    /// comes back to this thread's run loop.
    private func requestSelection(_ action: SelectionAction) {
        let context = engine.contextGeneration
        probe.readSelection(pid: snapshot.frontmostPID) { [weak self] text, viaClipboard in
            guard let self, let loop = self.runLoop else { return }
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
                self.finishSelection(text, viaClipboard: viaClipboard, context: context, action: action)
            }
            CFRunLoopWakeUp(loop)
        }
    }

    /// Converts the selection and selects the result again, so another press converts it back
    /// (or, for the case, on to the next one). Without a selection, ⇧⇧ switches the layout.
    private func finishSelection(_ text: String?, viaClipboard: Bool, context: UInt64, action: SelectionAction) {
        refresh()
        // Typing or a click since the request: the user moved on.
        guard engine.contextGeneration == context, engine.currentWordLength == 0,
              !snapshot.paused, snapshot.appMode != .off, sequencer.isIdle else { return }
        if acceptsTestInput {
            SelfTest.trace.add("tap   \(action.rawValue) selection=\(text?.debugDescription ?? "nil") clipboard=\(viaClipboard)")
        }
        if action != .convert {
            guard let text else { return }
            let converted = action == .changeCase ? Transforms.cycleCase(text)
                : Transforms.transliterateSelection(text, russian: Detector.app.model(.russian))
            guard converted != text else { return }
            activeContext = engine.contextGeneration
            let replacement = Replacement(remove: 0, text: converted, boundary: nil, switchTo: nil,
                                          selectBack: converted.count)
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
                                              selectBack: converted.count)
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
        switchLayout(to: other, then: nil)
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
        if !manual && snapshot.strictField && !probe.allows(context: activeContext, pid: snapshot.frontmostPID) {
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
            posted = true
            sequencer.injected(count: steps.count * 2)
            injectStartedAt = monotonicNow()
            armTimeout()
            let injector = self.injector
            let post: @Sendable () -> Void = { _ = injector.post(steps) }
            if let target {
                switchLayout(to: target, then: post)
            } else {
                post()
            }
            return true
        }
        let count = injector.post(Injector.plan(replacement))
        guard count > 0 else { return false }
        posted = true
        sequencer.injected(count: count)
        injectStartedAt = monotonicNow()
        armTimeout()
        if let target { switchLayout(to: target, then: nil) }
        return true
    }

    /// Selects `target` on the main thread, then runs `then` there. Keys typed before the system
    /// applies it get `target`'s characters (`resolveLayout`).
    private func switchLayout(to target: Int, then: (@Sendable () -> Void)?) {
        if let previous = snapshot.current, previous != target {
            ownSwitch = OwnSwitch(from: previous, to: target, lastUse: monotonicNow(),
                                  systemVersion: shared.read().systemVersion)
        } else {
            ownSwitch = nil
        }
        snapshot.current = target
        shared.update { $0.current = target }
        selectLayout(snapshot.layouts[target].id, then)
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
        if let timeoutTimer { CFRunLoopTimerSetNextFireDate(timeoutTimer, CFAbsoluteTimeGetCurrent() + 0.25) }
    }

    private func sequencerTimeout() {
        guard !sequencer.isIdle else { return }
        metrics.update { $0.timeouts += 1 }
        sequencer.timeout()
        injectStartedAt = 0
        flush()
    }

    // MARK: Helpers

    private func refresh() {
        let state = shared.read()
        if state.layoutsVersion != layoutsVersion {
            layoutsVersion = state.layoutsVersion
            engine.setLayouts(state.layouts)
        }
        if state.appVersion != appVersion {
            appVersion = state.appVersion
            ownSwitch = nil
            resetContext("другое приложение")
        }
        if state.exceptionsVersion != exceptionsVersion {
            exceptionsVersion = state.exceptionsVersion
            engine.exceptions = state.wordExceptions
        }
        engine.autoSwitch = state.autoSwitch && state.appMode == .normal
        engine.correctsMidWord = state.midWord
        // The system reported a layout: ours confirms the switch, any other one (⌃Space, the menu,
        // another app's layout) ends it, even with no key typed in between.
        if let own = ownSwitch, state.systemVersion != own.systemVersion {
            if state.systemCurrent == own.to {
                ownSwitch?.systemVersion = state.systemVersion
            } else {
                ownSwitch = nil
            }
        }
        snapshot = state
        if let own = ownSwitch, own.to < state.layouts.count { snapshot.current = own.to }
    }

    private func resetContext(_ reason: String) {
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
        guard let current = snapshot.current, current < snapshot.layouts.count else { return nil }
        if keyCode == MacKey.space || keyCode == MacKey.returnKey || keyCode == MacKey.delete { return current }
        var length = 0
        unicode.withUnsafeMutableBufferPointer { buffer in
            event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length,
                                           unicodeString: buffer.baseAddress)
        }
        guard length == 1 else { return current }
        let typed = UInt32(unicode[0])
        let stroke = KeyStroke(keyCode: keyCode, shift: info.shift, capsLock: info.capsLock)
        let layouts = snapshot.layouts
        if let own = ownSwitch, own.from < layouts.count, own.to < layouts.count {
            // Held keys come back with the characters the tap gave them: no sign the system caught up.
            if event.getIntegerValueField(.eventSourceUserData) >> 32 == Injector.replayTag { return own.to }
            let intended = layouts[own.to].scalarValue(stroke)
            let now = monotonicNow()
            if typed == intended || now &- own.lastUse > Self.ownSwitchWindow {
                ownSwitch = nil // the system has caught up, or it is too late to tell
            } else if layouts[own.from].scalarValue(stroke) == typed, intended != 0, intended <= 0xFFFF,
                      !info.shortcutModifier {
                var value = UniChar(intended)
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &value)
                ownSwitch?.lastUse = now
                metrics.update { $0.rewrittenKeys += 1 }
                if acceptsTestInput { SelfTest.trace.add("tap   key kc=\(keyCode) переписана в раскладку \(own.to)") }
                return own.to
            }
        }
        if layouts[current].scalarValue(stroke) == typed { return current }
        var match: Int?
        for index in layouts.indices where index != current && layouts[index].scalarValue(stroke) == typed {
            if match != nil { return current }
            match = index
        }
        if let match { snapshot.current = match }
        return match ?? current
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
