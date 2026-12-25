import Foundation
import Testing
@testable import I18NSwitcher

struct MetricsTests {
    /// A pid no process has: the app quit before the report was written.
    private let gone: pid_t = 99_999

    @Test func reportNamesAnAppThatHasQuit() throws {
        let metrics = Metrics()
        metrics.noteApp(gone, name: "com.example.gone")
        metrics.update { $0.recentWords.append((gone, "6 зн., EN, normal → исправлено")) }
        let report = try #require(metrics.report())
        #expect(report.contains("  com.example.gone: 6 зн., EN, normal → исправлено"))
    }

    @Test func reportListsManualFixesWithoutText() throws {
        let metrics = Metrics()
        metrics.noteApp(gone, name: "com.example.gone")
        metrics.update { $0.manualLog.append((gone, Date(), "⌃⌥P, последние слова: слов 3")) }
        let report = try #require(metrics.report())
        #expect(report.contains("  com.example.gone: "))
        #expect(report.contains(", ⌃⌥P, последние слова: слов 3"))
    }

    @Test func unknownPidFallsBackToTheNumber() throws {
        let metrics = Metrics()
        metrics.update { $0.recentWords.append((gone, "1 зн., RU, normal → оставлено")) }
        let report = try #require(metrics.report())
        #expect(report.contains("pid \(gone): 1 зн."))
    }

    @Test func namesStayBoundedButKeepWhatTheReportUses() {
        let metrics = Metrics()
        metrics.noteApp(gone, name: "com.example.gone")
        metrics.update { $0.recentWords.append((gone, "x")) }
        for pid in 1...100 { metrics.noteApp(pid_t(200_000 + pid), name: "com.example.\(pid)") }
        var names: [pid_t: String] = [:]
        metrics.update { names = $0.appNames }
        #expect(names.count <= 65)
        #expect(names[gone] == "com.example.gone")
    }
}
