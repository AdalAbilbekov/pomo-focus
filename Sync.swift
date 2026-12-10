import Foundation

// MARK: - Публикация статистики на adalabilbekov.github.io
// Приложение держит свою копию репозитория сайта и пушит туда stats.json.
// Наружу уходят только итоги по дням (число сессий и минут), без точного времени.

let siteRepoURL = "https://github.com/AdalAbilbekov/AdalAbilbekov.github.io.git"
let siteDir = historyURL.deletingLastPathComponent().appendingPathComponent("site", isDirectory: true)
let syncLogURL = historyURL.deletingLastPathComponent().appendingPathComponent("sync.log")
let syncQueue = DispatchQueue(label: "site-sync")

struct DayStats: Codable, Equatable {
    let count: Int
    let minutes: Int
}

func statsJSON(_ sessions: [Session]) -> Data {
    let dayKey = DateFormatter()
    dayKey.locale = Locale(identifier: "en_US_POSIX")
    dayKey.dateFormat = "yyyy-MM-dd"
    var days: [String: DayStats] = [:]
    for s in sessions {
        let key = dayKey.string(from: s.end)
        let old = days[key] ?? DayStats(count: 0, minutes: 0)
        days[key] = DayStats(count: old.count + 1, minutes: old.minutes + s.minutes)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    return (try? encoder.encode(["days": days])) ?? Data()
}

@discardableResult
func git(_ args: [String], in dir: URL? = nil) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = args
    if let dir { process.currentDirectoryURL = dir }
    // Без интерактивных запросов пароля: если доступа нет, просто ошибка в sync.log
    process.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }
    let errors = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    do { try process.run() } catch { return false }
    let output = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        let line = "\(Date()) git \(args.joined(separator: " ")): \(String(decoding: output, as: UTF8.self))\n"
        if let handle = try? FileHandle(forWritingTo: syncLogURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: syncLogURL)
        }
    }
    return process.terminationStatus == 0
}

// Вызывается при запуске и после каждой завершённой сессии; без интернета — догонит в следующий раз
func publishStats() {
    let data = statsJSON(loadSessions())
    syncQueue.async {
        if !FileManager.default.fileExists(atPath: siteDir.appendingPathComponent(".git").path) {
            guard git(["clone", "-q", siteRepoURL, siteDir.path]) else { return }
        }
        guard git(["pull", "-q", "--rebase"], in: siteDir) else { return }
        let file = siteDir.appendingPathComponent("stats.json")
        if (try? Data(contentsOf: file)) != data {
            guard (try? data.write(to: file, options: .atomic)) != nil else { return }
            git(["add", "stats.json"], in: siteDir)
            git(["commit", "-q", "-m", "Update pomodoro stats"], in: siteDir)
        }
        // Пушим всегда: вдруг прошлый пуш не прошёл
        git(["push", "-q"], in: siteDir)
    }
}
