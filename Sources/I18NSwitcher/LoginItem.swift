import AppKit
import ServiceManagement

/// Launch at login through `SMAppService.mainApp` (macOS 13+), which also works in the sandbox.
/// The system keeps the state, so the menu reads it every time it opens: the user may switch
/// it off in System Settings → General → Login Items.
enum LoginItem {
    enum State { case on, off, needsApproval }

    static var state: State {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    static func toggle() {
        let service = SMAppService.mainApp
        do {
            switch state {
            case .on:
                try service.unregister()
            case .off:
                try service.register()
                if state == .needsApproval { SMAppService.openSystemSettingsLoginItems() }
            case .needsApproval:
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Не удалось изменить автозапуск"
            alert.informativeText = "\(error.localizedDescription)\n\nВключить можно вручную: Системные настройки → Основные → Объекты входа."
            alert.addButton(withTitle: "Открыть настройки")
            alert.addButton(withTitle: "Закрыть")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}
