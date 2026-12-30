import Cocoa

// Приложения, которые скрываются во время фокуса (музыка в них продолжает играть)
let blockedApps: Set<String> = [
    "com.google.Chrome",
    "com.apple.Safari",
]

let chromeID = "com.google.Chrome"

// Время работы и отдыха выбирается в меню и запоминается между запусками
var focusMinutes: Int {
    get { UserDefaults.standard.object(forKey: "focusMinutes") as? Int ?? 45 }
    set { UserDefaults.standard.set(newValue, forKey: "focusMinutes") }
}
var breakMinutes: Int {
    get { UserDefaults.standard.object(forKey: "breakMinutes") as? Int ?? 5 }
    set { UserDefaults.standard.set(newValue, forKey: "breakMinutes") }
}
let focusPresets = [15, 25, 30, 45, 50, 60, 90]
let breakPresets = [5, 10, 15, 20, 30]

enum Phase { case idle, focus, rest }

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var timer: Timer?
    var remaining = 0
    var phase = Phase.idle
    var paused = false
    var sessionMinutes = 0
    var statsWindow: NSWindow?
    var heatmap: HeatmapView?
    // Разрешённая вкладка Chrome — та, что была активной при старте фокуса
    var allowedTabId: String?
    var allowedHost = ""
    var lastGoodURL = ""
    // Звук окончания (sound.m4a внутри приложения); держим ссылку, чтобы он доиграл до конца
    let endSound = Bundle.main.url(forResource: "sound", withExtension: "m4a")
        .flatMap { NSSound(contentsOf: $0, byReference: true) } ?? NSSound(named: "Glass")

    func applicationDidFinishLaunching(_ notification: Notification) {
        endSound?.volume = 0.05  // 5% громкости — в полную силу слишком громко
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        let guardTimer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.guardBlockedApps() }
        RunLoop.main.add(guardTimer, forMode: .common)
        updateUI()
        publishStats()
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        if phase == .idle {
            let start = NSMenuItem(title: "Фокус \(focusMinutes) мин + отдых \(breakMinutes) мин", action: #selector(startFocus), keyEquivalent: "")
            start.target = self
            menu.addItem(start)
            menu.addItem(.separator())
            menu.addItem(durationMenu("Работа", current: focusMinutes, presets: focusPresets, action: #selector(setFocusMinutes(_:))))
            menu.addItem(durationMenu("Отдых", current: breakMinutes, presets: breakPresets, action: #selector(setBreakMinutes(_:))))
        } else {
            let pauseItem = NSMenuItem(title: paused ? "Продолжить" : "Пауза", action: #selector(togglePause), keyEquivalent: "")
            pauseItem.target = self
            menu.addItem(pauseItem)
            let stopItem = NSMenuItem(title: "Остановить", action: #selector(stop), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)
        }
        menu.addItem(.separator())
        let calcItem = NSMenuItem(title: "Когда закончу?", action: nil, keyEquivalent: "")
        let calcMenu = NSMenu()
        calcMenu.delegate = self  // время пересчитывается при каждом открытии
        calcMenu.autoenablesItems = false
        calcItem.submenu = calcMenu
        menu.addItem(calcItem)
        let statsItem = NSMenuItem(title: "Статистика", action: #selector(showStats), keyEquivalent: "")
        statsItem.target = self
        menu.addItem(statsItem)
        if phase == .idle {
            menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        }
        return menu
    }

    // MARK: - Калькулятор: во сколько закончатся N сессий

    // Секунды до конца N сессий. Идущая сессия фокуса считается первой; отдыха после последней нет
    func secondsUntilDone(sessions n: Int) -> Int {
        let focus = focusMinutes * 60, rest = breakMinutes * 60
        switch phase {
        case .idle: return n * focus + (n - 1) * rest
        case .focus: return remaining + (n - 1) * (rest + focus)
        case .rest: return remaining + n * focus + (n - 1) * rest
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let timeFormat = DateFormatter()
        timeFormat.dateFormat = "HH:mm"
        for n in 1...10 {
            let seconds = secondsUntilDone(sessions: n)
            let end = Date().addingTimeInterval(TimeInterval(seconds))
            let day = Calendar.current.isDateInToday(end) ? "" : Calendar.current.isDateInTomorrow(end) ? "завтра " : "послезавтра "
            let title = "\(n) \(plural(n, "сессия", "сессии", "сессий")) → \(day)\(timeFormat.string(from: end))  (\(formatDuration(seconds / 60)))"
            menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())
        let note = NSMenuItem(title: "Работа \(focusMinutes) мин, отдых \(breakMinutes) мин", action: nil, keyEquivalent: "")
        note.isEnabled = false
        menu.addItem(note)
    }

    // Подменю «Работа: 45 мин ▸» с готовыми вариантами и пунктом «Своё…» (tag 0)
    func durationMenu(_ name: String, current: Int, presets: [Int], action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: "\(name): \(current) мин", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for minutes in presets {
            let option = NSMenuItem(title: "\(minutes) мин", action: action, keyEquivalent: "")
            option.tag = minutes
            option.target = self
            option.state = minutes == current ? .on : .off
            sub.addItem(option)
        }
        sub.addItem(.separator())
        let custom = NSMenuItem(title: "Своё…", action: action, keyEquivalent: "")
        custom.target = self
        custom.state = presets.contains(current) ? .off : .on
        sub.addItem(custom)
        item.submenu = sub
        return item
    }

    @objc func setFocusMinutes(_ sender: NSMenuItem) {
        if let minutes = sender.tag > 0 ? sender.tag : askMinutes("Сколько минут работать?", current: focusMinutes) {
            focusMinutes = minutes
        }
        updateUI()
    }

    @objc func setBreakMinutes(_ sender: NSMenuItem) {
        if let minutes = sender.tag > 0 ? sender.tag : askMinutes("Сколько минут отдыхать?", current: breakMinutes) {
            breakMinutes = minutes
        }
        updateUI()
    }

    // Окно с полем ввода; nil — если отменили или ввели не число от 1 до 240
    func askMinutes(_ question: String, current: Int) -> Int? {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = "Число минут от 1 до 240"
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Отмена")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.stringValue = String(current)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn,
              let minutes = Int(field.stringValue.trimmingCharacters(in: .whitespaces)),
              (1...240).contains(minutes) else { return nil }
        return minutes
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
        focusLog("старт: \(newPhase == .focus ? "фокус" : "отдых") \(minutes) мин")
        if newPhase == .focus {
            sessionMinutes = minutes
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

    @objc func showStats() {
        if statsWindow == nil {
            let view = HeatmapView(frame: NSRect(origin: .zero, size: HeatmapView.size))
            let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Статистика помодоро"
            window.contentView = view
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            window.center()
            statsWindow = window
            heatmap = view
        }
        heatmap?.reload()
        NSApp.activate(ignoringOtherApps: true)
        statsWindow?.makeKeyAndOrderFront(nil)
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
                // В статистику попадают только сессии, доведённые до конца
                saveSession(Session(end: Date(), minutes: sessionMinutes))
                heatmap?.reload()
                publishStats()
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
            focusLog("впереди \(front.bundleIdentifier ?? "?") — скрываю и переключаю в Claude")
            switchToSafeApp()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.focusLog("через 0.5 с впереди: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")
            }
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

    // Журнал блокировки: ~/Library/Application Support/PomodoroFocus/focus.log
    var lastLogged = ""
    func focusLog(_ message: String) {
        guard message != lastLogged else { return }  // не повторяем одно и то же 4 раза в секунду
        lastLogged = message
        let url = historyURL.deletingLastPathComponent().appendingPathComponent("focus.log")
        let line = Data("\(Date()) \(message)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }

    var lastScriptError = 0
    @discardableResult
    func runScript(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        lastScriptError = error?[NSAppleScript.errorNumber] as? Int ?? 0
        if let error {
            focusLog("AppleScript ошибка \(lastScriptError): \(error[NSAppleScript.errorMessage] ?? "")")
        }
        return error == nil ? result?.stringValue : nil
    }

    func chromeRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).isEmpty
    }

    func quoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // Запоминает активную вкладку. Не вышло (нет окон, нет разрешения) — Chrome просто скрывается целиком
    func pickAllowedTab() {
        allowedTabId = nil
        // Chrome скрыт — значит, вкладку вы не выбирали: блокируем его целиком
        if let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).first, chrome.isHidden {
            focusLog("Chrome скрыт — разрешённой вкладки нет, блокируется целиком")
            return
        }
        guard chromeRunning(), let out = runScript("""
            with timeout of 3 seconds
            tell application "Google Chrome"
                if (count of windows) is 0 or minimized of front window then return ""
                set t to active tab of front window
                return (id of t as text) & linefeed & (URL of t)
            end tell
            end timeout
            """) else {
            focusLog(chromeRunning() ? "вкладку выбрать не удалось — Chrome скрывается целиком" : "Chrome не запущен")
            if lastScriptError == -1743 {
                showAlert("Нет доступа к Chrome",
                          "Помодоро не может следить за вкладкой. Откройте Системные настройки → Конфиденциальность и безопасность → Автоматизация → PomodoroFocus и включите Google Chrome. Пока Chrome будет скрываться целиком.")
            }
            return
        }
        let lines = out.components(separatedBy: "\n")
        guard lines.count == 2, !lines[0].isEmpty else {
            focusLog("у Chrome нет открытого окна — разрешённой вкладки нет, блокируется целиком")
            return
        }
        // Пустая или служебная вкладка (about:blank, новая вкладка) — в ней можно открыть что угодно, поэтому не разрешаем
        guard let host = siteHost(lines[1]) else {
            focusLog("активная вкладка без сайта (\(lines[1])) — Chrome блокируется целиком")
            return
        }
        lastGoodURL = lines[1]
        allowedHost = host
        allowedTabId = lines[0]
        focusLog("разрешённая вкладка \(lines[0]): \(lines[1])")
    }

    // Домен без www для http/https-адресов; nil — у адреса нет сайта
    func siteHost(_ url: String) -> String? {
        guard let u = URL(string: url), u.scheme == "http" || u.scheme == "https",
              let host = u.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // Тот же сайт или его поддомен (m.youtube.com для youtube.com)
    func isAllowedSite(_ url: String) -> Bool {
        guard let host = siteHost(url) else { return false }
        return host == allowedHost || host.hasSuffix("." + allowedHost)
    }

    // Возвращает на разрешённую вкладку и не даёт уйти с её сайта.
    // Никогда ничего не закрывает: другие вкладки и окна остаются, просто переключиться на них нельзя
    func guardChromeTab() {
        guard let tabId = allowedTabId else { return }
        guard chromeRunning() else { allowedTabId = nil; return }
        // ID сравниваем как текст: в новых версиях Chrome это строки, в старых — числа
        guard let url = runScript("""
            with timeout of 2 seconds
            tell application "Google Chrome"
                repeat with w in windows
                    repeat with i from 1 to count of tabs of w
                        set t to tab i of w
                        if (id of t as text) is \(quoted(tabId)) then
                            if active tab index of w is not i then set active tab index of w to i
                            if index of w is not 1 then set index of w to 1
                            return URL of t
                        end if
                    end repeat
                end repeat
                return ""
            end tell
            end timeout
            """) else { return }  // Chrome занят — попробуем в следующий раз
        if url.isEmpty {
            allowedTabId = nil  // вкладку закрыли — дальше Chrome просто скрывается целиком
            focusLog("разрешённую вкладку закрыли — Chrome блокируется целиком")
        } else if isAllowedSite(url) {
            lastGoodURL = url
        } else {
            focusLog("ушли на \(url) — возвращаю на \(lastGoodURL)")
            runScript("""
                with timeout of 2 seconds
                tell application "Google Chrome"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (id of t as text) is \(quoted(tabId)) then set URL of t to \(quoted(lastGoodURL))
                        end repeat
                    end repeat
                end tell
                end timeout
                """)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
