import Foundation

struct PauseInterval: Codable, Equatable {
    var start: Date
    var end: Date?
}

struct CheckIn: Codable, Equatable, Identifiable {
    var id = UUID()
    /// 1-based hour of the day the note is about.
    var hour: Int
    var text: String
    var at: Date
}

struct Meeting: Codable, Equatable, Identifiable, Hashable {
    var id: String
    var title: String
    var start: Date
    var end: Date
}

/// Everything about one work day. Saved as JSON in
/// ~/Library/Application Support/Hourglass/days/<yyyy-MM-dd>.json
struct DayRecord: Codable, Equatable {
    var day: String
    var start: Date?
    var hours: Int
    /// Highest hour mark already announced (0 = none yet).
    var lastAlertedHour = 0
    var endedAt: Date?
    var completed = false
    var pauses: [PauseInterval] = []
    var oneThing: String?
    var shipped: Bool?
    /// One entry per hour of the day (0-based); blank = carry on with the previous one.
    var plan: [String] = []
    var checkIns: [CheckIn] = []
    /// "hourIndex" -> app name -> seconds in front.
    var activity: [String: [String: Double]] = [:]
    /// "hourIndex" -> idle seconds.
    var idle: [String: Double] = [:]
    var meetings: [Meeting] = []
    var windDownShown = false
    var windDownDone: [String] = []
    var tomorrowFirstTask: String?
    var recap: String?

    init(day: String, hours: Int) {
        self.day = day
        self.hours = hours
    }

    enum CodingKeys: String, CodingKey {
        case day, start, hours, lastAlertedHour, endedAt, completed, pauses, oneThing, shipped, plan,
             checkIns, activity, idle, meetings, windDownShown, windDownDone, tomorrowFirstTask, recap
    }

    // Tolerant decoding so older files keep loading as fields are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(String.self, forKey: .day)
        hours = try c.decodeIfPresent(Int.self, forKey: .hours) ?? 10
        start = try c.decodeIfPresent(Date.self, forKey: .start)
        lastAlertedHour = try c.decodeIfPresent(Int.self, forKey: .lastAlertedHour) ?? 0
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        completed = try c.decodeIfPresent(Bool.self, forKey: .completed) ?? false
        pauses = try c.decodeIfPresent([PauseInterval].self, forKey: .pauses) ?? []
        oneThing = try c.decodeIfPresent(String.self, forKey: .oneThing)
        shipped = try c.decodeIfPresent(Bool.self, forKey: .shipped)
        plan = try c.decodeIfPresent([String].self, forKey: .plan) ?? []
        checkIns = try c.decodeIfPresent([CheckIn].self, forKey: .checkIns) ?? []
        activity = try c.decodeIfPresent([String: [String: Double]].self, forKey: .activity) ?? [:]
        idle = try c.decodeIfPresent([String: Double].self, forKey: .idle) ?? [:]
        meetings = try c.decodeIfPresent([Meeting].self, forKey: .meetings) ?? []
        windDownShown = try c.decodeIfPresent(Bool.self, forKey: .windDownShown) ?? false
        windDownDone = try c.decodeIfPresent([String].self, forKey: .windDownDone) ?? []
        tomorrowFirstTask = try c.decodeIfPresent(String.self, forKey: .tomorrowFirstTask)
        recap = try c.decodeIfPresent(String.self, forKey: .recap)
    }
}

extension DayRecord {
    func paused(until now: Date) -> TimeInterval {
        pauses.reduce(0) { total, p in total + max(0, (p.end ?? now).timeIntervalSince(p.start)) }
    }

    /// Real seconds worked, excluding pauses (used by history and the recap).
    func workedSeconds(now: Date, hourLength: TimeInterval = 3600) -> TimeInterval {
        guard let start else { return 0 }
        let plannedEnd = start.addingTimeInterval(Double(hours) * hourLength + paused(until: now))
        let stop = endedAt ?? (completed ? plannedEnd : min(now, plannedEnd))
        return max(0, stop.timeIntervalSince(start) - paused(until: stop))
    }

