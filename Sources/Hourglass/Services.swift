import AppKit
import CoreGraphics
import EventKit
import Foundation
import Security

// MARK: - Calendar

@MainActor
final class CalendarService {
    private let store = EKEventStore()

    var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    var hasAccess: Bool { status == .fullAccess }

    var statusText: String {
        switch status {
        case .fullAccess: return "Calendar access granted"
        case .notDetermined: return "Hourglass will ask for calendar access"
        case .denied, .restricted: return "Calendar access denied. Allow it in System Settings → Privacy & Security → Calendars"
        default: return "Calendar access is limited. Allow full access in System Settings"
        }
    }

    func requestAccess() async -> Bool {
        if hasAccess { return true }
        guard status == .notDetermined else { return false }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// Timed, non-declined, busy events from today (and the early hours of tomorrow).
    func todaysMeetings(now: Date) -> [Meeting] {
        guard hasAccess else { return [] }
        let start = Calendar.current.startOfDay(for: now)
        let end = start.addingTimeInterval(36 * 3600)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { event in
                !event.isAllDay && event.status != .canceled && event.availability != .free
                    && event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined
            }
            .map { event in
                Meeting(id: "\(event.eventIdentifier ?? UUID().uuidString)@\(Int(event.startDate.timeIntervalSince1970))",
                        title: event.title ?? "Meeting", start: event.startDate, end: event.endDate)
            }
            .sorted { $0.start < $1.start }
    }
}

// MARK: - Haptics, idle

enum Haptics {
    /// Force Touch trackpads only play haptics while a finger is resting on them.
    @MainActor static func tap(count: Int = 3) {
        for i in 0..<count {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.18) {
                MainActor.assumeIsolated {
                    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                }
            }
        }
    }
}

enum SystemIdle {
    /// Seconds since the last keyboard/mouse/trackpad input anywhere in the session.
    static var seconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

// MARK: - Git

enum GitScanner {
    /// Repo name -> your commit subjects since `since`, from repos found up to two levels under each folder.
    static func commits(since: Date, folders: [String]) async -> [String: [String]] {
        await Task.detached(priority: .utility) { scan(since: since, folders: folders) }.value
    }

    private static func scan(since: Date, folders: [String]) -> [String: [String]] {
        let fm = FileManager.default
        var repos: [URL] = []
        for folder in folders {
            let root = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
            var level = [root]
            for _ in 0..<3 {
                var next: [URL] = []
                for dir in level {
                    if fm.fileExists(atPath: dir.appendingPathComponent(".git").path) {
                        repos.append(dir)
                    } else {
                        let kids = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                                options: [.skipsHiddenFiles])) ?? []
                        next += kids.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    }
                }
                level = next
            }
        }

