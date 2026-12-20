import AppKit

enum Gesture: String, CaseIterable, Codable {
    case doubleShift, option, chord, left, right, c, t, p, v
    var title: String {
        switch self {
        case .doubleShift: "⇧⇧"
        case .option: "Одиночный ⌥"
        case .chord: "Оба ⇧"
        case .left: "Левый ⇧"
        case .right: "Правый ⇧"
        case .c: "⌃⌥C"
        case .t: "⌃⌥T"
        case .p: "⌃⌥P"
        case .v: "⌃⌥V"
        }
    }
}

enum Binding: String, CaseIterable, Codable {
    case off, fix, toggle, english, russian, auto, changeCase, transliterate, phrase, pair, plainPaste
    var title: String {
        switch self {
        case .off: "Выключено"
        case .fix: "Исправить или отменить"
        case .toggle: "Только сменить раскладку"
        case .english: "Английская"
        case .russian: "Русская"
        case .auto: "Включить или выключить автоматику"
        case .changeCase: "Регистр выделения"
        case .transliterate: "Транслит выделения"
        case .pair: "Выделение в другой паре"
        case .phrase: "Последние слова (эксперимент)"
        case .plainPaste: "Вставить без форматирования"
        }
    }
}

struct Bindings: Codable, Equatable {
    private(set) var actions: [String: Binding] = ["doubleShift": .fix, "option": .fix, "chord": .auto,
                                                   "c": .changeCase, "t": .transliterate, "v": .plainPaste]
    init() {}
    init(legacy defaults: UserDefaults) {
        for (gesture, key) in [(Gesture.option, "optionTap"), (.chord, "shiftChord"),
                               (.c, "caseHotkey"), (.t, "translitHotkey")] where defaults.object(forKey: key) as? Bool == false {
            actions[gesture.rawValue] = nil
        }
    }
    subscript(_ gesture: Gesture) -> Binding { actions[gesture.rawValue] ?? .off }
    var valid: Bool {
        actions.keys.allSatisfy { Gesture(rawValue: $0) != nil } &&
            (self[.doubleShift] == .off || (self[.left] == .off && self[.right] == .off))
    }

    mutating func set(_ gesture: Gesture, _ binding: Binding) {
        actions[gesture.rawValue] = binding == .off ? nil : binding
        guard binding != .off else { return }
        if gesture == .left || gesture == .right { actions["doubleShift"] = nil }
        if gesture == .doubleShift { actions["left"] = nil; actions["right"] = nil }
    }
}

enum Pause: Equatable {
    case running, indefinite, until(Date), application(pid_t)

    func active(now: Date, pid: pid_t) -> Bool {
        switch self {
        case .running: false
        case .indefinite: true
        case .until(let date): now < date
        case .application(let original): original == pid
        }
    }

    var title: String {
        switch self {
        case .running: "Пауза"
        case .indefinite: "Продолжить работу"
        case .application: "Продолжить (пауза до смены приложения)"
        case .until(let date): "Продолжить (осталось \(max(1, Int(ceil(date.timeIntervalSinceNow / 60)))) мин)"
        }
    }
}

final class CommandItem: NSMenuItem {
    private var performAction: (() -> Void)?
    init(_ title: String, checked: Bool = false, perform: @escaping () -> Void) {
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        performAction = perform
        target = self
        state = checked ? .on : .off
    }
    required init(coder: NSCoder) { super.init(coder: coder) }
    @objc private func run() { performAction?() }
}

extension NSMenu {
    @discardableResult
    func group(_ title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let child = NSMenu()
        item.submenu = child
        addItem(item)
        return child
    }
}
