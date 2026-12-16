import AppKit
import Carbon

/// Secure keyboard entry hides every key from event taps. Polls it cheaply on the main thread
/// and names the process that holds it; only a state that lasts is reported, so typing a
/// password in a browser does not flash a warning.
final class SecureInputMonitor {
    private static let reportAfter: UInt64 = 4_000_000_000

    private(set) var blockingApp: String?
    private var blockingPID: pid_t = 0
    private var since: UInt64 = 0
    private var sincePID: pid_t = -1
    private var timer: Timer?
    var onChange: (() -> Void)?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
        timer?.tolerance = 1
    }

    private func poll() {
        let enabled = IsSecureEventInputEnabled()
        let pid = enabled ? Self.holderPID() : 0
        // Our own secure field (self-test) is not a problem worth a warning.
        guard enabled, pid != ProcessInfo.processInfo.processIdentifier else {
            since = 0
            sincePID = -1
            if blockingApp != nil {
                blockingApp = nil
                blockingPID = 0
                onChange?()
            }
            return
        }
        let now = monotonicNow()
        if sincePID != pid {
            sincePID = pid
            since = now
        }
        guard now &- since >= Self.reportAfter, blockingPID != pid || blockingApp == nil else { return }
        blockingPID = pid
        blockingApp = Self.name(of: pid)
        log.notice("Secure input held by \(self.blockingApp ?? "?", privacy: .public) (\(pid))")
        onChange?()
    }

    /// The session dictionary names the process that enabled secure input.
    private static func holderPID() -> pid_t {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return 0 }
        return (session["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value ?? 0
    }

    private static func name(of pid: pid_t) -> String {
        guard pid > 0 else { return "неизвестное приложение" }
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName { return name }
        var buffer = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : "процесс \(pid)"
    }

    func explain() {
        guard let app = blockingApp else { return }
        let alert = NSAlert()
        alert.messageText = "«\(app)» включило защищённый ввод"
        let system = app == "loginwindow"
        alert.informativeText = """
            Пока защищённый ввод включён, macOS скрывает нажатия клавиш от всех программ, \
            и i18n-switcher не может исправлять текст.

            """ + (system
                ? "Его удерживает сама система. Заблокируйте экран (⌃⌘Q) и войдите снова."
                : """
                  Обычно его включает поле пароля в фокусе: перейдите в другое поле или окно. \
                  В Терминале и iTerm2 выключите «Защищённый ввод с клавиатуры» в меню приложения. \
                  Если не помогло, перезапустите «\(app)».
                  """)
        alert.addButton(withTitle: "Готово")
        let running = blockingPID > 0 ? NSRunningApplication(processIdentifier: blockingPID) : nil
        if !system, running?.activationPolicy == .regular { alert.addButton(withTitle: "Показать «\(app)»") }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if alert.runModal() == .alertSecondButtonReturn {
            running?.activate()
        }
    }
}
