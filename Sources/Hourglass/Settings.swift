import Foundation
import Combine

enum StartMode: String, CaseIterable, Identifiable {
    case fixedTime, atLogin, manual
    var id: String { rawValue }
}

enum IslandScreens: String {
    case all, builtIn
}

/// Every preference and feature flag, persisted in UserDefaults under the property's name.
@MainActor
final class Settings: ObservableObject {
    private let d = UserDefaults.standard

    // MARK: General
    @Published var startMode: StartMode { didSet { d.set(startMode.rawValue, forKey: "startMode") } }
    /// Fixed start time in minutes after midnight (600 = 10:00 AM).
    @Published var startMinutes: Int { didSet { d.set(startMinutes, forKey: "startMinutes") } }
    @Published var dayHours: Int { didSet { d.set(dayHours, forKey: "dayHours") } }
    @Published var weekdaysOnly: Bool { didSet { d.set(weekdaysOnly, forKey: "weekdaysOnly") } }
    @Published var showWings: Bool { didSet { d.set(showWings, forKey: "showWings") } }
    @Published var showMenuBarCountdown: Bool { didSet { d.set(showMenuBarCountdown, forKey: "showMenuBarCountdown") } }
    @Published var islandScreens: IslandScreens { didSet { d.set(islandScreens.rawValue, forKey: "islandScreens") } }
    @Published var soundOn: Bool { didSet { d.set(soundOn, forKey: "soundOn") } }

    // MARK: 1 · Accountability
    @Published var checkIns: Bool { didSet { d.set(checkIns, forKey: "checkIns") } }
    @Published var oneThing: Bool { didSet { d.set(oneThing, forKey: "oneThing") } }
    @Published var hourPlan: Bool { didSet { d.set(hourPlan, forKey: "hourPlan") } }
    @Published var history: Bool { didSet { d.set(history, forKey: "history") } }

    // MARK: 2 · Awareness
    @Published var calendarAware: Bool { didSet { d.set(calendarAware, forKey: "calendarAware") } }
    @Published var holdAlertsInMeetings: Bool { didSet { d.set(holdAlertsInMeetings, forKey: "holdAlertsInMeetings") } }
    @Published var meetingHeadsUp: Bool { didSet { d.set(meetingHeadsUp, forKey: "meetingHeadsUp") } }
    @Published var meetingHeadsUpMinutes: Int { didSet { d.set(meetingHeadsUpMinutes, forKey: "meetingHeadsUpMinutes") } }
    @Published var appActivity: Bool { didSet { d.set(appActivity, forKey: "appActivity") } }
    @Published var distractionNudges: Bool { didSet { d.set(distractionNudges, forKey: "distractionNudges") } }
    /// Bundle identifiers of apps that count as distractions.
    @Published var distractingApps: [String] { didSet { d.set(distractingApps, forKey: "distractingApps") } }
    @Published var distractionMinutes: Int { didSet { d.set(distractionMinutes, forKey: "distractionMinutes") } }
    @Published var idleDetection: Bool { didSet { d.set(idleDetection, forKey: "idleDetection") } }
    @Published var idleMinutes: Int { didSet { d.set(idleMinutes, forKey: "idleMinutes") } }

    // MARK: 3 · Urgency
    @Published var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    @Published var edgeGlow: Bool { didSet { d.set(edgeGlow, forKey: "edgeGlow") } }
    @Published var spokenAlerts: Bool { didSet { d.set(spokenAlerts, forKey: "spokenAlerts") } }
    @Published var sandAnimation: Bool { didSet { d.set(sandAnimation, forKey: "sandAnimation") } }
    @Published var windDown: Bool { didSet { d.set(windDown, forKey: "windDown") } }
    @Published var windDownMinutes: Int { didSet { d.set(windDownMinutes, forKey: "windDownMinutes") } }
    @Published var windDownItems: [String] { didSet { d.set(windDownItems, forKey: "windDownItems") } }

    // MARK: 4 · Structure
    @Published var sprints: Bool { didSet { d.set(sprints, forKey: "sprints") } }
    @Published var sprintWorkMinutes: Int { didSet { d.set(sprintWorkMinutes, forKey: "sprintWorkMinutes") } }
    @Published var sprintBreakMinutes: Int { didSet { d.set(sprintBreakMinutes, forKey: "sprintBreakMinutes") } }
    @Published var pauseEnabled: Bool { didSet { d.set(pauseEnabled, forKey: "pauseEnabled") } }
    @Published var pauseCapMinutes: Int { didSet { d.set(pauseCapMinutes, forKey: "pauseCapMinutes") } }
    @Published var pauseExtendsDay: Bool { didSet { d.set(pauseExtendsDay, forKey: "pauseExtendsDay") } }
    @Published var breakNudges: Bool { didSet { d.set(breakNudges, forKey: "breakNudges") } }
    @Published var nudgeEyes: Bool { didSet { d.set(nudgeEyes, forKey: "nudgeEyes") } }
    @Published var nudgeEyesMinutes: Int { didSet { d.set(nudgeEyesMinutes, forKey: "nudgeEyesMinutes") } }
    @Published var nudgeStand: Bool { didSet { d.set(nudgeStand, forKey: "nudgeStand") } }
    @Published var nudgeStandMinutes: Int { didSet { d.set(nudgeStandMinutes, forKey: "nudgeStandMinutes") } }
    @Published var nudgeWater: Bool { didSet { d.set(nudgeWater, forKey: "nudgeWater") } }
    @Published var nudgeWaterMinutes: Int { didSet { d.set(nudgeWaterMinutes, forKey: "nudgeWaterMinutes") } }

