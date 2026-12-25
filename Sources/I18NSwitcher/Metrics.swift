import AppKit
import I18NCore
import os

/// Phase 0 measurements. Contains no typed text: only timings, counters and field roles.
final class Metrics: @unchecked Sendable {
    struct Data {
        static let bucketLimits: [UInt64] = [5_000, 10_000, 25_000, 50_000, 100_000, 500_000, 1_000_000]
        static let ringSize = 8192
        /// Callbacks that only looked at the event; the ones that posted a replacement or a
        /// replay are kept apart in `postingCallbacks`, their cost is the posting itself.
        var events = 0
        var recent = [UInt64](repeating: 0, count: ringSize)
        var postingCallbacks: [UInt64] = []
        var buckets = [Int](repeating: 0, count: bucketLimits.count + 1)
        var maxCallback: UInt64 = 0
        var corrections = 0
        var manualFixes = 0
        var manualSwitches = 0
        var selectionFixes = 0
        /// ⇧⇧ or ⌥ converted the word before the caret, read from the field.
        var caretFixes = 0
        /// ⌃⌥C and ⌃⌥T applied to a selection.
        var caseChanges = 0
        var transliterations = 0
        var plainPastes = 0
        var selectionViaClipboard = 0
        var blockedByField = 0
        var heldKeys = 0
        var timeouts = 0
        /// Replacements whose last events came after a click and were dropped.
        var cutReplacements = 0
        var tapReenabled = 0
        var injectRoundTrips: [UInt64] = []
        var switchLatencies: [UInt64] = []
        /// How long the call that selects a layout keeps the main thread.
        var switchCalls: [UInt64] = []
        var switchCallCount = 0
        var slowSwitches = 0
        var switchFailures = 0
        var replayLayoutMisses = 0
        /// Keys that came with the previous layout's character right after a switch and were
        /// given the new layout's one.
        var rewrittenKeys = 0
        /// The selected layout changed without a report of the system: found by reading it again,
        /// or by the characters of the keys.
        var missedReports = 0
        var observedLayouts = 0
        var probes: [String] = []
        var foreignKeys = 0
        var lastForeignPID: pid_t = 0
        /// Double Shift or Option with no word to fix: frontmost pid and the buffer state.
        var manualMisses: [(pid_t, String)] = []
        /// Manual corrections that worked: app, time, gesture and the number of words.
        var manualLog: [(pid_t, Date, String)] = []
        /// "Paste without formatting": when the application read the text, without the text.
        var plainPasteLog: [(pid_t, String)] = []
        /// ⌘V of "paste without formatting" dropped: the target changed before it arrived.
        var cancelledPlainPastes = 0
        /// The last words: app, length, layout and outcome, without the text.
        var recentWords: [(pid_t, String)] = []
        /// Words dropped because a key came in another layout: the events before, without text.
        var layoutIncidents: [(pid_t, String)] = []
        /// Bundle id of each application when it came forward: the report names apps that have
        /// quit since, and a reused pid does not take a word over to another app.
        var appNames: [pid_t: String] = [:]
        var changed = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: Data())

    func callback(_ nanoseconds: UInt64, posted: Bool) {
        lock.withLockUnchecked { data in
            data.changed = true
            if posted {
                data.postingCallbacks.append(nanoseconds)
                if data.postingCallbacks.count > 500 { data.postingCallbacks.removeFirst() }
                return
            }
            data.recent[data.events % Data.ringSize] = nanoseconds
            data.events += 1
            var bucket = Data.bucketLimits.count
            for (index, limit) in Data.bucketLimits.enumerated() where nanoseconds < limit {
                bucket = index
                break
            }
            data.buckets[bucket] += 1
            if nanoseconds > data.maxCallback { data.maxCallback = nanoseconds }
            data.changed = true
        }
    }

    func update(_ body: (inout Data) -> Void) {
        lock.withLockUnchecked { data in
            body(&data)
            data.changed = true
        }
    }

