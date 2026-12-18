import AppKit
import ApplicationServices
import Carbon
import os

/// Checks through Accessibility that the focused element is an editable, non-secure text field.
/// Runs off the tap thread when a word starts, so the answer is ready at the boundary.
/// Only a definite "not text" blocks a correction: a secure field, or a list, table, button or
/// menu that is not editable (Finder type-select). Web views, toolbars, groups and apps that do
/// not report focus (Electron before its tree is built) report unreliably, so they pass.
final class FocusProbe: @unchecked Sendable {
    private struct State {
        var context: UInt64 = .max
        var done = false
        var allowed = false
        /// Last finished check: stands in while a new one for the same app is still running.
        var lastPid: pid_t = 0
        var lastAllowed = false
        var lastAt: UInt64 = 0
    }

    private static let fallbackWindow: UInt64 = 30_000_000_000

    private static let nonTextRoles: Set<String> = [
        kAXListRole, kAXTableRole, kAXOutlineRole, kAXBrowserRole, kAXButtonRole, kAXCheckBoxRole,
        kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole,
        kAXMenuBarItemRole, kAXSliderRole, kAXImageRole, kAXDisclosureTriangleRole, "AXCell",
    ]

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "local.i18n-switcher.focus", qos: .userInteractive)
    private let metrics: Metrics
    /// Applications asked to expose their accessibility tree (Electron/Chromium). Queue-confined.
    private var manualAccessibility = Set<pid_t>()

    init(metrics: Metrics) {
        self.metrics = metrics
    }

    /// Starts a check for `context` unless one exists.
    func ensure(context: UInt64, pid: pid_t) {
        // The sandbox refuses Accessibility of other apps (AX -25204) after up to 5 ms: do not ask.
        if Self.disabled { return }
        let needed = state.withLockUnchecked { state -> Bool in
            guard state.context != context else { return false }
            state.context = context
            state.done = false
            state.allowed = false
            return true
        }
        guard needed else { return }
        queue.async { [self] in
            let started = monotonicNow()
            let (allowed, description) = inspect(pid: pid)
            let finished = monotonicNow()
            state.withLockUnchecked { state in
                if state.context == context {
                    state.done = true
                    state.allowed = allowed
                }
                state.lastPid = pid
                state.lastAllowed = allowed
                state.lastAt = finished
            }
            let micros = (monotonicNow() &- started) / 1_000
            metrics.probe("\(description) → \(allowed ? "да" : "нет"), \(micros) мкс")
        }
    }

    /// The word ended before its check (typing at machine speed): the previous answer for the
    /// same app is used if it is recent.
    func allows(context: UInt64, pid: pid_t) -> Bool {
        if Self.disabled { return true }
        let now = monotonicNow()
        return state.withLockUnchecked { state in
            if state.context == context && state.done { return state.allowed }
            return state.lastPid == pid && state.lastAllowed && now &- state.lastAt < Self.fallbackWindow
        }
    }

    /// Synchronous check for the debug `--probe` flag.
    func describe(pid: pid_t) -> String {
        queue.sync {
            let started = monotonicNow()
            let (allowed, description) = inspect(pid: pid)
            return "\(description) → \(allowed ? "да" : "нет"), \((monotonicNow() &- started) / 1_000) мкс"
        }
    }

    private func inspect(pid: pid_t) -> (Bool, String) {
        let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
        if IsSecureEventInputEnabled() { return (false, "\(app): защищённый ввод") }

        let (element, error) = accessibleFocus(pid: pid)
        guard let element else {
            return (true, "\(app): фокус не сообщается (AX \(error.rawValue))")
        }
        let role = string(element, kAXRoleAttribute) ?? "?"
        let subrole = string(element, kAXSubroleAttribute) ?? "-"
        if subrole == kAXSecureTextFieldSubrole { return (false, "\(app): \(role)/\(subrole)") }

        let valueSettable = settable(element, kAXValueAttribute)
        let rangeSettable = settable(element, kAXSelectedTextRangeAttribute)
        let allowed = !Self.nonTextRoles.contains(role) || valueSettable || rangeSettable
        return (allowed, "\(app): \(role)/\(subrole) value=\(valueSettable) range=\(rangeSettable)")
    }

    private enum Selection {
        case text(String)
        case none
        /// Nothing selected; the text before the caret.
        case caret(String)
        case blocked
        /// The app does not tell (Sublime Text: focus on the window, no AXSelectedText).
        case unknown
    }

    /// Self-test: skip Accessibility to exercise the clipboard path.
    nonisolated(unsafe) static var forceClipboard = false
    /// No Accessibility of other apps in the App Sandbox: every field is allowed, the selection
    /// is read through the clipboard.
    static let disabled = Settings.sandboxed

    /// Ask Accessibility first. Only an unknown selection permits the clipboard
    /// fallback. A blocked or stale request must not switch the layout.
    func readSelection(_ request: SelectionRequest, isCurrent: @escaping @Sendable () -> Bool,
                       copyDelivered: @escaping @Sendable () -> Bool,
                       completion: @escaping @Sendable (SelectionResult, Bool) -> Void) {
        queue.async { [self] in
            let result: SelectionResult
            var viaClipboard = false
            switch Self.forceClipboard || Self.disabled ? .unknown : axSelection(pid: request.pid) {
            case .text(let text): result = .selection(text)
            case .none: result = .selection(nil)
            case .caret(let text): result = .beforeCaret(text)
            case .blocked: result = .cancelled
            case .unknown:
                viaClipboard = true
                result = Clipboard.copySelection(serial: request.serial, copyDelivered: copyDelivered,
                                                 isCurrent: isCurrent)
            }
            let valid = DispatchQueue.main.sync(execute: isCurrent)
            completion(valid ? result : .cancelled, viaClipboard)
        }
    }

    /// Debug: what the focused element of `pid` says about its selection.
    func describeSelection(pid: pid_t) -> String {
        queue.sync {
            guard let element = accessibleFocus(pid: pid).0 else { return "selection: нет элемента в фокусе" }
            var names: CFArray?
            AXUIElementCopyAttributeNames(element, &names)
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value)
            let text = (value as? String).map { "\($0.count) симв." } ?? "-"
            return "selection: AX \(error.rawValue), \(text); attributes: " +
                ((names as? [String]) ?? []).joined(separator: ",")
        }
    }

    private func axSelection(pid: pid_t) -> Selection {
        if IsSecureEventInputEnabled() { return .blocked }
        guard let element = accessibleFocus(pid: pid).0 else { return .unknown }
        if string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole { return .blocked }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String else { return .unknown }
        if text.isEmpty { return textBeforeCaret(element).map(Selection.caret) ?? .none }
        return text.count > 4096 ? .none : .text(text)
    }

    /// UTF-16 units read before the caret: more than the longest word.
    private static let caretContext = 64

    /// The text before a collapsed caret, for double Shift after the word buffer was dropped; nil
    /// if the caret is inside a word (the Left arrow went back into it), which Backspace alone
    /// cannot replace. The range is asked for first; a field that does not answer gives its whole
    /// value, if short.
    private func textBeforeCaret(_ element: AXUIElement) -> String? {
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range), range.length == 0, range.location > 0 else {
            return nil
        }
        let start = max(0, range.location - Self.caretContext)
        if let before = string(element, forRange: CFRange(location: start, length: range.location - start)), !before.isEmpty {
            let after = string(element, forRange: CFRange(location: range.location, length: 1))
            return Self.endsWord(after) ? before : nil
        }
        guard let whole = string(element, kAXValueAttribute).map({ $0 as NSString }),
              whole.length >= range.location, whole.length <= 100_000 else { return nil }
        let after = whole.length > range.location ? whole.substring(with: NSRange(location: range.location, length: 1)) : nil
        return Self.endsWord(after) ? whole.substring(with: NSRange(location: start, length: range.location - start)) : nil
    }

    /// What follows the caret leaves the word before it whole: nothing, a space or a line break.
    private static func endsWord(_ after: String?) -> Bool {
        guard let scalar = after?.unicodeScalars.first else { return true }
        return scalar.properties.isWhitespace
    }

    private func string(_ element: AXUIElement, forRange range: CFRange) -> String? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var text: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &text) == .success else { return nil }
        return text as? String
    }

    /// Focused element; Electron and Chromium build their tree only for assistive clients that
    /// ask, so they are asked once per process.
    private func accessibleFocus(pid: pid_t) -> (AXUIElement?, AXError) {
        var (element, error) = focusedElement(pid: pid)
        if element == nil && pid > 0 && !manualAccessibility.contains(pid) {
            manualAccessibility.insert(pid)
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            (element, error) = focusedElement(pid: pid)
        }
        return (element, error)
    }

    /// The application's own focused element first (Electron answers there, not system-wide).
    private func focusedElement(pid: pid_t) -> (AXUIElement?, AXError) {
        var error = AXError.noValue
        var candidates: [AXUIElement] = []
        if pid > 0 { candidates.append(AXUIElementCreateApplication(pid)) }
        candidates.append(AXUIElementCreateSystemWide())
        for source in candidates {
            AXUIElementSetMessagingTimeout(source, 0.25)
            var value: CFTypeRef?
            error = AXUIElementCopyAttributeValue(source, kAXFocusedUIElementAttribute as CFString, &value)
            if error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                return ((value as! AXUIElement), .success)
            }
        }
        return (nil, error)
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &result) == .success && result.boolValue
    }
}