    // MARK: 5 · Claude recap
    @Published var claudeRecap: Bool { didSet { d.set(claudeRecap, forKey: "claudeRecap") } }
    @Published var recapAutomatically: Bool { didSet { d.set(recapAutomatically, forKey: "recapAutomatically") } }
    @Published var recapIncludeGit: Bool { didSet { d.set(recapIncludeGit, forKey: "recapIncludeGit") } }
    @Published var gitFolders: [String] { didSet { d.set(gitFolders, forKey: "gitFolders") } }
    @Published var claudeModel: String { didSet { d.set(claudeModel, forKey: "claudeModel") } }

    static let defaultWindDownItems = [
        "Commit and push your work",
        "Reply to anything blocking others",
        "Close the tabs you won't need",
    ]
    static let defaultModel = "claude-opus-5-5"

    init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "startMode": StartMode.fixedTime.rawValue, "startMinutes": 600, "dayHours": 10,
            "weekdaysOnly": true, "showWings": true, "showMenuBarCountdown": true,
            "islandScreens": IslandScreens.all.rawValue, "soundOn": true,

            "checkIns": true, "oneThing": true, "hourPlan": true, "history": true,

            "calendarAware": true, "holdAlertsInMeetings": true, "meetingHeadsUp": true,
            "meetingHeadsUpMinutes": 5, "appActivity": true, "distractionNudges": false,
            "distractingApps": [String](), "distractionMinutes": 5,
            "idleDetection": true, "idleMinutes": 5,

            "haptics": true, "edgeGlow": true, "spokenAlerts": false, "sandAnimation": true,
            "windDown": true, "windDownMinutes": 30, "windDownItems": Self.defaultWindDownItems,

            "sprints": false, "sprintWorkMinutes": 50, "sprintBreakMinutes": 10,
            "pauseEnabled": true, "pauseCapMinutes": 60, "pauseExtendsDay": true,
            "breakNudges": false, "nudgeEyes": true, "nudgeEyesMinutes": 20,
            "nudgeStand": true, "nudgeStandMinutes": 45, "nudgeWater": true, "nudgeWaterMinutes": 90,

            "claudeRecap": true, "recapAutomatically": true, "recapIncludeGit": true,
            "gitFolders": ["~/data/projects"], "claudeModel": Self.defaultModel,
        ])
        func b(_ k: String) -> Bool { d.bool(forKey: k) }
        func i(_ k: String) -> Int { d.integer(forKey: k) }
        func list(_ k: String) -> [String] { d.stringArray(forKey: k) ?? [] }

        startMode = StartMode(rawValue: d.string(forKey: "startMode") ?? "") ?? .fixedTime
        startMinutes = i("startMinutes")
        dayHours = i("dayHours")
        weekdaysOnly = b("weekdaysOnly")
        showWings = b("showWings")
        showMenuBarCountdown = b("showMenuBarCountdown")
        islandScreens = IslandScreens(rawValue: d.string(forKey: "islandScreens") ?? "") ?? .all
        soundOn = b("soundOn")

        checkIns = b("checkIns")
        oneThing = b("oneThing")
        hourPlan = b("hourPlan")
        history = b("history")

        calendarAware = b("calendarAware")
        holdAlertsInMeetings = b("holdAlertsInMeetings")
        meetingHeadsUp = b("meetingHeadsUp")
        meetingHeadsUpMinutes = i("meetingHeadsUpMinutes")
        appActivity = b("appActivity")
        distractionNudges = b("distractionNudges")
        distractingApps = list("distractingApps")
        distractionMinutes = i("distractionMinutes")
        idleDetection = b("idleDetection")
        idleMinutes = i("idleMinutes")

        haptics = b("haptics")
        edgeGlow = b("edgeGlow")
        spokenAlerts = b("spokenAlerts")
        sandAnimation = b("sandAnimation")
        windDown = b("windDown")
        windDownMinutes = i("windDownMinutes")
        windDownItems = list("windDownItems")

        sprints = b("sprints")
        sprintWorkMinutes = i("sprintWorkMinutes")
        sprintBreakMinutes = i("sprintBreakMinutes")
        pauseEnabled = b("pauseEnabled")
        pauseCapMinutes = i("pauseCapMinutes")
        pauseExtendsDay = b("pauseExtendsDay")
        breakNudges = b("breakNudges")
        nudgeEyes = b("nudgeEyes")
        nudgeEyesMinutes = i("nudgeEyesMinutes")
        nudgeStand = b("nudgeStand")
        nudgeStandMinutes = i("nudgeStandMinutes")
        nudgeWater = b("nudgeWater")
        nudgeWaterMinutes = i("nudgeWaterMinutes")

        claudeRecap = b("claudeRecap")
        recapAutomatically = b("recapAutomatically")
        recapIncludeGit = b("recapIncludeGit")
        gitFolders = list("gitFolders")
        claudeModel = d.string(forKey: "claudeModel") ?? Self.defaultModel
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

    /// "9 hours 40 minutes", for speech
    static func spoken(_ t: TimeInterval) -> String {
        let m = max(0, Int(t)) / 60
        let h = m / 60, mm = m % 60
        let hours = h == 1 ? "1 hour" : "\(h) hours"
        let minutes = mm == 1 ? "1 minute" : "\(mm) minutes"
        if h == 0 { return minutes }
        return mm == 0 ? hours : "\(hours) \(minutes)"
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func clock(minutesAfterMidnight m: Int) -> String {
        let date = Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        return clock(date)
    }

    static func truncate(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n - 1)) + "…" : s
    }
}