    func appendSample(_ value: UInt64, to keyPath: WritableKeyPath<Data, [UInt64]>) {
        update { data in
            data[keyPath: keyPath].append(value)
            if data[keyPath: keyPath].count > 200 { data[keyPath: keyPath].removeFirst() }
        }
    }

    /// The main thread, on activation: remembers what this pid is called.
    func noteApp(_ pid: pid_t, name: String?) {
        guard pid > 0, let name else { return }
        lock.withLockUnchecked { data in
            data.appNames[pid] = name
            guard data.appNames.count > 64 else { return }
            // Keep the names the report can still print.
            let used = Set(data.recentWords.map(\.0) + data.manualMisses.map(\.0) + data.manualLog.map(\.0) + data.plainPasteLog.map(\.0) + [pid])
            data.appNames = data.appNames.filter { used.contains($0.key) }
        }
    }

    func probe(_ line: String) {
        update { data in
            data.probes.append(line)
            if data.probes.count > 40 { data.probes.removeFirst() }
        }
    }

    /// Local panel may show the decision; export uses only numeric aggregates.
    func snapshot(includeOutcome: Bool = false) -> String {
        let data = lock.withLockUnchecked { $0 }
        let recent = Array(data.recent.prefix(min(data.events, Data.ringSize)))
        var lines = [
            "Автоисправления   \(data.corrections)     Ручные   \(data.manualFixes)     Выделения   \(data.selectionFixes)",
            "Блокировки поля   \(data.blockedByField)     Прерывания   \(data.cutReplacements)     Тайм-ауты   \(data.timeouts)",
            "Перезапуски перехвата   \(data.tapReenabled)     Через буфер   \(data.selectionViaClipboard)",
            "Смена дольше 100 мс   \(data.slowSwitches)     Отказы   \(data.switchFailures)",
            "", "Обработка клавиш", summary(recent), "Переключение раскладки", summary(data.switchCalls),
            "Отправка замены", summary(data.injectRoundTrips)
        ]
        if includeOutcome, let outcome = data.recentWords.last?.1 { lines.insert(outcome, at: 0) }
        return lines.joined(separator: "\n")
    }

