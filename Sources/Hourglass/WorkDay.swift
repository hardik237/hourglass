import AppKit
import AVFoundation
import Combine

enum Phase { case idle, running, overtime }
enum Urgency { case calm, warning, critical, over }
enum AlertTint { case urgency, calm, info, rest, warning }

enum AlertInput: Equatable {
    case none, oneThing, checkIn(hour: Int), shipped, windDown

    var needsTyping: Bool {
        switch self {
        case .oneThing, .checkIn, .windDown: return true
        case .none, .shipped: return false
        }
    }
}

struct IslandAlert: Identifiable, Equatable {
    enum Style { case full, banner }
    let id = UUID()
    var style: Style = .full
    var tint: AlertTint = .urgency
    var symbol: String?
    var eyebrow = ""
    var headline: String
    var tagline = ""
    var input: AlertInput = .none
    var sound: String? = "Glass"
    var spoken: String?
    var haptic = false
    /// Put the cursor in the text field straight away (only for prompts you asked for).
    var autoFocus = false
}

/// The timer engine. Everything is derived from the day's start time plus its pauses.
@MainActor
final class WorkDay: ObservableObject {
    @Published private(set) var now = Date()
    @Published private(set) var record: DayRecord?
    @Published private(set) var alert: IslandAlert?
    @Published var draft = ""
    @Published var inputFocused = false
    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var idle = false

    let settings: Settings
    let store: DayStore
    let demo: Bool
    /// Real seconds per "hour". Demo mode squeezes a whole day into two minutes.
    let hourLength: TimeInterval
    let calendar = CalendarService()

    var onDayFinished: (() -> Void)?
    var openPlanner: (() -> Void)?

    private var timer: Timer?
    private var dismissTask: Task<Void, Never>?
    private var queued: IslandAlert?
    private var away = false
    private var lastTick = Date()
    private var lastFlush = Date()
    private var pendingActivity: [String: [String: Double]] = [:]
    private var pendingIdle: [String: Double] = [:]
    private var lastApp: String?
    private var distractedSince: Date?
    private var lastNudge: [String: Date] = [:]
    private var nudgeBase = Date()
    private var sprintMark = -1
    private var headsUpSent: Set<String> = []
    private var lastCalendarRefresh = Date.distantPast
    private let speech = AVSpeechSynthesizer()
    private static let currentKey = "currentDay"

