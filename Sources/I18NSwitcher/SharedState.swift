import Foundation
import I18NCore
import os

/// A selection request stays valid only until the next keystroke, click,
/// application activation or request. The tap is the sole writer.
struct SelectionRequest: Sendable {
    let serial: UInt32
    let pid: pid_t
    let appVersion: Int
    let layoutsVersion: Int
    var copyDelivered = false

    func matches(_ state: SharedSnapshot) -> Bool {
        state.selection?.serial == serial && state.frontmostPID == pid &&
            state.appVersion == appVersion && state.layoutsVersion == layoutsVersion &&
            !state.paused && state.appMode != .off
    }
}

/// One deferred key-code replacement. Only the tap installs or clears it. The main
/// thread checks the batch as well as the PID: a click, timeout or A → B → A
/// activation must invalidate work that is still in the main queue.
struct PendingKeycodes: Sendable {
    let batch: UInt32
    let pid: pid_t
    let appVersion: Int
    let layoutsVersion: Int
    let source: Int?
    let target: Int
    /// Set by the main thread, under the lock, right before it posts the batch: from then on the
    /// events, and the key that started the replacement among them, may reach the app.
    var posted = false

    func matches(_ state: SharedSnapshot) -> Bool {
        state.pendingKeycodes?.batch == batch && state.frontmostPID == pid &&
            state.appVersion == appVersion && state.layoutsVersion == layoutsVersion &&
            state.keycodeTyping && !state.paused && state.appMode != .off
    }
}

/// One "paste without formatting", from ⌃⌥V to the delivery of its ⌘V. The serial rides in the
/// ⌘V events, so a late event of an old paste is told apart from the current one.
struct PlainPasteRequest: Sendable, Equatable {
    let serial: UInt32
    let pid: pid_t
    let appVersion: Int

    func matches(_ state: SharedSnapshot) -> Bool {
        state.plainPaste == self && state.frontmostPID == pid && state.appVersion == appVersion &&
            !state.paused && state.appMode != .off
    }
}

/// State the main thread publishes and the tap thread reads on every key.
struct SharedSnapshot {
    var layouts: [KeyLayout] = []
    var layoutsVersion = 0
    /// Index of the selected input source in `layouts`, nil for input methods we do not handle.
    /// The tap sets it at once when it switches; the main thread when the system reports a change.
    var current: Int?
    /// The input source the system last reported (main thread only writes it).
    var systemCurrent: Int?
    /// Bumped on every report of the system, so the tap sees changes it did not make.
    var systemVersion = 0
    /// When the system last reported, and whether that report followed a switch of ours.
    var systemReportedAt: UInt64 = 0
    var systemReportAnswered = false
    var autoSwitch = true
    /// Auto-correction may act in the middle of a word.
    var midWord = true
    var paused = false
    /// Rule for the frontmost application.
    var appMode = AppMode.normal
    /// The frontmost application corrects words at the space or Enter only.
    var boundaryOnly = false
    /// The frontmost application is a terminal.
    var terminal = false
    var frontmostPID: pid_t = 0
    /// Bumped when another application becomes active.
    var appVersion = 0
    var strictField = true
    var acceptSynthetic = false
    /// The frontmost app gets text as key presses in the target layout, not Unicode events.
    var keycodeTyping = false
    var pendingKeycodes: PendingKeycodes?
    var selection: SelectionRequest?
    /// The pending "paste without formatting". The tap clears it on a click, a key, an
    /// application switch or another reset. The main thread expires it before restoring formats.
    var plainPaste: PlainPasteRequest?
    var bindings = Bindings()
    var skipLongReselection = false
    func reselect(_ length: Int) -> Int { skipLongReselection && length > 256 ? 0 : length }
    var manualPair: [String] = []
    /// Undoing an automatic correction with double Shift adds the word to the exceptions.
    var learningScope: String? = ""
    var manualAddressBar = false
    var learnFromUndo = true
    var wordExceptions: Set<String> = []
    var exceptionsVersion = 0
}

final class SharedState: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: SharedSnapshot())

    func read() -> SharedSnapshot {
        lock.withLockUnchecked { $0 }
    }

    func update(_ body: (inout SharedSnapshot) -> Void) {
        lock.withLockUnchecked { body(&$0) }
    }

    /// Delivery and expiry compete for the same request. Check and remove it under one lock
    /// so a delayed key cannot pass on a snapshot taken before the clipboard was restored.
    @discardableResult
    func takePlainPaste(serial: UInt32) -> Bool {
        lock.withLockUnchecked { state in
            guard let request = state.plainPaste, request.serial == serial else { return false }
            let current = request.matches(state)
            state.plainPaste = nil
            return current
        }
    }
}

/// Monotonic nanoseconds, the clock every component shares.
@inline(__always)
func monotonicNow() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
}

let log = Logger(subsystem: "local.i18n-switcher", category: "core")