    /// Text report, or nil if nothing changed since the last call with `onlyIfChanged`.
    func report(onlyIfChanged: Bool = false) -> String? {
        let data: Data? = lock.withLockUnchecked { data in
            if onlyIfChanged && !data.changed { return nil }
            data.changed = false
            return data
        }
        guard let data else { return nil }

        var lines = ["i18n-switcher — статистика", "Версия \(AppVersion.summary)", "", Detector.appSummary]
        let recent = Array(data.recent.prefix(min(data.events, Data.ringSize)))
        lines.append("Обработчик, обычные события: всего \(data.events), последние \(summary(recent, p99: true)), " +
                     "максимум за всё время \(format(data.maxCallback))")
        let labels = ["<5 мкс", "<10 мкс", "<25 мкс", "<50 мкс", "<100 мкс", "<500 мкс", "<1 мс", "≥1 мс"]
        for (label, count) in zip(labels, data.buckets) where count > 0 {
            lines.append("  \(label): \(count)")
        }
        lines.append("Обработчик с отправкой замены или повтора: \(summary(data.postingCallbacks))")
        lines.append("Автоисправлений: \(data.corrections), ⇧⇧: исправлений \(data.manualFixes), " +
                     "выделений \(data.selectionFixes) (через буфер обмена \(data.selectionViaClipboard)), слов перед курсором из поля \(data.caretFixes), переключений раскладки \(data.manualSwitches); регистр \(data.caseChanges), транслит \(data.transliterations), вставок без форматирования \(data.plainPastes)" +
                     (data.cancelledPlainPastes > 0 ? " (отменено до доставки ⌘V \(data.cancelledPlainPastes))" : ""))
        lines.append("Не исправлено (поле не подтверждено): \(data.blockedByField)")
        lines.append("Задержано нажатий на время замены: \(data.heldKeys), повторов без символа раскладки: \(data.replayLayoutMisses), " +
                     "нажатий в старой раскладке сразу после переключения (исправлены): \(data.rewrittenKeys)")
        lines.append("Таймаутов ожидания своих событий: \(data.timeouts), перезапусков tap: \(data.tapReenabled)")
        lines.append("Замен, прерванных щелчком (остаток не доставлен): \(data.cutReplacements)")
        lines.append("Замена, от отправки до прохождения последнего события: \(summary(data.injectRoundTrips))")
        lines.append("Смена раскладки, от вызова до уведомления системы: \(summary(data.switchLatencies))")
        lines.append("Смена раскладки, сам вызов (главный поток занят): \(summary(data.switchCalls))")
        lines.append("Смена раскладки без уведомления системы: найдена повторным чтением \(data.missedReports), по символам клавиш \(data.observedLayouts)")
        var foreign = "Нажатий от других программ (пропущены): \(data.foreignKeys)"
        if data.lastForeignPID > 0 { foreign += ", последнее от \(Self.name(data.lastForeignPID, data.appNames))" }
        lines.append(foreign)
        if !data.manualLog.isEmpty {
            let time = DateFormatter()
            time.dateFormat = "HH:mm:ss"
            lines.append("")
            lines.append("Ручные исправления и отмены (приложение: время, жест, сколько слов; без текста):")
            lines.append(contentsOf: data.manualLog.map { "  \(Self.name($0.0, data.appNames)): \(time.string(from: $0.1)), \($0.2)" })
        }
        if !data.manualMisses.isEmpty {
            lines.append("")
            lines.append("Ручные команды без слова для исправления (приложение, состояние буфера):")
            lines.append(contentsOf: data.manualMisses.map { "  \(Self.name($0.0, data.appNames)): \($0.1)" })
        }
        if !data.plainPasteLog.isEmpty {
            lines.append("")
            lines.append("Вставка без форматирования (приложение: когда прочитан текст):")
            lines.append(contentsOf: data.plainPasteLog.map { "  \(Self.name($0.0, data.appNames)): \($0.1)" })
        }
        if !data.layoutIncidents.isEmpty {
            lines.append("")
            lines.append("Слова, сброшенные сменой раскладки (события перед сбросом, без текста):")
            for (pid, text) in data.layoutIncidents {
                lines.append("  \(Self.name(pid, data.appNames)): " + text)
            }
        }
        if !data.recentWords.isEmpty {
            lines.append("")
            lines.append("Последние слова (приложение: длина, раскладка, режим → решение; без текста):")
            lines.append(contentsOf: data.recentWords.map { "  \(Self.name($0.0, data.appNames)): \($0.1)" })
        }
        lines.append("")
        lines.append("Проверки поля (приложение, роль, решение):")
        lines.append(contentsOf: data.probes.map { "  " + $0 })
        return lines.joined(separator: "\n")
    }

    private static func name(_ pid: pid_t, _ known: [pid_t: String]) -> String {
        if let name = known[pid] { return name }
        if let app = NSRunningApplication(processIdentifier: pid) {
            return app.bundleIdentifier ?? app.localizedName ?? "pid \(pid)"
        }
        var buffer = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? "\(String(cString: buffer)) (pid \(pid))" : "pid \(pid)"
    }

    private func summary(_ values: [UInt64], p99: Bool = true) -> String {
        guard !values.isEmpty else { return "нет данных" }
        let sorted = values.sorted()
        let median = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        var text = "n=\(values.count), медиана \(format(median)), p95 \(format(p95))"
        if p99 { text += ", p99 \(format(sorted[min(sorted.count - 1, sorted.count * 99 / 100)]))" }
        return text + ", максимум \(format(sorted.last!))"
    }

    private func format(_ nanoseconds: UInt64) -> String {
        nanoseconds < 1_000_000
            ? String(format: "%.1f мкс", Double(nanoseconds) / 1_000)
            : String(format: "%.2f мс", Double(nanoseconds) / 1_000_000)
    }
}
