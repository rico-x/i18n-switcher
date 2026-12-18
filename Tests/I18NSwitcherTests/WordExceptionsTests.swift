import Foundation
import Testing
@testable import I18NSwitcher

/// WordExceptions is global state: one test at a time, each with a suite of its own.
@Suite(.serialized)
struct WordExceptionsTests {
    private func withSuite(_ body: (UserDefaults) throws -> Void) rethrows {
        // One name for every test of the suite: a removed domain still leaves an empty file in
        // ~/Library/Preferences, so a new name each time would leave one file per test.
        let name = "i18n-switcher-tests.word-exceptions"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        let saved = WordExceptions.defaults
        WordExceptions.defaults = suite
        defer {
            WordExceptions.defaults = saved
            suite.removePersistentDomain(forName: name)
        }
        try body(suite)
    }

    @Test func perApplicationAndGroupAreIsolated() {
        withSuite { _ in
            var profiles = Profiles()
            profiles.assigned = ["A": "Work", "B": "Work"]
            profiles.values["group.Work"] = AppProfile(learning: .group)
            #expect(profiles.learnScope(for: "B", enabled: false) == "group.Work")
            #expect(profiles.learnScope(for: "C", enabled: false) == nil)
            let local = WordList(scope: "app.A")
            local.learn("ns")
            let group = WordList(scope: profiles.key(for: "B"))
            group.add("shared")
            #expect(!group.words.contains("ns"))
            #expect(WordList(scope: profiles.key(for: "A")).words == ["shared"])
            #expect(WordExceptions.words.isEmpty)
            local.forgetLearned()
            #expect(group.manual == ["shared"] && local.words.isEmpty)
        }
    }

    @Test func existingListStaysManual() {
        withSuite { suite in
            suite.set(["git", "ok"], forKey: "wordExceptions")
            #expect(WordExceptions.manual == ["git", "ok"])
            #expect(WordExceptions.learned.isEmpty)
            #expect(WordExceptions.words == ["git", "ok"])
        }
    }

    @Test func learnedWordsAreKeptApart() {
        withSuite { _ in
            WordExceptions.add("Git ")
            WordExceptions.learn("ghbdtn")
            #expect(WordExceptions.manual == ["git"])
            #expect(WordExceptions.learned == ["ghbdtn"])
            #expect(WordExceptions.words == ["git", "ghbdtn"])
        }
    }

    @Test func learningAManualWordChangesNothing() {
        withSuite { _ in
            WordExceptions.add("git")
            WordExceptions.learn("GIT")
            #expect(WordExceptions.manual == ["git"])
            #expect(WordExceptions.learned.isEmpty)
        }
    }

    @Test func addingALearnedWordMakesItManual() {
        withSuite { _ in
            WordExceptions.learn("ok")
            WordExceptions.add("ok")
            #expect(WordExceptions.manual == ["ok"])
            #expect(WordExceptions.learned.isEmpty)
        }
    }

    @Test func forgettingLearnedWordsKeepsManualOnes() {
        withSuite { suite in
            WordExceptions.add("git")
            WordExceptions.learn("ghbdtn")
            WordExceptions.learn("ok")
            WordExceptions.forgetLearned()
            #expect(WordExceptions.words == ["git"])
            #expect(suite.object(forKey: "learnedWords") == nil)
        }
    }

    @Test func removeTakesWordsFromBothLists() {
        withSuite { _ in
            WordExceptions.add("git")
            WordExceptions.learn("ghbdtn")
            WordExceptions.remove(["git", "ghbdtn"])
            #expect(WordExceptions.words.isEmpty)
        }
    }

    @Test func blankAndMultiWordEntriesAreIgnored() {
        withSuite { _ in
            WordExceptions.add("  ")
            WordExceptions.learn("two words")
            #expect(WordExceptions.words.isEmpty)
        }
    }
}
