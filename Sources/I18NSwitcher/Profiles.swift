import AppKit

struct AppProfile: Codable, Equatable {
    enum Learning: String, Codable, CaseIterable {
        case general, disabled, global, app, group
        var title: String {
            switch self {
            case .general: "По общей настройке"
            case .disabled: "Не запоминать"
            case .global: "Для всех приложений"
            case .app: "Для этого приложения"
            case .group: "Для профиля"
            }
        }
    }
    var cursor: Bool?
    var layout: String?
    var learning = Learning.general
    var manualAddressBar = false
}

struct Profiles: Codable, Equatable {
    var assigned: [String: String] = [:]
    var values: [String: AppProfile] = [:]

    func key(for id: String) -> String { assigned[id].map { "group." + $0 } ?? "app." + id }
    func profile(for id: String) -> AppProfile { values[key(for: id)] ?? AppProfile() }

    func learnScope(for id: String, enabled: Bool) -> String? {
        switch profile(for: id).learning {
        case .general: enabled ? "" : nil
        case .global: ""
        case .disabled: nil
        case .app: "app." + id
        case .group: key(for: id)
        }
    }

    static var current: Profiles {
        get {
            guard let data = UserDefaults.standard.data(forKey: "profiles"),
                  let profiles = try? JSONDecoder().decode(Self.self, from: data) else { return Profiles() }
            return profiles
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "profiles") }
    }
}

extension AppDelegate {
    func populateProfile(_ menu: NSMenu, id: String, layouts: [(String, String)],
                         editWords: @escaping (String) -> Void, changed: @escaping () -> Void) {
        menu.removeAllItems()
        guard !id.isEmpty else { return }
        var profiles = Profiles.current
        let key = profiles.key(for: id)
        var profile = profiles.profile(for: id)
        func save() {
            profiles.values[key] = profile
            Profiles.current = profiles
            changed()
        }
        func assign(_ name: String?) {
            profiles.assigned[id] = name
            if let name, profiles.values["group." + name] == nil { profiles.values["group." + name] = profile }
            Profiles.current = profiles
            changed()
        }
        let groups = menu.group("Профиль — " + (profiles.assigned[id] ?? "Собственный"))
        groups.addItem(CommandItem("Собственный", checked: profiles.assigned[id] == nil) { assign(nil) })
        for group in profiles.values.keys.sorted() where group.hasPrefix("group.") {
            let name = String(group.dropFirst(6))
            groups.addItem(CommandItem(name, checked: key == group) { assign(name) })
        }
        groups.addItem(CommandItem("Создать общий профиль…") {
            let alert = NSAlert()
            alert.messageText = "Название нового профиля"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "Создать")
            alert.addButton(withTitle: "Отмена")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 64, profiles.values["group." + name] == nil else {
                NSSound.beep()
                return
            }
            assign(name)
        })
        let cursor = menu.group("Флаг у курсора")
        for (label, option) in [("Как в общих настройках", nil), ("Показывать", true), ("Скрывать", false)] as [(String, Bool?)] {
            cursor.addItem(CommandItem(label, checked: profile.cursor == option) { profile.cursor = option; save() })
        }
        let language = menu.group("Раскладка при активации")
        language.addItem(CommandItem("По общей настройке", checked: profile.layout == nil) { profile.layout = nil; save() })
        for (source, name) in layouts {
            language.addItem(CommandItem(name, checked: profile.layout == source) { profile.layout = source; save() })
        }
        if !Settings.sandboxed {
            menu.addItem(CommandItem("Без автоматики в адресной строке", checked: profile.manualAddressBar) {
                profile.manualAddressBar.toggle()
                save()
            })
        }
        let learning = menu.group("Запоминать отмены")
        for scope in AppProfile.Learning.allCases where scope != .group || profiles.assigned[id] != nil {
            learning.addItem(CommandItem(scope.title, checked: profile.learning == scope) {
                profile.learning = scope
                save()
            })
        }
        menu.addItem(.separator())
        menu.addItem(CommandItem("Слова этого приложения…") { editWords("app." + id) })
        if profiles.assigned[id] != nil {
            menu.addItem(CommandItem("Слова профиля…") { editWords(key) })
        }
    }
}
