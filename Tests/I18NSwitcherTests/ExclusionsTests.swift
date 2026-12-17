import Foundation
import Testing
@testable import I18NSwitcher

/// Exclusions is global state: one test at a time, each with a suite of its own.
@Suite(.serialized)
struct ExclusionsTests {
    private func withSuite(_ body: (UserDefaults) throws -> Void) rethrows {
        // One name for every test of the suite: a removed domain still leaves an empty file in
        // ~/Library/Preferences, so a new name each time would leave one file per test.
        let name = "i18n-switcher-tests.exclusions"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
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

    @Test func timingFollowsTheGeneralSettingByDefault() {
        withSuite { _ in
            #expect(Exclusions.timings.isEmpty)
            #expect(Exclusions.timing(forKey: app) == .general)
            #expect(Exclusions.timing(forKey: "com.apple.Terminal") == .general)
        }
    }

    @Test func boundaryOnlyIsKeptAndDroppedWhenItEqualsTheDefault() {
        withSuite { suite in
            Exclusions.setTiming(.boundaryOnly, for: app)
            Exclusions.defaults = suite
            #expect(Exclusions.timing(forKey: app) == .boundaryOnly)
            Exclusions.setTiming(.general, for: app)
            #expect(Exclusions.timings[app] == nil)
            #expect(Exclusions.timing(forKey: app) == .general)
        }
    }

    @Test func prefixTimingCoversItsAppsUnlessOneSaysOtherwise() {
        withSuite { _ in
            Exclusions.setTiming(.boundaryOnly, for: "com.example.*")
            #expect(Exclusions.timing(forKey: app) == .boundaryOnly)
            Exclusions.setTiming(.general, for: app)
            #expect(Exclusions.timings[app] == .general)
            #expect(Exclusions.timing(forKey: app) == .general)
            #expect(Exclusions.timing(forKey: "com.example.other") == .boundaryOnly)
        }
    }

    @Test func timingIsASeparateChoiceFromTheMode() {
        withSuite { _ in
            Exclusions.setMode(.manualOnly, for: app)
            Exclusions.setTiming(.boundaryOnly, for: app)
            Exclusions.clearMode(for: app)
            #expect(Exclusions.timing(forKey: app) == .boundaryOnly)
            Exclusions.removeRules([app])
            #expect(Exclusions.timing(forKey: app) == .general)
        }
    }
}
