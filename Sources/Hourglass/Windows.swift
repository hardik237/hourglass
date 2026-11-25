import AppKit
import ServiceManagement
import SwiftUI

/// Opens and reuses the app's regular windows (Settings, Planner, History, Recap).
@MainActor
final class WindowPresenter {
    private var windows: [String: NSWindow] = [:]
    let settings: Settings
    let day: WorkDay
    let recap: RecapService

    init(settings: Settings, day: WorkDay, recap: RecapService) {
        self.settings = settings
        self.day = day
        self.recap = recap
    }

    func showSettings() {
        show("settings", title: "Hourglass Settings", size: CGSize(width: 600, height: 560)) {
            SettingsView(settings: settings, day: day, recap: recap, presenter: self)
        }
    }

    func showPlanner() {
        let model = PlannerModel(items: day.planDraft())
        show("planner", title: "Plan Today", size: CGSize(width: 440, height: 560)) {
            PlannerView(day: day, model: model) { [weak self] in self?.close("planner") }
        }
    }

    func showHistory() {
        day.flush()
        show("history", title: "History", size: CGSize(width: 640, height: 640)) {
            HistoryView(records: day.store.all(), settings: settings)
        }
    }

    func showRecap(activate: Bool = true) {
        show("recap", title: "Today's Recap", size: CGSize(width: 560, height: 620), activate: activate) {
            RecapView(recap: recap, day: day, presenter: self)
        }
    }

    func close(_ id: String) { windows[id]?.close() }

    private func show<V: View>(_ id: String, title: String, size: CGSize, activate: Bool = true,
                               @ViewBuilder content: () -> V) {
        let window: NSWindow
        if let existing = windows[id] {
            window = existing
        } else {
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
            window.title = title
            window.isReleasedWhenClosed = false
            window.center()
            windows[id] = window
        }
        window.contentView = NSHostingView(rootView: content())
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }
}

// MARK: - Settings

struct FeatureToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MinutesStepper: View {
    let label: String
    @Binding var value: Int
    var range: ClosedRange<Int> = 1...240
    var step = 5

    var body: some View {
        Stepper("\(label): \(value) min", value: $value, in: range, step: step)
    }
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    let day: WorkDay
    @ObservedObject var recap: RecapService
    let presenter: WindowPresenter

    var body: some View {
        TabView {
            GeneralSettings(settings: settings).tabItem { Label("General", systemImage: "gearshape") }
            FocusSettings(settings: settings, presenter: presenter).tabItem { Label("Focus", systemImage: "scope") }
            AwarenessSettings(settings: settings, day: day).tabItem { Label("Awareness", systemImage: "eye") }
            UrgencySettings(settings: settings).tabItem { Label("Urgency", systemImage: "flame") }
            StructureSettings(settings: settings).tabItem { Label("Structure", systemImage: "rectangle.split.3x1") }
            RecapSettings(settings: settings, recap: recap, presenter: presenter).tabItem { Label("Recap", systemImage: "sparkles") }
        }
        .padding(12)
        .frame(minWidth: 560, minHeight: 520)
    }
}

// The Command Line Tools ship without SwiftUI's macro plugin, so these views keep
// their state in observable objects instead of @State.

struct GeneralSettings: View {
    @ObservedObject var settings: Settings

    private var startTime: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: settings.startMinutes / 60, minute: settings.startMinutes % 60, second: 0, of: Date()) ?? Date() },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                settings.startMinutes = (c.hour ?? 10) * 60 + (c.minute ?? 0)
            })
    }

    var body: some View {
        Form {
            Section("Work day") {
                Picker("Auto-start", selection: $settings.startMode) {
                    Text("At a fixed time").tag(StartMode.fixedTime)
                    Text("When I log in or unlock").tag(StartMode.atLogin)
                    Text("Off (start manually)").tag(StartMode.manual)
                }
                if settings.startMode == .fixedTime {
                    DatePicker("Start time", selection: startTime, displayedComponents: .hourAndMinute)
                }
                Toggle("Weekdays only", isOn: $settings.weekdaysOnly)
                Stepper("Day length: \(settings.dayHours) hours", value: $settings.dayHours, in: 1...16)
            }
            Section("Display") {
                FeatureToggle(title: "Island around the notch while running",
                              detail: "Ring and time left beside the notch. Hover the notch to open it.",
                              isOn: $settings.showWings)
                Toggle("Show on all displays", isOn: Binding(
                    get: { settings.islandScreens == .all },
                    set: { settings.islandScreens = $0 ? .all : .builtIn }))
                Toggle("Countdown in menu bar", isOn: $settings.showMenuBarCountdown)
                Toggle("Sounds", isOn: $settings.soundOn)
                Toggle("Launch at login", isOn: Binding(
                    get: { SMAppService.mainApp.status == .enabled },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {}
                        settings.objectWillChange.send()
                    }))
            }
        }
        .formStyle(.grouped)
    }
}

