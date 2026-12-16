import AppKit

/// macOS keyboard panels and settings, opened from the menu.
enum KeyboardTools {
    /// "Emoji & Symbols" for the frontmost app, at its caret: presses the app's own Edit → Emoji &
    /// Symbols shortcut, ⌃⌘Space, once the menu has closed and the app is key again. Selecting the
    /// com.apple.CharacterPaletteIM input source no longer opens it (macOS 15: TISSelectInputSource
    /// returns noErr, no window).
    static func showEmoji(after delay: TimeInterval = 0.3) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let source = CGEventSource(stateID: .privateState)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 49, keyDown: down) else { continue }
                event.flags = [.maskControl, .maskCommand]
                event.setIntegerValueField(.eventSourceUserData, value: Injector.shortcutTag << 32)
                event.post(tap: .cghidEventTap)
            }
        }
    }

    /// Windows of the Emoji & Symbols palette on screen (for the self-test).
    static func emojiWindowCount() -> Int {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.CharacterPaletteIM")
            .map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return 0 }
        return list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t).map(pids.contains) == true }.count
    }

    /// The on-screen keyboard. Since macOS 12 it is the Accessibility Keyboard, and selecting its
    /// input source no longer opens it (checked: TIS returns success, no window). Ticking the
    /// checkbox in System Settings by AppleScript would need Automation access; the page with that
    /// checkbox is opened instead.
    static func showKeyboardViewer() {
        openSettings("x-apple.systempreferences:com.apple.preference.universalaccess?Virtual_Keyboard")
    }

    static func openKeyboardSettings() {
        openSettings("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }

    private static func openSettings(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}
