import AppKit
import Combine
import EventKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: Settings!
    private var day: WorkDay!
    private var recap: RecapService!
    private var windows: WindowPresenter!
    private var statusMenu: StatusMenu!
    private var islands: IslandManager!
    private var glow: GlowManager!
    private var observers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.run(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        let demo = args.contains("--demo")

        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }

        settings = Settings()
        day = WorkDay(settings: settings, demo: demo)
        recap = RecapService(settings: settings, day: day)
        windows = WindowPresenter(settings: settings, day: day, recap: recap)
        statusMenu = StatusMenu(day: day, settings: settings, windows: windows)
        islands = IslandManager(day: day, settings: settings)
        glow = GlowManager(day: day, settings: settings)

        day.openPlanner = { [weak self] in self?.windows.showPlanner() }
        day.onDayFinished = { [weak self] in self?.dayFinished() }

        observeSystemEvents()
        setUpCalendar()
        day.startTicking()

        if demo {
            day.startNow()
        } else {
            day.handleLogin()
            enableLaunchAtLoginOnFirstRun()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        day?.flush()
    }

    private func dayFinished() {
        guard settings.claudeRecap, settings.recapAutomatically, recap.hasKey, !day.demo else { return }
        Task {
            if await recap.generate() { windows.showRecap(activate: false) }
        }
    }

    private func setUpCalendar() {
        let refresh: () -> Void = { [weak self] in
            guard let self, self.settings.calendarAware else { return }
            Task {
                _ = await self.day.calendar.requestAccess()
                self.day.refreshCalendar()
            }
        }
        refresh()
        settings.$calendarAware.dropFirst().receive(on: RunLoop.main)
            .sink { _ in MainActor.assumeIsolated { refresh() } }
            .store(in: &cancellables)
        observers.append(NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.day.refreshCalendar() }
        })
    }

    private func observeSystemEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()

        func on(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @MainActor (WorkDay) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let day = self?.day { handler(day) }
                }
            })
        }

        on(workspace, NSWorkspace.didWakeNotification) { $0.refreshNow() }
        on(workspace, NSWorkspace.willSleepNotification) { $0.flush() }
        on(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.setAway(true) }
        on(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.setAway(false) }
        on(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.setAway(true) }
        on(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.setAway(false) }
    }

    /// The timer needs to be running when you log in, so register once on first run.
    private func enableLaunchAtLoginOnFirstRun() {
        let key = "didSetUpLoginItem"
        guard Bundle.main.bundleURL.pathExtension == "app",
              !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
