import Foundation
import Testing
@testable import I18NSwitcher

/// Exclusions is global state: one test at a time, each with a suite of its own.
@Suite(.serialized)
struct ExclusionsTests {
    private func withSuite(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "i18n-switcher-tests-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        let saved = Exclusions.defaults
        Exclusions.defaults = suite
        defer {
            Exclusions.defaults = saved
            suite.removePersistentDomain(forName: name)
        }
        try body(suite)
    }

    private let app = "com.example.remote"

    @Test func standardModeKeepsTheKeycodeFlag() {
        withSuite { suite in
            Exclusions.setKeycode(true, for: app)
            Exclusions.setMode(.off, for: app)
            Exclusions.clearMode(for: app)
            #expect(Exclusions.rules[app] == nil)
            #expect(Exclusions.keycodeApps.contains(app))
            // After a restart too.
            Exclusions.defaults = suite
            #expect(Exclusions.rules[app] == nil)
            #expect(Exclusions.keycodeApps.contains(app))
        }
    }

    @Test func builtinKeycodeAppKeepsItsFlagWithoutAMode() {
        withSuite { _ in
            let screenSharing = "com.apple.ScreenSharing"
            #expect(Exclusions.rules[screenSharing] == .manualOnly)
            Exclusions.clearMode(for: screenSharing)
            #expect(Exclusions.keycodeApps.contains(screenSharing))
        }
    }

    @Test func removingARowDropsTheFlagToo() {
        withSuite { _ in
            Exclusions.setKeycode(true, for: app)
            Exclusions.setMode(.manualOnly, for: app)
            Exclusions.removeRules([app])
            #expect(Exclusions.rules[app] == nil)
            #expect(!Exclusions.keycodeApps.contains(app))
        }
    }

    @Test func prefixEntryCoversItsApps() {
        withSuite { _ in
            #expect(Exclusions.prefixMode(for: "com.jetbrains.goland") == .manualOnly)
            #expect(Exclusions.prefixMode(for: "com.jetbrains.*") == nil)
            #expect(Exclusions.prefixMode(for: "com.example.editor") == nil)
            Exclusions.setMode(.off, for: "com.jetbrains.go*")
            #expect(Exclusions.prefixMode(for: "com.jetbrains.goland") == .off)
            #expect(Exclusions.prefixMode(for: "com.jetbrains.pycharm") == .manualOnly)
        }
    }
}
