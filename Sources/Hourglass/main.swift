import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: Settings!
    private var day: WorkDay!
    private var statusMenu: StatusMenu!
    private var islands: IslandManager!
    private var observers: [NSObjectProtocol] = []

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
        statusMenu = StatusMenu(day: day, settings: settings)
        islands = IslandManager(day: day, settings: settings)
        observeSystemEvents()
        day.startTicking()

        if demo {
            day.startNow()
        } else {
            day.handleLogin()
            enableLaunchAtLoginOnFirstRun()
        }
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
        on(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.setAway(true) }
        on(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.setAway(false) }
        on(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.setAway(true) }
        on(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.setAway(false) }
    }

    /// The timer needs to be running when you log in, so register once on first run.
    /// Toggle it off any time from the menu.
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
