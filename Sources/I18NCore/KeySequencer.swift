/// A key event held back while a replacement is in flight.
public struct HeldKey: Sendable, Equatable {
    public var keyCode: UInt16
    public var down: Bool
    public var flags: UInt64
    public var autorepeat: Bool
    /// Arrival order of the original user event.
    public var sequence: UInt32

    public init(keyCode: UInt16, down: Bool, flags: UInt64, autorepeat: Bool, sequence: UInt32 = 0) {
        self.keyCode = keyCode
        self.down = down
        self.flags = flags
        self.autorepeat = autorepeat
        self.sequence = sequence
    }
}

/// Keeps user keys in order around synthetic replacements.
///
/// Posted events join the end of the system queue, so a key pressed while a replacement
/// is in flight would reach the app before the replacement. User keys that arrive while
/// injected or replayed events are pending are held and re-posted, sorted by arrival,
/// once everything already posted has passed the tap.
public struct KeySequencer: Sendable {
    public private(set) var injectPending = 0
    public private(set) var replayPending = 0
    /// Replacement events already posted that are dropped when they come back: the focus moved
    /// ahead of them.
    public private(set) var injectDiscarding = 0
    private var held: [HeldKey] = []
    private var nextSequence: UInt32 = 1
    private var discardedBefore: UInt32?
    /// Arrival number of the last key `user` took, held or not.
    public private(set) var lastSequence: UInt32 = 0

    public init() {}

    public var isIdle: Bool { injectPending == 0 && replayPending == 0 && injectDiscarding == 0 && held.isEmpty }
    public var heldCount: Int { held.count }

    /// A fresh user key. Returns false if it was held.
    public mutating func user(_ key: HeldKey) -> Bool {
        var key = key
        key.sequence = nextSequence
        lastSequence = key.sequence
        nextSequence &+= 1
        if injectPending > 0 || replayPending > 0 || !held.isEmpty {
            insert(key)
            return false
        }
        return true
    }

    /// The platform posted `count` replacement events.
    public mutating func injected(count: Int) {
        injectPending += count
    }

    /// One of our replacement events passed the tap. Returns false if it is to be dropped.
    @discardableResult
    public mutating func injectedSeen() -> Bool {
        if injectDiscarding > 0 {
            injectDiscarding -= 1
            return false
        }
        if injectPending > 0 { injectPending -= 1 }
        return true
    }

    /// One of our replayed keys passed the tap. Returns true to process it now, false if a
    /// newer replacement was posted ahead of it and it has to be held again.
    public mutating func replaySeen(_ key: HeldKey) -> Bool {
        if let discardedBefore, Int32(bitPattern: key.sequence &- discardedBefore) < 0 { return false }
        if replayPending > 0 { replayPending -= 1 }
        if injectPending > 0 {
            insert(key)
            return false
        }
        return true
    }

    /// Keys to re-post now, in arrival order; empty while anything is still in flight.
    public mutating func takeFlush() -> [HeldKey] {
        guard injectPending == 0 && replayPending == 0 && !held.isEmpty else { return [] }
        let keys = held
        held.removeAll(keepingCapacity: true)
        replayPending += keys.count
        return keys
    }

    /// Our events did not come back in time (tap disabled, events dropped): stop waiting.
    public mutating func timeout() {
        injectPending = 0
        replayPending = 0
        injectDiscarding = 0
    }

    /// Cancel an unsent replacement. After focus loss, even a replay already
    /// queued by the system must not deliver the old field's keys.
    public mutating func cancelInjection(discardHeld: Bool) {
        injectPending = 0
        if discardHeld {
            discardedBefore = nextSequence
            held.removeAll(keepingCapacity: true)
            replayPending = 0
        }
    }

    /// A click came ahead of replacement events already posted: delivered now, they would land in
    /// the field clicked or at the new caret. They and the keys held behind them are dropped; the
    /// old field may keep part of the replacement.
    public mutating func discardInFlight() {
        injectDiscarding += injectPending
        cancelInjection(discardHeld: true)
    }

    /// Gives back a key that a replacement consumed and never delivered, at its arrival place:
    /// it goes out before every key that came after it.
    public mutating func restore(_ key: HeldKey) {
        if let discardedBefore, Int32(bitPattern: key.sequence &- discardedBefore) < 0 { return }
        insert(key)
    }

    private mutating func insert(_ key: HeldKey) {
        if let last = held.last, last.sequence > key.sequence {
            let index = held.firstIndex { $0.sequence > key.sequence } ?? held.endIndex
            held.insert(key, at: index)
        } else {
            held.append(key)
        }
    }
}

/// Detects a double tap of Shift with no other key in between.
public struct ShiftTapDetector: Sendable {
    public var maximumTap: UInt64 = 300_000_000
    public var maximumGap: UInt64 = 400_000_000
    private var downAt: UInt64?
    private var lastTapAt: UInt64?

    public init() {}

    /// Returns true when the second tap completes.
    public mutating func flagsChanged(shift: Bool, otherModifiers: Bool, now: UInt64) -> Bool {
        if otherModifiers {
            interrupt()
            return false
        }
        if shift {
            if downAt == nil { downAt = now }
            return false
        }
        guard let down = downAt else { return false }
        downAt = nil
        guard now &- down <= maximumTap else {
            lastTapAt = nil
            return false
        }
        if let last = lastTapAt, now &- last <= maximumGap {
            lastTapAt = nil
            return true
        }
        lastTapAt = now
        return false
    }

    /// Any other key or a click cancels the gesture.
    public mutating func interrupt() {
        downAt = nil
        lastTapAt = nil
    }
}

/// Detects a single tap of a modifier (Option) with no other key or modifier in between.
public struct SingleTapDetector: Sendable {
    public var maximumTap: UInt64 = 300_000_000
    private var downAt: UInt64?
    /// The key was down at the last change of the modifiers.
    private var held = false

    public init() {}

    /// Returns true when the tap completes. Only a fresh press starts a tap: the key still held
    /// after ⌃ of ⌃⌥V is let go is no single press.
    public mutating func flagsChanged(pressed: Bool, otherModifiers: Bool, now: UInt64) -> Bool {
        let fresh = pressed && !held
        held = pressed
        if otherModifiers {
            downAt = nil
            return false
        }
        if pressed {
            if fresh { downAt = now }
            return false
        }
        guard let down = downAt else { return false }
        downAt = nil
        return now &- down <= maximumTap
    }

    public mutating func interrupt() {
        downAt = nil
    }
}

/// Detects Left Shift + Right Shift held together and released with no key in between.
public struct ShiftChordDetector: Sendable {
    private var held = false
    private var both = false
    private var spoiled = false

    public init() {}

    /// Device-dependent Shift bits of the event flags. Returns true when the chord completes.
    public mutating func flagsChanged(left: Bool, right: Bool, otherModifiers: Bool) -> Bool {
        if left || right {
            held = true
            if left && right { both = true }
            if otherModifiers { spoiled = true }
            return false
        }
        defer {
            held = false
            both = false
            spoiled = false
        }
        return held && both && !spoiled && !otherModifiers
    }

    /// True while both Shift keys are down: the plain Shift gestures must stand aside.
    public var isChord: Bool { both }

    /// A key or a click while Shift is held: it was typing, not a gesture.
    public mutating func interrupt() {
        if held { spoiled = true }
    }
}
