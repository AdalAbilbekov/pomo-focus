import Cocoa

// MARK: - История сессий (~/Library/Application Support/PomodoroFocus/sessions.json)

struct Session: Codable {
    let end: Date
    let minutes: Int
}

let historyURL: URL = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PomodoroFocus", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("sessions.json")
}()

func decodeSessions(_ data: Data) -> [Session]? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try? decoder.decode([Session].self, from: data)
}

func loadSessions() -> [Session] {
    guard let data = try? Data(contentsOf: historyURL) else { return [] }
    return decodeSessions(data) ?? []
}

func saveSession(_ session: Session) {
    var all: [Session] = []
    if let data = try? Data(contentsOf: historyURL) {
        if let decoded = decodeSessions(data) {
            all = decoded
        } else {
            // Файл не читается — не затираем историю, а откладываем его в сторону
            let backup = historyURL.deletingPathExtension()
                .appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: historyURL, to: backup)
        }
    }
    all.append(session)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(all) {
        try? data.write(to: historyURL, options: .atomic)
    }
}

func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let mod10 = n % 10, mod100 = n % 100
    if mod10 == 1 && mod100 != 11 { return one }
    if (2...4).contains(mod10) && !(12...14).contains(mod100) { return few }
    return many
}

func formatDuration(_ minutes: Int) -> String {
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return "\(m) мин" }
    return m == 0 ? "\(h) ч" : "\(h) ч \(m) мин"
}

// MARK: - Сетка за год, как на GitHub, только помидорная

class HeatmapView: NSView {
    static let size = NSSize(width: 855, height: 240)

    let cell: CGFloat = 12
    let pitch: CGFloat = 15
    let gridLeft: CGFloat = 40
    let gridTop: CGFloat = 82
    let weeks = 53

    var perDay: [Date: (count: Int, minutes: Int)] = [:]
    var startDay = Date()
    var hoverText: String?

    let cal = Calendar.current
    let ru = Locale(identifier: "ru_RU")

    override var isFlipped: Bool { true }

    func reload(_ sessions: [Session] = loadSessions()) {
        perDay = [:]
        for s in sessions {
            let day = cal.startOfDay(for: s.end)
            let old = perDay[day] ?? (0, 0)
            perDay[day] = (old.count + 1, old.minutes + s.minutes)
        }
        // Последний столбец — текущая неделя, недели начинаются с понедельника
        let today = cal.startOfDay(for: Date())
        let weekdayIndex = (cal.component(.weekday, from: today) + 5) % 7
        startDay = cal.date(byAdding: .day, value: -((weeks - 1) * 7 + weekdayIndex), to: today)!
        hoverText = nil
        needsDisplay = true
    }

    func day(col: Int, row: Int) -> Date? {
        let d = cal.date(byAdding: .day, value: col * 7 + row, to: startDay)!
        return d > Date() ? nil : d
    }

    func color(_ count: Int) -> NSColor {
        switch count {
        case 0: return NSColor.gray.withAlphaComponent(0.18)
        case 1: return NSColor.systemRed.withAlphaComponent(0.3)
        case 2: return NSColor.systemRed.withAlphaComponent(0.55)
        case 3...4: return NSColor.systemRed.withAlphaComponent(0.8)
        default: return NSColor.systemRed
        }
    }

    func cellRect(col: Int, row: Int) -> NSRect {
        NSRect(x: gridLeft + CGFloat(col) * pitch, y: gridTop + CGFloat(row) * pitch, width: cell, height: cell)
    }

