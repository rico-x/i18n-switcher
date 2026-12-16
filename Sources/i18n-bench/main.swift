// Measures the hot paths of I18NCore: per-key state machine and word-boundary decisions.
// Run: swift run -c release i18n-bench
import Foundation
import I18NCore

let us = KeyLayout.fixtureUS
let ru = KeyLayout.fixtureRussianPC

let clock = ContinuousClock()
let detector = clock.measure { _ = Detector.builtin }
print("Model build (built-in lists): \(detector)")
let loaded = clock.measure { _ = try? Detector.load(directory: URL(fileURLWithPath: "Resources/dict")) }
print("Dictionary load (Resources/dict): \(loaded)")

let englishWords = ["hello", "world", "keyboard", "layout", "windows", "programming", "release", "network",
                    "server", "kubernetes", "terraform", "ansible", "deploy", "monitoring", "grafana"]
let russianWords = ["привет", "раскладка", "клавиатура", "сервер", "работа", "сегодня", "проверка",
                    "автономность", "кластер", "мониторинг", "переключение", "исключение", "настройка"]

/// Each sample: strokes and the layout they were typed in (right or wrong layout).
var samples: [([KeyStroke], Int)] = []
for word in englishWords {
    samples.append((us.strokes(for: word)!, 0))          // correct English
    samples.append((us.strokes(for: word)!, 1))          // English typed in Russian layout
}
for word in russianWords {
    samples.append((ru.strokes(for: word)!, 1))          // correct Russian
    samples.append((ru.strokes(for: word)!, 0))          // Russian typed in US layout
}

var engine = TypingEngine(detector: .builtin)
engine.setLayouts([us, ru])
let space = KeyStroke(keyCode: MacKey.space, shift: false)

let rounds = 20_000
var keys = 0
var corrections = 0
var now: UInt64 = 1
let elapsed = clock.measure {
    for _ in 0..<rounds {
        for (strokes, layout) in samples {
            for stroke in strokes + [space] {
                now &+= 1_000
                keys += 1
                let event = KeyEventInfo(keyCode: stroke.keyCode, shift: stroke.shift, timestamp: now)
                _ = engine.keyDown(event, layout: layout) { _ in corrections += 1; return true }
            }
        }
    }
}

let words = rounds * samples.count
let totalNs = Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
print("Typed \(keys) keys / \(words) words, \(corrections) corrections in \(elapsed)")
print(String(format: "Average per key (incl. boundary decisions): %.0f ns", totalNs / Double(keys)))
print(String(format: "Average per word: %.2f µs", totalNs / Double(words) / 1000))

// Worst case: unknown long word forces the n-gram path on both languages.
let unknown = us.strokes(for: "cjdthityyjktnybq")! // «совершеннолетний» in the wrong layout
let source = us.scalars(unknown)!, target = ru.scalars(unknown)!
let ngramRounds = 200_000
var hits = 0
let ngram = clock.measure {
    for _ in 0..<ngramRounds {
        if Detector.builtin.correctToken(source: source, from: .english, target: target, to: .russian) != nil { hits += 1 }
    }
}
let ngramNs = Double(ngram.components.seconds) * 1e9 + Double(ngram.components.attoseconds) / 1e9
print(String(format: "Unknown 16-letter word, n-gram path: %.2f µs per decision (corrected: %@)",
             ngramNs / Double(ngramRounds) / 1000, hits > 0 ? "yes" : "no"))

// Per key with the shipped dictionaries, as the app runs, without and with correction in the
// middle of a word: corrections switch the layout and the rest of the word follows on it.
if let shipped = try? Detector.load(directory: URL(fileURLWithPath: "Resources/dict")) {
    func perKey(midWord: Bool) -> (average: Double, p50: UInt64, p99: UInt64, p999: UInt64, max: UInt64, early: Int) {
        var engine = TypingEngine(detector: shipped)
        engine.setLayouts([us, ru])
        engine.correctsMidWord = midWord
        var times: [UInt64] = []
        times.reserveCapacity(2_000_000)
        var now: UInt64 = 1
        var early = 0
        for _ in 0..<5_000 {
            for (strokes, start) in samples {
                var layout = start
                for stroke in strokes + [space] {
                    now &+= 1_000
                    let event = KeyEventInfo(keyCode: stroke.keyCode, shift: stroke.shift, timestamp: now)
                    let begin = mach_absolute_time()
                    _ = engine.keyDown(event, layout: layout) { replacement in
                        if replacement.boundary == nil { early += 1 }
                        if let target = replacement.switchTo { layout = target }
                        return true
                    }
                    times.append(mach_absolute_time() - begin)
                }
            }
        }
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let nanos = times.map { $0 * UInt64(info.numer) / UInt64(info.denom) }.sorted()
        func at(_ q: Double) -> UInt64 { nanos[min(nanos.count - 1, Int(Double(nanos.count) * q))] }
        let average = Double(nanos.reduce(0, +)) / Double(nanos.count)
        return (average, at(0.5), at(0.99), at(0.999), nanos.last!, early)
    }
    _ = perKey(midWord: true) // warm-up
    for midWord in [false, true] {
        let r = perKey(midWord: midWord)
        print(String(format: "Per key, shipped dictionaries, mid-word %@: average %.0f ns, p50 %llu ns, p99 %llu ns, p99.9 %llu ns, max %llu ns (mid-word corrections %d)",
                     midWord ? "on " : "off", r.average, r.p50, r.p99, r.p999, r.max, r.early))
    }
}
