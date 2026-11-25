import AppKit
import Combine

struct Session: Codable, Equatable {
    var start: Date
    var hours: Int
    /// Highest hour mark already announced (0 = none yet).
    var lastAlertedHour: Int
    var endedAt: Date?
}

enum Phase { case idle, running, overtime }
enum Urgency { case calm, warning, critical, over }

struct IslandAlert: Identifiable, Equatable {
    enum Kind { case started, hourly, finished }
    let id = UUID()
    let kind: Kind
    let eyebrow: String
    let headline: String
    let tagline: String
}

/// The whole timer is derived from one fact: when the day started.
@MainActor
final class WorkDay: ObservableObject {
    @Published private(set) var now = Date()
    @Published private(set) var session: Session?
    @Published private(set) var alert: IslandAlert?

    let settings: Settings
    let demo: Bool
    /// Real seconds per "hour". Demo mode squeezes a whole day into two minutes.
    let hourLength: TimeInterval

    private var timer: Timer?
    private var dismissTask: Task<Void, Never>?
    /// Screen locked or user switched away: hold alerts until they're back.
    private var away = false
    private static let storeKey = "session.v1"

    init(settings: Settings, demo: Bool) {
        self.settings = settings
        self.demo = demo
        hourLength = demo ? 12 : 3600
        if !demo, let data = UserDefaults.standard.data(forKey: Self.storeKey) {
            session = try? JSONDecoder().decode(Session.self, from: data)
        }
    }

