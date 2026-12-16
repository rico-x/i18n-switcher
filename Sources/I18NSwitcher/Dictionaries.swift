import Foundation
import I18NCore

extension Detector {
    /// The dictionaries in the app bundle (Contents/Resources/dict, built by i18n-dict), or the small
    /// built-in word lists if they are missing or damaged. Loading takes a few milliseconds.
    static let app: Detector = {
        let started = DispatchTime.now().uptimeNanoseconds
        if let directory = Bundle.main.resourceURL?.appendingPathComponent("dict"),
           let detector = try? Detector.load(directory: directory) {
            Detector.appSource = String(format: "из пакета, %.1f мс",
                                        Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6)
            return detector
        }
        Detector.appSource = "встроенные (нет Resources/dict)"
        return .builtin
    }()

    /// How `app` was loaded, for the statistics.
    nonisolated(unsafe) static var appSource = "ещё не загружены"

    static var appSummary: String {
        let detector = Detector.app
        return "Словари: EN \(detector.model(.english).lexicon.count), RU \(detector.model(.russian).lexicon.count) слов, \(appSource)"
    }
}