    func text(_ s: String, at p: NSPoint, size: CGFloat = 11, color: NSColor = .secondaryLabelColor, bold: Bool = false) {
        let font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let today = cal.startOfDay(for: Date())

        // Цифры сверху: сегодня, за год, серия дней подряд
        let todayCount = perDay[today]?.count ?? 0
        let year = perDay.filter { $0.key >= startDay }.values
        let yearCount = year.reduce(0) { $0 + $1.count }
        let yearMinutes = year.reduce(0) { $0 + $1.minutes }
        var streak = 0
        var d = perDay[today] == nil ? cal.date(byAdding: .day, value: -1, to: today)! : today
        while perDay[d] != nil {
            streak += 1
            d = cal.date(byAdding: .day, value: -1, to: d)!
        }
        let totalMinutes = perDay.values.reduce(0) { $0 + $1.minutes }
        // Среднее за все дни с первой сессии до сегодня, включая дни без помодоро
        let daysSinceFirst = perDay.keys.min().map { cal.dateComponents([.day], from: $0, to: today).day! + 1 } ?? 1
        let stats: [(String, String)] = [
            (formatDuration(totalMinutes), "всего за всё время"),
            (formatDuration(totalMinutes / daysSinceFirst), "в среднем в день"),
            ("\(todayCount)", "сегодня"),
            ("\(yearCount)", "\(plural(yearCount, "сессия", "сессии", "сессий")) за год · \(formatDuration(yearMinutes))"),
            ("\(streak)", "\(plural(streak, "день", "дня", "дней")) подряд"),
        ]
        var x = gridLeft
        for (value, label) in stats {
            text(value, at: NSPoint(x: x, y: 16), size: 22, color: .labelColor, bold: true)
            text(label, at: NSPoint(x: x, y: 44))
            // Ширина колонки по самой длинной строке + отступ
            let width = max(value.size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 22)]).width,
                            label.size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width)
            x += width + 48
        }

        // Месяцы над столбцами
        let monthFormat = DateFormatter()
        monthFormat.locale = ru
        monthFormat.dateFormat = "LLL"
        var lastMonth = -1
        for col in 0..<weeks {
            let first = cal.date(byAdding: .day, value: col * 7, to: startDay)!
            let month = cal.component(.month, from: first)
            if month != lastMonth && col < weeks - 2 {
                let name = monthFormat.string(from: first).replacingOccurrences(of: ".", with: "")
                text(name, at: NSPoint(x: gridLeft + CGFloat(col) * pitch, y: gridTop - 16), size: 10)
            }
            lastMonth = month
        }

        // Дни недели слева
        for (row, name) in [(0, "Пн"), (2, "Ср"), (4, "Пт")] {
            text(name, at: NSPoint(x: 10, y: gridTop + CGFloat(row) * pitch - 1), size: 10)
        }

        // Квадратики
        for col in 0..<weeks {
            for row in 0..<7 {
                guard let day = day(col: col, row: row) else { continue }
                color(perDay[day]?.count ?? 0).setFill()
                NSBezierPath(roundedRect: cellRect(col: col, row: row), xRadius: 2.5, yRadius: 2.5).fill()
            }
        }

        // Подсказка под сеткой и легенда справа
        let bottom = gridTop + 7 * pitch + 12
        text(hoverText ?? "Наведите на квадратик, чтобы увидеть день", at: NSPoint(x: gridLeft, y: bottom))
        let legendRight = gridLeft + CGFloat(weeks) * pitch
        var lx = legendRight - 5 * pitch - 50
        text("Меньше", at: NSPoint(x: lx - 46, y: bottom), size: 10)
        for count in [0, 1, 2, 3, 5] {
            color(count).setFill()
            NSBezierPath(roundedRect: NSRect(x: lx, y: bottom + 2, width: cell, height: cell), xRadius: 2.5, yRadius: 2.5).fill()
            lx += pitch
        }
        text("Больше", at: NSPoint(x: lx + 4, y: bottom), size: 10)
    }

    // MARK: Наведение мышью

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let col = Int(floor((p.x - gridLeft) / pitch))
        let row = Int(floor((p.y - gridTop) / pitch))
        var newText: String?
        if (0..<weeks).contains(col), (0..<7).contains(row),
           cellRect(col: col, row: row).contains(p), let day = day(col: col, row: row) {
            let dateFormat = DateFormatter()
            dateFormat.locale = ru
            dateFormat.dateFormat = "d MMMM, EEEE"
            let info = perDay[day]
            let count = info?.count ?? 0
            let detail = count == 0 ? "нет сессий"
                : "\(count) \(plural(count, "сессия", "сессии", "сессий")), \(formatDuration(info!.minutes))"
            newText = "\(dateFormat.string(from: day)) — \(detail)"
        }
        if newText != hoverText {
            hoverText = newText
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverText = nil
        needsDisplay = true
    }
}
