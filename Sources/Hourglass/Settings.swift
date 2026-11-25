import Foundation
import Combine

enum StartMode: String {
    case fixedTime, atLogin, manual
}

enum IslandScreens: String {
    case all, builtIn
}

@MainActor
final class Settings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var startMode: StartMode { didSet { defaults.set(startMode.rawValue, forKey: Key.startMode) } }
    /// Fixed start time in minutes after midnight (600 = 10:00 AM).
    @Published var startMinutes: Int { didSet { defaults.set(startMinutes, forKey: Key.startMinutes) } }
    @Published var dayHours: Int { didSet { defaults.set(dayHours, forKey: Key.dayHours) } }
    @Published var weekdaysOnly: Bool { didSet { defaults.set(weekdaysOnly, forKey: Key.weekdaysOnly) } }
    @Published var showWings: Bool { didSet { defaults.set(showWings, forKey: Key.showWings) } }
    @Published var showMenuBarCountdown: Bool { didSet { defaults.set(showMenuBarCountdown, forKey: Key.showMenuBarCountdown) } }
    @Published var islandScreens: IslandScreens { didSet { defaults.set(islandScreens.rawValue, forKey: Key.islandScreens) } }
    @Published var soundOn: Bool { didSet { defaults.set(soundOn, forKey: Key.soundOn) } }

    private enum Key {
        static let startMode = "startMode"
        static let startMinutes = "startMinutes"
        static let dayHours = "dayHours"
        static let weekdaysOnly = "weekdaysOnly"
        static let showWings = "showWings"
        static let showMenuBarCountdown = "showMenuBarCountdown"
        static let islandScreens = "islandScreens"
        static let soundOn = "soundOn"
    }

    init() {
        defaults.register(defaults: [
            Key.startMode: StartMode.fixedTime.rawValue,
            Key.startMinutes: 600,
            Key.dayHours: 10,
            Key.weekdaysOnly: true,
            Key.showWings: true,
            Key.showMenuBarCountdown: true,
            Key.islandScreens: IslandScreens.all.rawValue,
            Key.soundOn: true,
        ])
        startMode = StartMode(rawValue: defaults.string(forKey: Key.startMode) ?? "") ?? .fixedTime
        startMinutes = defaults.integer(forKey: Key.startMinutes)
        dayHours = defaults.integer(forKey: Key.dayHours)
        weekdaysOnly = defaults.bool(forKey: Key.weekdaysOnly)
        showWings = defaults.bool(forKey: Key.showWings)
        showMenuBarCountdown = defaults.bool(forKey: Key.showMenuBarCountdown)
        islandScreens = IslandScreens(rawValue: defaults.string(forKey: Key.islandScreens) ?? "") ?? .all
        soundOn = defaults.bool(forKey: Key.soundOn)
    }

    var startTimeLabel: String { Fmt.clock(minutesAfterMidnight: startMinutes) }

    var autoStartSummary: String {
        let days = weekdaysOnly ? " on weekdays" : " every day"
        switch startMode {
        case .fixedTime: return "Auto-starts at \(startTimeLabel)\(days)"
        case .atLogin: return "Auto-starts when you log in\(days)"
        case .manual: return "Start it here or from the menu bar"
        }
    }
}

enum Fmt {
    /// 6:42:10
    static func hms(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    /// 6:42
    static func hmClock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 3600, (s % 3600) / 60)
    }

    /// 42:10
    static func ms(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// 6h 42m, or 42m under an hour
    static func hm(_ t: TimeInterval) -> String {
        let m = max(0, Int(t)) / 60
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func clock(minutesAfterMidnight m: Int) -> String {
        let date = Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        return clock(date)
    }
}