struct FocusSettings: View {
    @ObservedObject var settings: Settings
    let presenter: WindowPresenter

    var body: some View {
        Form {
            Section("1 · Accountability") {
                FeatureToggle(title: "Hourly check-ins",
                              detail: "Each hourly alert asks what you got done. Notes go into your day log and the recap.",
                              isOn: $settings.checkIns)
                FeatureToggle(title: "The One Thing",
                              detail: "Set one goal when the day starts. It stays in the island, and the last alert asks if you shipped it.",
                              isOn: $settings.oneThing)
                FeatureToggle(title: "Hour plan",
                              detail: "Sketch what each hour is for. The island shows what's now and what's next.",
                              isOn: $settings.hourPlan)
                if settings.hourPlan {
                    Button("Plan today…") { presenter.showPlanner() }
                }
                FeatureToggle(title: "Streaks & history",
                              detail: "Calendar heatmap, streaks, average start time. Your streak shows when the day starts.",
                              isOn: $settings.history)
                if settings.history {
                    Button("Open history…") { presenter.showHistory() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct AwarenessSettings: View {
    @ObservedObject var settings: Settings
    let day: WorkDay

    private var candidateApps: [(id: String, name: String, icon: NSImage?)] {
        var seen = Set<String>()
        var apps: [(String, String, NSImage?)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, seen.insert(id).inserted else { continue }
            apps.append((id, app.localizedName ?? id, app.icon))
        }
        for id in settings.distractingApps where !seen.contains(id) {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
            apps.append((id, name, url.map { NSWorkspace.shared.icon(forFile: $0.path) }))
        }
        return apps.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    var body: some View {
        Form {
            Section("2 · Awareness") {
                FeatureToggle(title: "Calendar",
                              detail: "Shows your next meeting, marks meetings on the hour bar, and works out focus time left.",
                              isOn: $settings.calendarAware)
                if settings.calendarAware {
                    Text(day.calendar.statusText).font(.caption).foregroundStyle(.secondary)
                    Toggle("Hold hourly alerts until meetings end", isOn: $settings.holdAlertsInMeetings)
                    Toggle("Heads-up before meetings", isOn: $settings.meetingHeadsUp)
                    if settings.meetingHeadsUp {
                        MinutesStepper(label: "Heads-up", value: $settings.meetingHeadsUpMinutes, range: 1...30, step: 1)
                    }
                }
                FeatureToggle(title: "App activity",
                              detail: "Tracks which app is in front each hour (app names only, stored on this Mac).",
                              isOn: $settings.appActivity)
                FeatureToggle(title: "Idle detection",
                              detail: "Time away from the keyboard counts as idle, so you see active hours and clock hours.",
                              isOn: $settings.idleDetection)
                if settings.idleDetection {
                    MinutesStepper(label: "Idle after", value: $settings.idleMinutes, range: 1...30, step: 1)
                }
                FeatureToggle(title: "Distraction nudges",
                              detail: "A nudge when you've spent too long in an app you've marked as a distraction.",
                              isOn: $settings.distractionNudges)
            }
            if settings.distractionNudges {
                Section("Distracting apps") {
                    MinutesStepper(label: "Nudge after", value: $settings.distractionMinutes, range: 1...60, step: 1)
                    ForEach(candidateApps, id: \.id) { app in
                        Toggle(isOn: Binding(
                            get: { settings.distractingApps.contains(app.id) },
                            set: { on in
                                if on { settings.distractingApps.append(app.id) }
                                else { settings.distractingApps.removeAll { $0 == app.id } }
                            })) {
                            HStack(spacing: 8) {
                                if let icon = app.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                                Text(app.name)
                            }
                        }
                    }
                    Text("Shows apps that are open now. Open an app to add it to this list.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct UrgencySettings: View {
    @ObservedObject var settings: Settings

    private var items: Binding<String> {
        Binding(get: { settings.windDownItems.joined(separator: "\n") },
                set: { settings.windDownItems = $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } })
    }

    var body: some View {
        Form {
            Section("3 · Feeling the urgency") {
                FeatureToggle(title: "Trackpad tap on each hour",
                              detail: "Three haptic taps with each alert. Force Touch trackpads only play them while your finger is on the trackpad.",
                              isOn: $settings.haptics)
                FeatureToggle(title: "Screen-edge glow in the final hour",
                              detail: "A red glow around every screen that brightens as the end gets close.",
                              isOn: $settings.edgeGlow)
                FeatureToggle(title: "Spoken alerts", detail: "Says \"Seven hours left\" out loud.", isOn: $settings.spokenAlerts)
                FeatureToggle(title: "Falling sand", detail: "An animated hourglass in the open island.", isOn: $settings.sandAnimation)
                FeatureToggle(title: "Wind-down",
                              detail: "Near the end of the day: a short checklist and a box for tomorrow's first task (pre-fills tomorrow's One Thing).",
                              isOn: $settings.windDown)
            }
            if settings.windDown {
                Section("Wind-down") {
                    MinutesStepper(label: "Starts before the end", value: $settings.windDownMinutes, range: 5...90)
                    TextEditor(text: items).font(.body).frame(minHeight: 70)
                    Text("One checklist item per line.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct StructureSettings: View {
    @ObservedObject var settings: Settings

    var body: some View {
        Form {
            Section("4 · Structure") {
                FeatureToggle(title: "Sprints", detail: "Work/break blocks inside the day, with a banner at each switch.", isOn: $settings.sprints)
                if settings.sprints {
                    MinutesStepper(label: "Work", value: $settings.sprintWorkMinutes, range: 10...120)
                    MinutesStepper(label: "Break", value: $settings.sprintBreakMinutes, range: 5...30)
                }
                FeatureToggle(title: "Lunch pause",
                              detail: "Pause from the island or menu bar. Hourly alerts wait until you're back.",
                              isOn: $settings.pauseEnabled)
                if settings.pauseEnabled {
                    MinutesStepper(label: "Auto-resume after", value: $settings.pauseCapMinutes, range: 10...120)
                    Toggle("Pausing pushes the end time back", isOn: $settings.pauseExtendsDay)
                }
                FeatureToggle(title: "Break nudges", detail: "Small banners to look away, stand up and drink water.", isOn: $settings.breakNudges)
                if settings.breakNudges {
                    Toggle("Eyes (20-20-20)", isOn: $settings.nudgeEyes)
                    if settings.nudgeEyes { MinutesStepper(label: "Every", value: $settings.nudgeEyesMinutes, range: 10...120) }
                    Toggle("Stand up", isOn: $settings.nudgeStand)
                    if settings.nudgeStand { MinutesStepper(label: "Every", value: $settings.nudgeStandMinutes, range: 15...180) }
                    Toggle("Water", isOn: $settings.nudgeWater)
                    if settings.nudgeWater { MinutesStepper(label: "Every", value: $settings.nudgeWaterMinutes, range: 15...240) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct RecapSettings: View {
    @ObservedObject var settings: Settings
    @ObservedObject var recap: RecapService
    let presenter: WindowPresenter

    private var folders: Binding<String> {
        Binding(get: { settings.gitFolders.joined(separator: "\n") },
                set: { settings.gitFolders = $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } })
    }

    var body: some View {
        Form {
            Section("5 · End-of-day recap by Claude") {
                FeatureToggle(title: "Recap by Claude",
                              detail: "Turns your check-ins, app usage, meetings and git commits into a short summary and a standup draft.",
                              isOn: $settings.claudeRecap)
            }
            if settings.claudeRecap {
                Section("Anthropic API key") {
                    if recap.hasKey {
                        HStack {
                            Label("Key saved in your Keychain", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                            Spacer()
                            Button("Remove") { recap.removeKey() }
                        }
                    } else {
                        HStack {
                            SecureField("sk-ant-…", text: $recap.keyDraft)
                            Button("Save") { recap.setKey(recap.keyDraft) }.disabled(recap.keyDraft.isEmpty)
                        }
                        Text("Create a key at console.anthropic.com. It's stored in the macOS Keychain, not in a file.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("Model", text: $settings.claudeModel)
                }
                Section("What goes in") {
                    Toggle("Write the recap automatically when the day ends", isOn: $settings.recapAutomatically)
                    Toggle("Include today's git commits", isOn: $settings.recapIncludeGit)
                    if settings.recapIncludeGit {
                        TextEditor(text: folders).font(.body.monospaced()).frame(minHeight: 44)
                        Text("Folders to scan for repos (one per line). Only your commits, matched by your git email.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Generating a recap sends today's check-ins, One Thing, plan, app usage totals, meeting titles and commit messages to the Anthropic API with your key.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open today's recap…") { presenter.showRecap() }
                }
                if let error = recap.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Planner

@MainActor
final class PlannerModel: ObservableObject {
    @Published var items: [String]
    init(items: [String]) { self.items = items }
}

struct PlannerView: View {
    let day: WorkDay
    @ObservedObject var model: PlannerModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Plan today's hours").font(.title2.bold())
            Text("Leave an hour blank to keep going with the one above it.")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(model.items.indices, id: \.self) { i in
                        HStack {
                            Text(Fmt.clock(day.hourStart(i)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 76, alignment: .leading)
                            TextField(i == 0 ? "e.g. Ship the onboarding flow" : "", text: $model.items[i])
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") { day.setPlan(model.items); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 400, minHeight: 480)
    }
}

// MARK: - History

struct HistoryView: View {
    let records: [DayRecord]
    @ObservedObject var settings: Settings

    var body: some View {
        let stats = HistoryStats(records: records, weekdaysOnly: settings.weekdaysOnly)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    StatTile(title: "Current streak", value: "\(stats.currentStreak) days")
                    StatTile(title: "Best streak", value: "\(stats.bestStreak) days")
                    StatTile(title: "Avg start", value: stats.averageStart ?? "–")
                    StatTile(title: "This week", value: Fmt.hm(stats.thisWeek))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Last 18 weeks").font(.headline)
                    Heatmap(records: records)
                    HStack(spacing: 12) {
                        Legend(color: Color.gray.opacity(0.18), text: "No day")
                        Legend(color: Palette.calm.opacity(0.35), text: "Partial")
                        Legend(color: Palette.calm, text: "Full day")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if stats.averageOvertime > 60 {
                        Text("Average overtime on full days: \(Fmt.hm(stats.averageOvertime))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Recent days").font(.headline)
                ForEach(records.filter { $0.start != nil }.suffix(21).reversed(), id: \.day) { r in
                    DayRow(record: r)
                }
                if records.isEmpty {
                    Text("No days yet. They show up here as you work.").foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .frame(minWidth: 560, minHeight: 520)
    }
}

struct StatTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
    }
}

struct Legend: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
            Text(text)
        }
    }
}

struct Heatmap: View {
    let records: [DayRecord]

    var body: some View {
        let cal = Calendar.current
        let byDay = Dictionary(records.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        let today = cal.startOfDay(for: Date())
        let weekday = (cal.component(.weekday, from: today) + 5) % 7 // Monday = 0
        let firstMonday = cal.date(byAdding: .day, value: -weekday - 7 * 17, to: today) ?? today
        HStack(alignment: .top, spacing: 3) {
            ForEach(0..<18, id: \.self) { week in
                VStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { dow in
                        let date = cal.date(byAdding: .day, value: week * 7 + dow, to: firstMonday) ?? today
                        let r = byDay[DayStore.key(date)]
                        RoundedRectangle(cornerRadius: 3)
                            .fill(color(r, future: date > today))
                            .frame(width: 13, height: 13)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(cal.isDate(date, inSameDayAs: today) ? Color.primary.opacity(0.6) : .clear, lineWidth: 1))
                            .help(tooltip(date: date, record: r))
                    }
                }
            }
        }
    }

    private func color(_ r: DayRecord?, future: Bool) -> Color {
        if future { return .clear }
        guard let r, r.start != nil else { return Color.gray.opacity(0.18) }
        if r.completed { return Palette.calm }
        let f = r.workedSeconds(now: Date()) / (Double(r.hours) * 3600)
        return Palette.calm.opacity(0.2 + 0.4 * min(1, f))
    }

    private func tooltip(date: Date, record r: DayRecord?) -> String {
        let label = date.formatted(date: .abbreviated, time: .omitted)
        guard let r, r.start != nil else { return label }
        return "\(label): \(Fmt.hm(r.workedSeconds(now: Date())))" + (r.completed ? " ✓" : "")
    }
}

struct DayRow: View {
    let record: DayRecord

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                if !record.checkIns.isEmpty {
                    ForEach(record.checkIns.sorted { $0.hour < $1.hour }) { c in
                        Text("Hour \(c.hour): \(c.text)").font(.callout)
                    }
                }
                let apps = record.appTotals.sorted { $0.value > $1.value }.prefix(4).filter { $0.value >= 60 }
                if !apps.isEmpty {
                    Text(apps.map { "\($0.key) \(Fmt.hm($0.value))" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let recap = record.recap {
                    Text(recap).font(.caption).foregroundStyle(.secondary).lineLimit(6)
                }
            }
            .padding(.vertical, 4)
        } label: {
            HStack {
                Image(systemName: record.completed ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(record.completed ? Palette.calm : .secondary)
                Text((DayStore.date(forKey: record.day) ?? Date()).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    .frame(width: 110, alignment: .leading)
                Text(Fmt.hm(record.workedSeconds(now: Date()))).monospacedDigit().frame(width: 64, alignment: .leading)
                if let one = record.oneThing {
                    Text(one).lineLimit(1).foregroundStyle(.secondary)
                    if record.shipped == true { Image(systemName: "shippingbox.fill").foregroundStyle(Palette.calm) }
                }
                Spacer()
            }
        }
    }
}

// MARK: - Recap

struct RecapView: View {
    @ObservedObject var recap: RecapService
    let day: WorkDay
    let presenter: WindowPresenter

    var body: some View {
        let text = day.record?.recap
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Today's recap").font(.title2.bold())
                    Text((day.record.flatMap { DayStore.date(forKey: $0.day) } ?? Date()).formatted(date: .complete, time: .omitted))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if recap.running { ProgressView().controlSize(.small) }
            }
            Divider()
            if let text {
                ScrollView { MarkdownBlock(text: text).frame(maxWidth: .infinity, alignment: .leading) }
            } else if !recap.running {
                VStack(alignment: .leading, spacing: 8) {
                    Text(recap.hasKey ? "No recap yet for today." : "Add your Anthropic API key in Settings → Recap to write recaps.")
                        .foregroundStyle(.secondary)
                    if !recap.hasKey { Button("Open Settings…") { presenter.showSettings() } }
                }
                Spacer()
            } else {
                Text("Writing your recap…").foregroundStyle(.secondary)
                Spacer()
            }
            if let error = recap.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                if let text {
                    Button("Copy") { copy(text) }
                    if let standup = section("Standup", in: text) { Button("Copy standup") { copy(standup) } }
                    if let record = day.record {
                        Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting([recap.fileURL(for: record)]) }
                    }
                }
                Spacer()
                Button(text == nil ? "Write recap" : "Rewrite") { Task { await recap.generate() } }
                    .disabled(recap.running || !recap.hasKey)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 480, minHeight: 480)
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func section(_ name: String, in text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("## ") && $0.contains(name) }) else { return nil }
        let rest = lines[(start + 1)...].prefix { !$0.hasPrefix("## ") }
        let body = rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }
}

/// Just enough Markdown for recaps: ## headings, bullets, inline bold/italics.
struct MarkdownBlock: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") {
                    Text(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))
                        .font(.headline).padding(.top, 8)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        Text(inline(String(line.dropFirst(2))))
                    }
                } else if !line.isEmpty {
                    Text(inline(line))
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}