    func startTicking() {
        let t = Timer(timeInterval: demo ? 0.25 : 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    // MARK: - Derived state

    var end: Date? {
        session.map { $0.start.addingTimeInterval(Double($0.hours) * hourLength) }
    }

    var phase: Phase {
        guard let s = session, s.endedAt == nil, let end, now >= s.start else { return .idle }
        if now < end { return .running }
        if now < end.addingTimeInterval(4 * hourLength) { return .overtime }
        return .idle
    }

    var totalHours: Int { session?.hours ?? settings.dayHours }

    /// Time left in clock seconds, rounded up like a countdown.
    var remaining: TimeInterval {
        guard let end else { return 0 }
        return scaled(max(0, end.timeIntervalSince(now))).rounded(.up)
    }

    var overtime: TimeInterval {
        guard let end else { return 0 }
        return scaled(max(0, now.timeIntervalSince(end))).rounded(.down)
    }

    /// Fractional hours worked; drives the hour bar.
    var hoursElapsed: Double {
        switch phase {
        case .idle: return 0
        case .running: return Double(totalHours) - remaining / 3600
        case .overtime: return Double(totalHours)
        }
    }

    var hoursDone: Int { Int(hoursElapsed) }

    var fractionRemaining: Double {
        phase == .running ? remaining / (Double(totalHours) * 3600) : 0
    }

    var urgency: Urgency {
        switch phase {
        case .idle: return .calm
        case .overtime: return .over
        case .running:
            if remaining <= 3600 { return .critical }
            if fractionRemaining <= 0.5 { return .warning }
            return .calm
        }
    }

    /// Flips every second; pulses the countdown in the final hour.
    var pulse: Bool { Int(now.timeIntervalSince1970) % 2 == 0 }

    var nextCheckIn: Date? {
        guard phase == .running, let s = session else { return nil }
        let next = Double(Int(now.timeIntervalSince(s.start) / hourLength) + 1)
        return s.start.addingTimeInterval(next * hourLength)
    }

    var idleSummary: (title: String, detail: String) {
        let cal = Calendar.current
        if let s = session, cal.isDateInToday(s.start) {
            if let ended = s.endedAt {
                return ("Day ended at \(Fmt.clock(ended))", "\(Fmt.hm(scaled(ended.timeIntervalSince(s.start)))) worked today")
            }
            return ("Day complete", "\(s.hours) hours done today. Nice.")
        }
        if settings.startMode == .fixedTime, let start = todayFixedStart, now < start,
           !(settings.weekdaysOnly && cal.isDateInWeekend(now)) {
            return ("Starts at \(Fmt.clock(start))", "Your \(settings.dayHours)-hour day begins automatically")
        }
        return ("No work day running", settings.autoStartSummary)
    }

    private var todayFixedStart: Date? {
        Calendar.current.date(bySettingHour: settings.startMinutes / 60, minute: settings.startMinutes % 60, second: 0, of: now)
    }

    private func scaled(_ t: TimeInterval) -> TimeInterval { t * 3600 / hourLength }

    // MARK: - Actions

    func startNow() { begin(at: Date()) }

    func endDay() {
        guard var s = session else { return }
        s.endedAt = Date()
        session = s
        save()
        dismissAlert()
    }

    func setDayHours(_ hours: Int) {
        settings.dayHours = hours
        guard var s = session, s.endedAt == nil, phase != .idle else { return }
        s.hours = hours
        s.lastAlertedHour = min(s.lastAlertedHour, hours)
        session = s
        save()
    }

    func previewAlert() {
        if phase == .running, let s = session {
            let left = max(1, Int((remaining / 3600).rounded(.up)))
            present(hourlyAlert(left: left, total: s.hours), sound: "Glass")
        } else {
            present(IslandAlert(kind: .hourly, eyebrow: "PREVIEW · \(Fmt.clock(Date()).uppercased())",
                                headline: "7 HOURS LEFT", tagline: "Make this hour count."), sound: "Glass")
        }
    }

    func dismissAlert() {
        dismissTask?.cancel()
        alert = nil
    }

    // MARK: - System events

    func handleLogin() {
        now = Date()
        autoStart(onLogin: true)
        checkHourMarks()
    }

    func refreshNow() { tick() }

    func setAway(_ isAway: Bool) {
        away = isAway
        if !isAway { handleLogin() }
    }

    // MARK: - Engine

    private func tick() {
        now = Date()
        autoStart(onLogin: false)
        checkHourMarks()
    }

    private func autoStart(onLogin: Bool) {
        guard !demo, !away, phase == .idle else { return }
        let cal = Calendar.current
        if let s = session, cal.isDate(s.start, inSameDayAs: now) { return } // one day per day
        if settings.weekdaysOnly && cal.isDateInWeekend(now) { return }

        switch settings.startMode {
        case .manual:
            return
        case .fixedTime:
            guard let start = todayFixedStart else { return }
            let latest = start.addingTimeInterval(Double(settings.dayHours - 1) * hourLength)
            if now >= start && now < latest { begin(at: start) }
        case .atLogin:
            guard onLogin, (5..<16).contains(cal.component(.hour, from: now)) else { return }
            begin(at: now)
        }
    }

    /// Used by `--snapshot` to render the island in a given state without sounds.
    func debugState(hoursAgo: Double?, alert showAlert: Bool) {
        if let hoursAgo { begin(at: Date().addingTimeInterval(-hoursAgo * hourLength), announce: false) }
        if showAlert, let s = session {
            let left = max(1, Int((remaining / 3600).rounded(.up)))
            alert = hourlyAlert(left: left, total: s.hours)
        }
    }

    private func begin(at start: Date, announce: Bool = true) {
        let hours = settings.dayHours
        let mark = max(0, Int(Date().timeIntervalSince(start) / hourLength))
        session = Session(start: start, hours: hours, lastAlertedHour: min(mark, hours), endedAt: nil)
        save()
        now = Date()
        guard announce else { return }
        let full = remaining >= Double(hours) * 3600 - 60
        present(IslandAlert(kind: .started,
                            eyebrow: "DAY STARTED · ENDS \(Fmt.clock(end ?? now).uppercased())",
                            headline: full ? "\(hours) HOURS. GO." : "\(Fmt.hm(remaining).uppercased()) LEFT",
                            tagline: "Pick the one thing that matters most today."),
                sound: "Hero")
    }

    private func checkHourMarks() {
        guard !away, var s = session, s.endedAt == nil, phase != .idle else { return }
        let mark = min(s.hours, Int(now.timeIntervalSince(s.start) / hourLength))
        guard mark > s.lastAlertedHour else { return }
        s.lastAlertedHour = mark
        session = s
        save()
        let left = s.hours - mark
        if left == 0 {
            present(IslandAlert(kind: .finished, eyebrow: Fmt.clock(now).uppercased(),
                                headline: "\(s.hours) HOURS DONE",
                                tagline: "Wrap up, jot tomorrow's first task, log off."),
                    sound: "Hero")
        } else {
            present(hourlyAlert(left: left, total: s.hours), sound: "Glass")
        }
    }

    private func hourlyAlert(left: Int, total: Int) -> IslandAlert {
        IslandAlert(kind: .hourly,
                    eyebrow: "\(Fmt.clock(now).uppercased()) · \(total - left) OF \(total) DONE",
                    headline: left == 1 ? "FINAL HOUR" : "\(left) HOURS LEFT",
                    tagline: Self.tagline(left: left, total: total))
    }

    private static func tagline(left: Int, total: Int) -> String {
        switch left {
        case 1: return "Last hour. Ship something."
        case 2: return "Two left. Finish things, don't start them."
        case 3: return "Three left. Cut the noise."
        default:
            if (total - left) * 2 == total { return "Halfway. What's shipped so far?" }
            let lines = ["Make this hour count.", "Stay on the hard thing.",
                         "Close one loop before the next alert.", "Notifications can wait. This can't.",
                         "Momentum beats motivation.", "One task. Full attention."]
            return lines[left % lines.count]
        }
    }

    private func present(_ newAlert: IslandAlert, sound: String) {
        alert = newAlert
        if settings.soundOn { NSSound(named: NSSound.Name(sound))?.play() }
        dismissTask?.cancel()
        let visible: Duration = demo ? .seconds(5) : .seconds(9)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: visible)
            guard !Task.isCancelled else { return }
            self?.alert = nil
        }
    }

    private func save() {
        guard !demo else { return }
        if let session, let data = try? JSONEncoder().encode(session) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.storeKey)
        }
    }
}