    init(settings: Settings, demo: Bool) {
        self.settings = settings
        self.demo = demo
        hourLength = demo ? 12 : 3600
        store = DayStore(persistent: !demo)
        if !demo {
            migrateLegacySession()
            if let key = UserDefaults.standard.string(forKey: Self.currentKey) { record = store.load(key) }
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

    // MARK: - Time helpers

    /// Real seconds for a setting expressed in minutes (compressed in demo mode).
    func dur(_ minutes: Int) -> TimeInterval { Double(minutes) * 60 * hourLength / 3600 }
    /// Real seconds -> clock seconds for display.
    private func scaled(_ t: TimeInterval) -> TimeInterval { t * 3600 / hourLength }
    private var todayKey: String { DayStore.key(now) }

    // MARK: - Derived state

    var start: Date? { record?.start }

    var isPaused: Bool {
        guard let r = record, r.endedAt == nil, let last = r.pauses.last else { return false }
        return last.end == nil
    }

    private var excludedPause: TimeInterval {
        settings.pauseExtendsDay ? (record?.paused(until: now) ?? 0) : 0
    }

    /// Real seconds worked so far (pauses excluded when they extend the day).
    var worked: TimeInterval {
        guard let start else { return 0 }
        return max(0, now.timeIntervalSince(start) - excludedPause)
    }

    var end: Date? {
        guard let r = record, let start = r.start else { return nil }
        return start.addingTimeInterval(Double(r.hours) * hourLength + excludedPause)
    }

    var phase: Phase {
        guard let r = record, let start = r.start, r.endedAt == nil, let end, now >= start else { return .idle }
        if now < end { return .running }
        if now < end.addingTimeInterval(4 * hourLength) { return .overtime }
        return .idle
    }

    var totalHours: Int { record?.start != nil ? (record?.hours ?? settings.dayHours) : settings.dayHours }

    /// Time left in clock seconds, rounded up like a countdown.
    var remaining: TimeInterval {
        guard let end else { return 0 }
        return scaled(max(0, end.timeIntervalSince(now))).rounded(.up)
    }

    var overtime: TimeInterval {
        guard let end else { return 0 }
        return scaled(max(0, now.timeIntervalSince(end))).rounded(.down)
    }

    var hoursElapsed: Double {
        switch phase {
        case .idle: return 0
        case .running: return min(Double(totalHours), scaled(worked) / 3600)
        case .overtime: return Double(totalHours)
        }
    }

    var hoursDone: Int { Int(hoursElapsed) }

    /// 0-based hour of the day currently in progress.
    var currentHourIndex: Int { min(max(0, Int(worked / hourLength)), max(0, totalHours - 1)) }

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
        guard phase == .running, let start else { return nil }
        return start.addingTimeInterval(Double(currentHourIndex + 1) * hourLength + excludedPause)
    }

    var pauseElapsed: TimeInterval {
        guard isPaused, let p = record?.pauses.last else { return 0 }
        return scaled(now.timeIntervalSince(p.start))
    }

    var pauseResumesAt: Date? {
        guard isPaused, let p = record?.pauses.last else { return nil }
        return p.start.addingTimeInterval(dur(settings.pauseCapMinutes))
    }

    /// Current sprint: whether it's a break and the clock seconds left in it.
    var sprint: (onBreak: Bool, left: TimeInterval)? {
        guard settings.sprints, phase == .running, !isPaused else { return nil }
        let work = dur(settings.sprintWorkMinutes), rest = dur(settings.sprintBreakMinutes)
        guard work > 0 else { return nil }
        let pos = worked.truncatingRemainder(dividingBy: work + rest)
        return pos < work ? (false, scaled(work - pos)) : (true, scaled(work + rest - pos))
    }

    var onSprintBreak: Bool { sprint?.onBreak == true }

    var oneThingText: String? {
        guard settings.oneThing, let text = record?.oneThing, !text.isEmpty else { return nil }
        return text
    }

    // Meetings

    var currentMeeting: Meeting? {
        settings.calendarAware ? meetings.first { $0.start <= now && now < $0.end } : nil
    }

    var nextMeeting: Meeting? {
        settings.calendarAware ? meetings.filter { $0.start > now }.min { $0.start < $1.start } : nil
    }

    /// Meeting spans in hours-since-start, for the hour bar.
    var meetingMarks: [ClosedRange<Double>] {
        guard settings.calendarAware, let start else { return [] }
        let total = Double(totalHours)
        return meetings.compactMap { m in
            let lo = max(0, scaled(m.start.timeIntervalSince(start)) / 3600)
            let hi = min(total, scaled(m.end.timeIntervalSince(start)) / 3600)
            return lo < hi ? lo...hi : nil
        }
    }

    /// Time left today that isn't already booked by meetings.
    var focusLeft: TimeInterval {
        guard let end else { return 0 }
        let booked = meetings.reduce(0.0) { sum, m in
            sum + max(0, min(m.end, end).timeIntervalSince(max(m.start, now)))
        }
        return max(0, remaining - scaled(booked))
    }

    // Activity

    func activity(forHour h: Int) -> [String: Double] {
        let key = String(h)
        var merged = record?.activity[key] ?? [:]
        for (app, secs) in pendingActivity[key] ?? [:] { merged[app, default: 0] += secs }
        return merged
    }

    func topApps(hour h: Int, limit: Int = 2) -> String? {
        let top = activity(forHour: h).sorted { $0.value > $1.value }.prefix(limit).filter { $0.value >= 60 }
        guard !top.isEmpty else { return nil }
        return top.map { "\($0.key) \(Fmt.hm($0.value))" }.joined(separator: ", ")
    }

    /// Clock seconds actually at the keyboard today.
    var activeToday: TimeInterval {
        let idleTotal = (record?.idleSeconds ?? 0) + pendingIdle.values.reduce(0, +)
        return max(0, scaled(worked) - idleTotal)
    }

    // Plan

    func planItem(at index: Int) -> String? {
        guard settings.hourPlan, let plan = record?.plan, index >= 0, index < plan.count else { return nil }
        let text = plan[index].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    var planNow: String? {
        guard phase == .running else { return nil }
        for i in stride(from: currentHourIndex, through: 0, by: -1) {
            if let item = planItem(at: i) { return item }
        }
        return nil
    }

    var planNext: (time: Date, text: String)? {
        guard phase == .running, currentHourIndex + 1 < totalHours else { return nil }
        let current = planNow
        for i in (currentHourIndex + 1)..<totalHours {
            if let item = planItem(at: i), item != current { return (hourStart(i), item) }
        }
        return nil
    }

    /// Clock time an hour of the day begins (planned start if the day hasn't started).
    func hourStart(_ index: Int) -> Date {
        if let start { return start.addingTimeInterval(Double(index) * hourLength + excludedPause) }
        let base = todayFixedStart ?? now
        return base.addingTimeInterval(Double(index) * 3600)
    }

    func planDraft() -> [String] {
        var items = (record?.day == todayKey ? record?.plan : nil) ?? []
        let count = totalHours
        if items.count < count { items += Array(repeating: "", count: count - items.count) }
        return Array(items.prefix(count))
    }

    /// One line of context for the expanded island.
    var statusLine: String {
        var parts: [String] = []
        if let m = currentMeeting {
            parts.append("In \(Fmt.truncate(m.title, 22)) until \(Fmt.clock(m.end))")
        } else if let m = nextMeeting, m.start < (end ?? now) {
            let mins = Int(m.start.timeIntervalSince(now) / 60)
            parts.append(mins < 60 ? "\(Fmt.truncate(m.title, 22)) in \(mins)m" : "\(Fmt.truncate(m.title, 22)) at \(Fmt.clock(m.start))")
        }
        if settings.idleDetection, phase != .idle { parts.append("Active \(Fmt.hm(activeToday))") }
        if settings.calendarAware, phase == .running, !meetings.isEmpty { parts.append("Focus left \(Fmt.hm(focusLeft))") }
        return parts.joined(separator: " · ")
    }

    var idleSummary: (title: String, detail: String) {
        let cal = Calendar.current
        if let r = record, let start = r.start, cal.isDateInToday(start) {
            if let ended = r.endedAt {
                return ("Day ended at \(Fmt.clock(ended))", "\(Fmt.hm(scaled(r.workedSeconds(now: now, hourLength: hourLength)))) worked today")
            }
            return ("Day complete", "\(r.hours) hours done today. Nice.")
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

    var streak: Int {
        HistoryStats(records: store.all(), weekdaysOnly: settings.weekdaysOnly, now: now).currentStreak
    }

    // MARK: - Actions

    func startNow() { begin(at: Date(), forceAlert: true) }

    func endDay() {
        guard var r = record, r.start != nil else { return }
        flush()
        r = record ?? r
        r.endedAt = Date()
        if phase == .overtime { r.completed = true }
        setRecord(r)
        dismissAlert()
        if r.completed { onDayFinished?() }
    }

    func pause() {
        guard settings.pauseEnabled, phase == .running, !isPaused, var r = record else { return }
        r.pauses.append(PauseInterval(start: Date()))
        setRecord(r)
    }

    func resume() {
        guard isPaused, var r = record, !r.pauses.isEmpty else { return }
        r.pauses[r.pauses.count - 1].end = Date()
        setRecord(r)
        now = Date()
    }

    func togglePause() { isPaused ? resume() : pause() }

    func setDayHours(_ hours: Int) {
        settings.dayHours = hours
        guard var r = record, r.start != nil, r.endedAt == nil, phase != .idle else { return }
        r.hours = hours
        r.lastAlertedHour = min(r.lastAlertedHour, hours)
        setRecord(r)
    }

    func setOneThing(_ text: String) {
        var r = ensureTodayRecord()
        r.oneThing = text
        setRecord(r)
    }

    func setPlan(_ items: [String]) {
        var r = ensureTodayRecord()
        r.plan = items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        setRecord(r)
    }

    func addCheckIn(hour: Int, text: String) {
        guard var r = record else { return }
        r.checkIns.removeAll { $0.hour == hour }
        r.checkIns.append(CheckIn(hour: hour, text: text, at: Date()))
        setRecord(r)
    }

    func answerShipped(_ shipped: Bool) {
        if var r = record {
            r.shipped = shipped
            setRecord(r)
        }
        dismissAlert()
    }

    func toggleWindDownItem(_ item: String) {
        guard var r = record else { return }
        if r.windDownDone.contains(item) { r.windDownDone.removeAll { $0 == item } } else { r.windDownDone.append(item) }
        setRecord(r)
    }

    func saveRecap(_ text: String) {
        guard var r = record else { return }
        r.recap = text
        setRecord(r)
    }

    func promptOneThing() {
        present(IslandAlert(tint: .calm, eyebrow: "TODAY", headline: "THE ONE THING",
                            tagline: "If you only get one thing done today, what is it?",
                            input: .oneThing, sound: nil, autoFocus: true), force: true)
    }

    func promptCheckIn() {
        guard phase != .idle else { return }
        let hour = currentHourIndex + 1
        present(IslandAlert(tint: .calm, eyebrow: "CHECK-IN · HOUR \(hour)", headline: "WHAT'S DONE?",
                            tagline: settings.appActivity ? (topApps(hour: currentHourIndex).map { "This hour: \($0)" } ?? "") : "",
                            input: .checkIn(hour: hour), sound: nil, autoFocus: true), force: true)
    }

    func previewAlert() {
        if phase == .running {
            present(hourlyAlert(mark: max(1, currentHourIndex), total: totalHours), force: true)
        } else {
            present(IslandAlert(eyebrow: "PREVIEW · \(Fmt.clock(Date()).uppercased())",
                                headline: "7 HOURS LEFT", tagline: "Make this hour count.",
                                spoken: "7 hours left.", haptic: true), force: true)
        }
    }

    func submitAlert() {
        guard let a = alert else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        switch a.input {
        case .oneThing:
            if !text.isEmpty { setOneThing(text) }
        case .checkIn(let hour):
            if !text.isEmpty { addCheckIn(hour: hour, text: text) }
        case .windDown:
            if var r = record {
                r.tomorrowFirstTask = text.isEmpty ? nil : text
                setRecord(r)
            }
        case .shipped, .none:
            break
        }
        dismissAlert()
    }

    func dismissAlert() {
        dismissTask?.cancel()
        closeAlert()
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

    func refreshCalendar() {
        lastCalendarRefresh = Date()
        let list = settings.calendarAware ? calendar.todaysMeetings(now: now) : []
        if list != meetings { meetings = list }
    }

    /// Merge buffered activity into the record and write it to disk.
    func flush() {
        lastFlush = Date()
        guard var r = record else {
            pendingActivity = [:]
            pendingIdle = [:]
            return
        }
        for (hour, apps) in pendingActivity {
            for (app, secs) in apps { r.activity[hour, default: [:]][app, default: 0] += secs }
        }
        for (hour, secs) in pendingIdle { r.idle[hour, default: 0] += secs }
        pendingActivity = [:]
        pendingIdle = [:]
        if settings.calendarAware, r.start != nil { r.meetings = meetings.filter { DayStore.key($0.start) == r.day } }
        setRecord(r)
    }

    // MARK: - Engine

    private func tick() {
        let t = Date()
        let dt = min(max(0, t.timeIntervalSince(lastTick)), 5)
        lastTick = t
        now = t

        autoStart(onLogin: false)
        trackActivity(dt)
        checkPauseCap()
        checkHourMarks()
        checkWindDown()
        checkSprints()
        checkMeetings()
        checkNudges()
        checkDistraction()
        flushQueue()
        if t.timeIntervalSince(lastFlush) > 60 { flush() }
    }

    private func autoStart(onLogin: Bool) {
        guard !demo, !away, phase == .idle else { return }
        let cal = Calendar.current
        if let r = record, r.start != nil, r.day == todayKey { return } // one day per day
        if settings.weekdaysOnly && cal.isDateInWeekend(now) { return }

        switch settings.startMode {
        case .manual:
            return
        case .fixedTime:
            guard let start = todayFixedStart else { return }
            let latest = start.addingTimeInterval(Double(settings.dayHours - 1) * hourLength)
            if now >= start && now < latest { begin(at: start, forceAlert: false) }
        case .atLogin:
            guard onLogin, (5..<16).contains(cal.component(.hour, from: now)) else { return }
            begin(at: now, forceAlert: false)
        }
    }

    private func ensureTodayRecord() -> DayRecord {
        if let r = record, r.day == todayKey || phase != .idle { return r }
        flush()
        let r = store.load(todayKey) ?? DayRecord(day: todayKey, hours: settings.dayHours)
        setRecord(r)
        return r
    }

    private func begin(at start: Date, forceAlert: Bool, announce: Bool = true) {
        flush()
        let key = DayStore.key(start)
        var r = (record?.day == key ? record : store.load(key)) ?? DayRecord(day: key, hours: settings.dayHours)
        r.start = start
        r.hours = settings.dayHours
        r.endedAt = nil
        r.completed = false
        r.pauses = []
        r.windDownShown = false
        r.lastAlertedHour = min(max(0, Int(Date().timeIntervalSince(start) / hourLength)), r.hours)
        setRecord(r)

        sprintMark = -1
        nudgeBase = Date()
        lastNudge = [:]
        headsUpSent = []
        distractedSince = nil
        now = Date()
        refreshCalendar()
        guard announce else { return }
        present(startAlert(), force: forceAlert)
    }

    private func setRecord(_ r: DayRecord) {
        record = r
        if !demo {
            store.save(r)
            UserDefaults.standard.set(r.day, forKey: Self.currentKey)
        }
    }

    private func trackActivity(_ dt: TimeInterval) {
        guard phase == .running, !isPaused, settings.appActivity || settings.idleDetection else {
            if idle { idle = false }
            return
        }
        let hour = String(currentHourIndex)
        var isIdleNow = away
        if settings.idleDetection && !away {
            let threshold = Double(settings.idleMinutes) * 60
            if SystemIdle.seconds >= threshold {
                if !idle {
                    // Reclassify the quiet stretch before we noticed as idle.
                    pendingIdle[hour, default: 0] += threshold
                    if let app = lastApp, let secs = pendingActivity[hour]?[app] {
                        pendingActivity[hour]?[app] = max(0, secs - threshold)
                    }
                }
                isIdleNow = true
            }
        }
        if idle != isIdleNow { idle = isIdleNow }
        if isIdleNow {
            if settings.idleDetection { pendingIdle[hour, default: 0] += dt }
            return
        }
        if settings.appActivity, let app = NSWorkspace.shared.frontmostApplication?.localizedName {
            pendingActivity[hour, default: [:]][app, default: 0] += dt
            lastApp = app
        }
    }

    private func checkPauseCap() {
        guard isPaused, let resumeAt = pauseResumesAt, now >= resumeAt else { return }
        resume()
        banner(symbol: "play.circle.fill", tint: .info, headline: "Break's over",
               tagline: "\(settings.pauseCapMinutes) min is up. Back to it.", sound: "Hero")
    }

    private func checkHourMarks() {
        guard var r = record, r.start != nil, r.endedAt == nil, phase != .idle else { return }
        let mark = min(r.hours, Int(worked / hourLength))
        guard mark > r.lastAlertedHour else { return }
        flush()
        r = record ?? r
        r.lastAlertedHour = mark
        let left = r.hours - mark
        if left == 0 { r.completed = true }
        setRecord(r)
        if left == 0 {
            present(finishedAlert())
            onDayFinished?()
        } else {
            present(hourlyAlert(mark: mark, total: r.hours))
        }
    }

    private func checkWindDown() {
        guard settings.windDown, phase == .running, var r = record, !r.windDownShown,
              remaining > 0, remaining <= Double(settings.windDownMinutes) * 60 else { return }
        r.windDownShown = true
        setRecord(r)
        present(windDownAlert())
    }

    private func checkSprints() {
        guard let sprint else { return }
        let work = dur(settings.sprintWorkMinutes), rest = dur(settings.sprintBreakMinutes)
        let mark = Int(worked / (work + rest)) * 2 + (sprint.onBreak ? 1 : 0)
        defer { sprintMark = mark }
        guard sprintMark >= 0, mark > sprintMark else { return }
        if alert?.style == .full { return } // an hourly alert just covered it
        if sprint.onBreak {
            banner(symbol: "cup.and.saucer.fill", tint: .rest, headline: "Sprint done",
                   tagline: "\(settings.sprintBreakMinutes) min break. Step away from the screen.")
        } else {
            banner(symbol: "bolt.fill", tint: .calm, headline: "Break over",
                   tagline: "Next sprint: \(settings.sprintWorkMinutes) min. Go.")
        }
    }

    private func checkMeetings() {
        guard settings.calendarAware else {
            if !meetings.isEmpty { meetings = [] }
            return
        }
        if now.timeIntervalSince(lastCalendarRefresh) > 300 { refreshCalendar() }
        guard settings.meetingHeadsUp, phase == .running, let next = nextMeeting,
              !headsUpSent.contains(next.id),
              next.start.timeIntervalSince(now) <= Double(settings.meetingHeadsUpMinutes) * 60 else { return }
        let mins = max(1, Int((next.start.timeIntervalSince(now) / 60).rounded(.up)))
        if banner(symbol: "calendar", tint: .info, headline: "\(Fmt.truncate(next.title, 28)) in \(mins) min",
                  tagline: "Wrap up your current thought.", sound: "Ping", ignoreMeetings: true) {
            headsUpSent.insert(next.id)
        }
    }

    private func checkNudges() {
        guard settings.breakNudges, phase == .running, !isPaused, !idle, currentMeeting == nil,
              !onSprintBreak, alert == nil, let start else { return }
        let kinds: [(key: String, on: Bool, minutes: Int, symbol: String, headline: String, tagline: String)] = [
            ("eyes", settings.nudgeEyes, settings.nudgeEyesMinutes, "eye", "Eye break", "Look at something 20 feet away for 20 seconds."),
            ("stand", settings.nudgeStand, settings.nudgeStandMinutes, "figure.stand", "Stand up", "Stretch for a minute."),
            ("water", settings.nudgeWater, settings.nudgeWaterMinutes, "drop.fill", "Water", "Have a glass of water."),
        ]
        for k in kinds where k.on && k.minutes > 0 {
            let last = lastNudge[k.key] ?? max(start, nudgeBase)
            if now.timeIntervalSince(last) >= dur(k.minutes) {
                if banner(symbol: k.symbol, tint: .rest, headline: k.headline, tagline: k.tagline, sound: "Tink") {
                    lastNudge[k.key] = now
                }
                return
            }
        }
    }

    private func checkDistraction() {
        guard settings.distractionNudges, phase == .running, !isPaused, !idle, currentMeeting == nil, !onSprintBreak,
              let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              settings.distractingApps.contains(id) else {
            distractedSince = nil
            return
        }
        guard let since = distractedSince else {
            distractedSince = now
            return
        }
        guard now.timeIntervalSince(since) >= dur(settings.distractionMinutes) else { return }
        let back = oneThingText.map { "Back to: \(Fmt.truncate($0, 40))" } ?? "Back to the work that matters."
        if banner(symbol: "exclamationmark.triangle.fill", tint: .warning,
                  headline: "\(settings.distractionMinutes) min in \(app.localizedName ?? "that app")",
                  tagline: back, sound: "Funk") {
            distractedSince = now
        }
    }

    // MARK: - Alerts

    private var blocked: Bool {
        away || isPaused || (settings.calendarAware && settings.holdAlertsInMeetings && currentMeeting != nil)
    }

    private func startAlert() -> IslandAlert {
        let hours = totalHours
        let full = remaining >= Double(hours) * 3600 - 60
        var eyebrow = "DAY STARTED · ENDS \(Fmt.clock(end ?? now).uppercased())"
        if settings.history, !demo {
            let streak = self.streak
            if streak > 0 { eyebrow += " · \(streak)-DAY STREAK" }
        }
        return IslandAlert(tint: .calm, eyebrow: eyebrow,
                           headline: full ? "\(hours) HOURS. GO." : "\(Fmt.hm(remaining).uppercased()) LEFT",
                           tagline: "Pick the one thing that matters most today.",
                           input: settings.oneThing ? .oneThing : .none, sound: "Hero",
                           spoken: full ? "\(hours) hours. Go." : "\(Fmt.spoken(remaining)) left.", haptic: true)
    }

    func hourlyAlert(mark: Int, total: Int) -> IslandAlert {
        let left = total - mark
        var context: [String] = []
        if settings.appActivity, let top = topApps(hour: mark - 1) { context.append("Last hour: \(top)") }
        if let next = planItem(at: mark) { context.append("Next up: \(next)") }
        return IslandAlert(eyebrow: "\(Fmt.clock(now).uppercased()) · \(mark) OF \(total) DONE",
                           headline: left == 1 ? "FINAL HOUR" : "\(left) HOURS LEFT",
                           tagline: context.isEmpty ? Self.tagline(left: left, total: total) : context.joined(separator: "  ·  "),
                           input: settings.checkIns ? .checkIn(hour: mark) : .none,
                           spoken: left == 1 ? "Final hour." : "\(left) hours left.", haptic: true)
    }

    private func finishedAlert() -> IslandAlert {
        let askShipped = settings.oneThing && oneThingText != nil
        return IslandAlert(tint: .calm, eyebrow: Fmt.clock(now).uppercased(), headline: "\(totalHours) HOURS DONE",
                           tagline: askShipped ? "Did you ship: \(oneThingText ?? "")?" : "Wrap up, jot tomorrow's first task, log off.",
                           input: askShipped ? .shipped : .none, sound: "Hero",
                           spoken: "\(totalHours) hours done. Time to wrap up.", haptic: true)
    }

    func windDownAlert() -> IslandAlert {
        IslandAlert(tint: .warning, eyebrow: "\(settings.windDownMinutes) MIN LEFT", headline: "WIND DOWN",
                    input: .windDown, sound: "Submarine",
                    spoken: "\(settings.windDownMinutes) minutes left. Time to wind down.", haptic: true)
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

    @discardableResult
    private func banner(symbol: String, tint: AlertTint, headline: String, tagline: String,
                        sound: String = "Tink", ignoreMeetings: Bool = false) -> Bool {
        guard !away, alert == nil else { return false }
        if !ignoreMeetings, blocked { return false }
        present(IslandAlert(style: .banner, tint: tint, symbol: symbol, headline: headline, tagline: tagline, sound: sound),
                force: true)
        return true
    }

    private func present(_ a: IslandAlert, force: Bool = false) {
        if a.style == .full, !force, blocked {
            queued = a
            return
        }
        if a.style == .full, !force, inputFocused {
            queued = a // don't yank a text field out from under someone typing
            return
        }
        flush()
        alert = a
        draft = prefill(for: a.input)
        inputFocused = false
        if settings.soundOn, let sound = a.sound { NSSound(named: NSSound.Name(sound))?.play() }
        if settings.haptics, a.haptic { Haptics.tap() }
        if settings.spokenAlerts, let text = a.spoken {
            speech.stopSpeaking(at: .immediate)
            speech.speak(AVSpeechUtterance(string: text))
        }
        scheduleDismiss(a)
    }

    private func prefill(for input: AlertInput) -> String {
        switch input {
        case .oneThing:
            if let one = record?.oneThing, record?.day == todayKey { return one }
            return store.latest(before: todayKey)?.tomorrowFirstTask ?? ""
        case .checkIn(let hour):
            return record?.checkIns.first { $0.hour == hour }?.text ?? ""
        case .windDown:
            return record?.tomorrowFirstTask ?? ""
        case .none, .shipped:
            return ""
        }
    }

    private func scheduleDismiss(_ a: IslandAlert) {
        dismissTask?.cancel()
        let base: Double = a.style == .banner ? 6 : (a.input == .none ? 9 : 45)
        let wait = demo ? min(base, 6) : base
        let id = a.id
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            // Stay open while someone is typing in it.
            while !Task.isCancelled, let self, self.alert?.id == id, self.inputFocused {
                try? await Task.sleep(for: .seconds(2))
            }
            guard !Task.isCancelled, let self, self.alert?.id == id else { return }
            self.closeAlert()
        }
    }

    private func closeAlert() {
        alert = nil
        draft = ""
        inputFocused = false
    }

    private func flushQueue() {
        guard let q = queued, !blocked, alert == nil || alert?.style == .banner else { return }
        queued = nil
        present(q, force: true)
    }

    // MARK: - Migration & snapshots

    private func migrateLegacySession() {
        struct Legacy: Codable { var start: Date; var hours: Int; var lastAlertedHour: Int; var endedAt: Date? }
        let key = "session.v1"
        guard let data = UserDefaults.standard.data(forKey: key),
              let old = try? JSONDecoder().decode(Legacy.self, from: data) else { return }
        let day = DayStore.key(old.start)
        if store.load(day) == nil {
            var r = DayRecord(day: day, hours: old.hours)
            r.start = old.start
            r.lastAlertedHour = old.lastAlertedHour
            r.endedAt = old.endedAt
            r.completed = old.lastAlertedHour >= old.hours
            store.save(r)
            UserDefaults.standard.set(day, forKey: Self.currentKey)
        }
        UserDefaults.standard.removeObject(forKey: key)
    }

    /// Used by `--snapshot` to put the engine into a given state without sounds.
    func debugState(hoursAgo: Double?, configure: (inout DayRecord) -> Void = { _ in },
                    meetings: [Meeting] = [], pausedFor: Double? = nil, alert debugAlert: IslandAlert? = nil) {
        if let hoursAgo { begin(at: Date().addingTimeInterval(-hoursAgo * hourLength), forceAlert: false, announce: false) }
        if var r = record {
            configure(&r)
            if let pausedFor { r.pauses = [PauseInterval(start: Date().addingTimeInterval(-pausedFor * hourLength))] }
            setRecord(r)
        }
        self.meetings = meetings
        now = Date()
        if let debugAlert {
            alert = debugAlert
            draft = prefill(for: debugAlert.input)
        }
    }
}