        let email = git(["config", "--global", "user.email"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sinceArg = "--since=\(ISO8601DateFormatter().string(from: since))"
        var result: [String: [String]] = [:]
        for repo in repos {
            var args = ["-C", repo.path, "log", "--all", "--no-merges", sinceArg, "--pretty=format:%s"]
            if !email.isEmpty { args.append("--author=\(email)") }
            let lines = (git(args) ?? "").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            if !lines.isEmpty { result[repo.lastPathComponent] = Array(lines.prefix(30)) }
        }
        return result
    }

    private static func git(_ args: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "local.hourglass.anthropic"
    private static let account = "api-key"

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ value: String) -> Bool {
        delete()
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Hourglass – Anthropic API key",
            kSecValueData as String: Data(value.utf8),
        ]
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Claude

/// Minimal Messages API client (Swift has no official Anthropic SDK, so this is raw HTTP).
struct ClaudeClient {
    let apiKey: String
    let model: String

    enum Failure: LocalizedError {
        case http(Int, String)
        case refused
        case empty

        var errorDescription: String? {
            switch self {
            case .http(let code, let message): return "Claude API error \(code): \(message)"
            case .refused: return "Claude declined to write this recap."
            case .empty: return "Claude returned an empty response."
            }
        }
    }

    func complete(system: String, user: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")

        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        let current = ["claude-opus-5", "claude-sonnet-5", "claude-haiku-5", "claude-fable-5", "claude-mythos-5"]
        if current.contains(where: model.hasPrefix) {
            body["output_config"] = ["effort": "medium"]
        }
        // Server-side refusal fallback (opt-in) for the models that support it.
        let fallbackModels = ["claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable-5-1", "claude-fable-5-2"]
        if fallbackModels.contains(model) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let message = (json["error"] as? [String: Any])?["message"] as? String
                ?? String(data: data, encoding: .utf8) ?? "unknown error"
            throw Failure.http(status, message)
        }
        if json["stop_reason"] as? String == "refusal" { throw Failure.refused }
        let text = (json["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        return text
    }
}

enum RecapPrompt {
    static let system = """
    You write end-of-day recaps for one person's private work log. You receive raw data about their day: \
    the one goal they set (the One Thing), notes they typed at each hourly check-in, their hour plan, how \
    their time split across apps, idle time, meetings, and git commits.

    Write in second person, plainly and briefly. No hype, no emojis. Ground every claim in the data; never \
    invent work that isn't in the check-ins or commits. If the data is thin, write less rather than pad.

    Use exactly these Markdown sections:
    ## Today in one line
    ## What got done
    ## Where the time went
    ## Standup
    (three lines: **Yesterday:**, **Today:**, **Blockers:**, written for tomorrow morning's standup; \
    "Today" is a suggestion based on unfinished work)
    ## One thing for tomorrow
    (a single concrete suggestion)

    Keep the whole recap under 250 words.
    """

    @MainActor
    static func user(record r: DayRecord, commits: [String: [String]], now: Date) -> String {
        var lines: [String] = []
        let date = DayStore.date(forKey: r.day) ?? now
        lines.append("Date: \(date.formatted(date: .complete, time: .omitted))")
        if let start = r.start {
            let end = r.endedAt.map { "ended at \(Fmt.clock($0))" } ?? (r.completed ? "reached the target" : "still running")
            lines.append("Work day: started \(Fmt.clock(start)), target \(r.hours)h, \(end)")
        }
        let worked = r.workedSeconds(now: now)
        lines.append("Worked: \(Fmt.hm(worked)) (pauses excluded). Idle at the keyboard: \(Fmt.hm(r.idleSeconds)). "
                     + "Pauses: \(Fmt.hm(r.paused(until: now))).")
        if let one = r.oneThing {
            let shipped = r.shipped.map { $0 ? "yes" : "not yet" } ?? "not answered"
            lines.append("The One Thing: \"\(one)\". Shipped: \(shipped).")
        }
        let plan = r.plan.enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).isEmpty }
        if !plan.isEmpty, let start = r.start {
            lines.append("\nHour plan:")
            for (i, item) in plan { lines.append("- \(Fmt.clock(start.addingTimeInterval(Double(i) * 3600))): \(item)") }
        }
        if !r.checkIns.isEmpty {
            lines.append("\nHourly check-ins:")
            for c in r.checkIns.sorted(by: { $0.at < $1.at }) { lines.append("- Hour \(c.hour) (\(Fmt.clock(c.at))): \(c.text)") }
        }
        if !r.meetings.isEmpty {
            lines.append("\nMeetings:")
            for m in r.meetings { lines.append("- \(Fmt.clock(m.start))–\(Fmt.clock(m.end)): \(m.title)") }
        }
        let totals = r.appTotals.sorted { $0.value > $1.value }.prefix(8).filter { $0.value >= 60 }
        if !totals.isEmpty {
            lines.append("\nTime by app (whole day): " + totals.map { "\($0.key) \(Fmt.hm($0.value))" }.joined(separator: ", "))
            lines.append("Time by app per hour:")
            for key in r.activity.keys.sorted(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) {
                let top = (r.activity[key] ?? [:]).sorted { $0.value > $1.value }.prefix(3).filter { $0.value >= 60 }
                guard !top.isEmpty else { continue }
                lines.append("- Hour \((Int(key) ?? 0) + 1): " + top.map { "\($0.key) \(Fmt.hm($0.value))" }.joined(separator: ", "))
            }
        }
        if !r.windDownDone.isEmpty { lines.append("\nWind-down done: " + r.windDownDone.joined(separator: "; ")) }
        if let next = r.tomorrowFirstTask, !next.isEmpty { lines.append("Tomorrow's first task (their note): \(next)") }
        if !commits.isEmpty {
            lines.append("\nGit commits today:")
            for repo in commits.keys.sorted() { lines.append("- \(repo): " + (commits[repo] ?? []).joined(separator: "; ")) }
        }
        return lines.joined(separator: "\n")
    }
}

@MainActor
final class RecapService: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var error: String?
    @Published private(set) var hasKey = false
    @Published var keyDraft = ""

    private let settings: Settings
    private let day: WorkDay
    private var cachedKey: String?

    init(settings: Settings, day: WorkDay) {
        self.settings = settings
        self.day = day
        cachedKey = Keychain.read()
        hasKey = cachedKey != nil
    }

    func setKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if Keychain.save(trimmed) {
            cachedKey = trimmed
            hasKey = true
            keyDraft = ""
            error = nil
        } else {
            error = "Couldn't save the key to the Keychain."
        }
    }

    func removeKey() {
        Keychain.delete()
        cachedKey = nil
        hasKey = false
    }

    static var recapsDirectory: URL { DayStore.supportDirectory.appendingPathComponent("recaps", isDirectory: true) }

    func fileURL(for record: DayRecord) -> URL { Self.recapsDirectory.appendingPathComponent("\(record.day).md") }

    /// Generates (or regenerates) the recap for the current day. Returns true on success.
    @discardableResult
    func generate() async -> Bool {
        guard settings.claudeRecap else { return false }
        guard let key = cachedKey else {
            error = "Add your Anthropic API key in Settings → Recap first."
            return false
        }
        day.flush()
        guard let record = day.record, record.start != nil else {
            error = "There's no work day to recap yet."
            return false
        }
        running = true
        error = nil
        defer { running = false }

        let commits = settings.recapIncludeGit
            ? await GitScanner.commits(since: record.start ?? Date(), folders: settings.gitFolders) : [:]
        let prompt = RecapPrompt.user(record: record, commits: commits, now: Date())
        do {
            let text = try await ClaudeClient(apiKey: key, model: settings.claudeModel)
                .complete(system: RecapPrompt.system, user: prompt)
            day.saveRecap(text)
            try? FileManager.default.createDirectory(at: Self.recapsDirectory, withIntermediateDirectories: true)
            try? text.write(to: fileURL(for: record), atomically: true, encoding: .utf8)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
