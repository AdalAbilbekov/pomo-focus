import Cocoa

// Приложения, которые скрываются во время фокуса (музыка в них продолжает играть)
let blockedApps: Set<String> = [
    "com.google.Chrome",
    "com.apple.Safari",
]

let chromeID = "com.google.Chrome"

let focusMinutes = 45
let breakMinutes = 5

enum Phase { case idle, focus, rest }

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var timer: Timer?
    var remaining = 0
    var phase = Phase.idle
    var paused = false
    // Разрешённая вкладка Chrome — та, что была активной при старте фокуса
    var allowedTabId: Int?
    var knownTabIds: [Int] = []
    var allowedHost = ""
    var lastGoodURL = ""
    // Звук окончания (sound.m4a внутри приложения); держим ссылку, чтобы он доиграл до конца
    let endSound = Bundle.main.url(forResource: "sound", withExtension: "m4a")
        .flatMap { NSSound(contentsOf: $0, byReference: true) } ?? NSSound(named: "Glass")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        let guardTimer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.guardBlockedApps() }
        RunLoop.main.add(guardTimer, forMode: .common)
        updateUI()
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        if phase == .idle {
            let start = NSMenuItem(title: "Фокус \(focusMinutes) мин + отдых \(breakMinutes) мин", action: #selector(startFocus), keyEquivalent: "")
            start.target = self
            menu.addItem(start)
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        } else {
            let pauseItem = NSMenuItem(title: paused ? "Продолжить" : "Пауза", action: #selector(togglePause), keyEquivalent: "")
            pauseItem.target = self
            menu.addItem(pauseItem)
            let stopItem = NSMenuItem(title: "Остановить", action: #selector(stop), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
        }
        return menu
    }

    func updateUI() {
        let time = String(format: "%02d:%02d", remaining / 60, remaining % 60) + (paused ? " ⏸" : "")
        switch phase {
        case .idle: statusItem.button?.title = "🍅"
        case .focus: statusItem.button?.title = "🍅 \(time)"
        case .rest: statusItem.button?.title = "☕ \(time)"
        }
        statusItem.menu = buildMenu()
    }

    func startPhase(_ newPhase: Phase, minutes: Int) {
        timer?.invalidate()
        phase = newPhase
        paused = false
        remaining = minutes * 60
        // .common — чтобы таймер шёл, даже пока открыто окно с уведомлением
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if newPhase == .focus {
            pickAllowedTab()
            guardBlockedApps()
        } else {
            allowedTabId = nil
        }
        updateUI()
    }

    @objc func startFocus() {
        startPhase(.focus, minutes: focusMinutes)
    }

    // На паузе время стоит, но блокировка браузеров во время фокуса остаётся
    @objc func togglePause() {
        paused.toggle()
        updateUI()
    }

    func tick() {
        if paused { return }
        remaining -= 1
        if remaining <= 0 {
            endSound?.stop()
            endSound?.play()
            if phase == .focus {
                startPhase(.rest, minutes: breakMinutes)
                showAlert("Помодоро завершён!", "Отдых \(breakMinutes) минут. Браузеры доступны.")
            } else {
                stop()
                if showAlert("Отдых окончен!", "Начать следующий фокус?", buttons: ["Начать", "Позже"]) {
                    startFocus()
                }
            }
            return
        }
        updateUI()
    }

    @discardableResult
    func showAlert(_ title: String, _ text: String, buttons: [String] = ["OK"]) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc func stop() {
        timer?.invalidate()
        timer = nil
        phase = .idle
        paused = false
        allowedTabId = nil
        updateUI()
    }

    @objc func appActivated(_ note: Notification) {
        guard phase == .focus,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              isBlocked(app) else { return }
        app.hide()
        switchToSafeApp()
    }

    // Проверка 4 раза в секунду: браузер не должен быть ни видимым, ни активным
    func guardBlockedApps() {
        guard phase == .focus else { return }
        guardChromeTab()
        hideBlockedApps()
        if let front = NSWorkspace.shared.frontmostApplication, isBlocked(front) {
            switchToSafeApp()
        }
    }

    func hideBlockedApps() {
        NSWorkspace.shared.runningApplications.filter { isBlocked($0) && !$0.isHidden }.forEach { $0.hide() }
    }

    // Скрытого браузера мало — он остаётся активным и принимает Cmd+T, поэтому переключаемся в Claude
    func switchToSafeApp() {
        let ws = NSWorkspace.shared
        guard let url = ws.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
                ?? ws.urlForApplication(withBundleIdentifier: "com.apple.finder") else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        ws.openApplication(at: url, configuration: config)
    }

    func isBlocked(_ app: NSRunningApplication) -> Bool {
        // Если вкладка выбрана, Chrome не скрываем — его держит в рамках guardChromeTab
        if app.bundleIdentifier == chromeID && allowedTabId != nil { return false }
        return blockedApps.contains(app.bundleIdentifier ?? "")
    }

    // MARK: - Одна разрешённая вкладка Chrome

    func runScript(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result?.stringValue : nil
    }

    func chromeRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).isEmpty
    }

    func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // Запоминает активную вкладку и все уже открытые вкладки. Не вышло (нет окон, нет разрешения) — Chrome блокируется целиком
    func pickAllowedTab() {
        allowedTabId = nil
        guard chromeRunning(), let out = runScript("""
            with timeout of 3 seconds
            tell application "Google Chrome"
                set t to active tab of front window
                set out to (id of t as text) & linefeed & (URL of t)
                repeat with w in windows
                    repeat with x in tabs of w
                        set out to out & linefeed & (id of x as text)
                    end repeat
                end repeat
                return out
            end tell
            end timeout
            """) else { return }
        let lines = out.components(separatedBy: "\n")
        guard lines.count >= 3, let id = Int(lines[0]) else { return }
        lastGoodURL = lines[1]
        allowedHost = (URL(string: lines[1])?.host ?? "").replacingOccurrences(of: "www.", with: "")
        knownTabIds = lines.dropFirst(2).compactMap { Int($0) }
        allowedTabId = id
    }

    // Закрывает новые вкладки/окна, возвращает на разрешённую вкладку и не даёт уйти с её сайта
    func guardChromeTab() {
        guard let tabId = allowedTabId else { return }
        guard chromeRunning() else { allowedTabId = nil; return }
        let known = knownTabIds.map(String.init).joined(separator: ", ")
        guard let url = runScript("""
            with timeout of 2 seconds
            tell application "Google Chrome"
                set known to {\(known)}
                try
                    repeat with w in windows
                        repeat with i from (count of tabs of w) to 1 by -1
                            if known does not contain (id of tab i of w) then close tab i of w
                        end repeat
                    end repeat
                end try
                repeat with w in windows
                    repeat with i from 1 to count of tabs of w
                        set t to tab i of w
                        if id of t is \(tabId) then
                            if active tab index of w is not i then set active tab index of w to i
                            if index of w is not 1 then set index of w to 1
                            set u to URL of t
                            if u does not contain \(quoted(allowedHost)) then set URL of t to \(quoted(lastGoodURL))
                            return u
                        end if
                    end repeat
                end repeat
                return ""
            end tell
            end timeout
            """) else { return }  // Chrome занят — попробуем в следующий раз
        if url.isEmpty {
            allowedTabId = nil  // вкладку закрыли — дальше Chrome блокируется целиком
        } else if url.contains(allowedHost) {
            lastGoodURL = url
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