    var idleSeconds: TimeInterval { idle.values.reduce(0, +) }

    /// App name -> seconds across the whole day.
    var appTotals: [String: Double] {
        activity.values.reduce(into: [:]) { totals, hour in
            for (app, secs) in hour { totals[app, default: 0] += secs }
        }
    }
}

@MainActor
final class DayStore {
    private let dir: URL?
    private var memory: [String: DayRecord] = [:]

    init(persistent: Bool) {
        if persistent {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let days = base.appendingPathComponent("Hourglass/days", isDirectory: true)
            try? FileManager.default.createDirectory(at: days, withIntermediateDirectories: true)
            dir = days
        } else {
            dir = nil
        }
    }

    nonisolated static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hourglass", isDirectory: true)
    }

    nonisolated static func key(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    nonisolated static func date(forKey key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func load(_ key: String) -> DayRecord? {
        guard let dir else { return memory[key] }
        let url = dir.appendingPathComponent("\(key).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(DayRecord.self, from: data)
    }

    func save(_ record: DayRecord) {
        guard let dir else { memory[record.day] = record; return }
        guard let data = try? Self.encoder.encode(record) else { return }
        try? data.write(to: dir.appendingPathComponent("\(record.day).json"), options: .atomic)
    }

    func all() -> [DayRecord] {
        guard let dir else { return memory.values.sorted { $0.day < $1.day } }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? Self.decoder.decode(DayRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.day < $1.day }
    }

    func latest(before key: String) -> DayRecord? {
        all().last { $0.day < key && $0.start != nil }
    }
}

/// Streaks and averages for the History window and the start-of-day alert.
struct HistoryStats {
    let currentStreak: Int
    let bestStreak: Int
    let averageStart: String?
    let averageOvertime: TimeInterval
    let thisWeek: TimeInterval

    init(records: [DayRecord], weekdaysOnly: Bool, now: Date = Date()) {
        let cal = Calendar.current
        let byDay = Dictionary(records.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        func counts(_ date: Date) -> Bool { !(weekdaysOnly && cal.isDateInWeekend(date)) }

        // Current streak: walk back from today; today only counts once it's complete.
        var streak = 0
        var date = cal.startOfDay(for: now)
        for offset in 0..<400 {
            if counts(date) {
                let done = byDay[DayStore.key(date)]?.completed == true
                if done { streak += 1 } else if offset > 0 { break }
            }
            date = cal.date(byAdding: .day, value: -1, to: date) ?? date
        }
        currentStreak = streak

        var best = 0, run = 0
        if let first = records.first.flatMap({ DayStore.date(forKey: $0.day) }) {
            var d = first
            while d <= now {
                if counts(d) {
                    if byDay[DayStore.key(d)]?.completed == true { run += 1; best = max(best, run) }
                    else if !cal.isDateInToday(d) { run = 0 }
                }
                d = cal.date(byAdding: .day, value: 1, to: d) ?? now.addingTimeInterval(1)
            }
        }
        bestStreak = best

        let starts = records.suffix(30).compactMap(\.start)
        if starts.isEmpty {
            averageStart = nil
        } else {
            let minutes = starts.map { cal.component(.hour, from: $0) * 60 + cal.component(.minute, from: $0) }
            averageStart = Fmt.clock(minutesAfterMidnight: minutes.reduce(0, +) / minutes.count)
        }

        let finished = records.filter(\.completed)
        averageOvertime = finished.isEmpty ? 0 : finished
            .map { max(0, $0.workedSeconds(now: now) - Double($0.hours) * 3600) }
            .reduce(0, +) / Double(finished.count)

        let week = cal.dateInterval(of: .weekOfYear, for: now)
        thisWeek = records.filter { r in
            guard let s = r.start, let week else { return false }
            return week.contains(s)
        }.reduce(0) { $0 + $1.workedSeconds(now: now) }
    }
}
