import AppKit
import Combine
import ServiceManagement

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let day: WorkDay
    private let settings: Settings
    private var cancellables = Set<AnyCancellable>()
    private var lastKey = ""

    init(day: WorkDay, settings: Settings) {
        self.day = day
        self.settings = settings
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.imagePosition = .imageLeading

        day.objectWillChange.merge(with: settings.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refreshButton() } }
            .store(in: &cancellables)
        refreshButton()
    }

    private func refreshButton() {
        guard let button = item.button else { return }
        var symbol = "hourglass"
        var title = ""
        var red = false
        switch day.phase {
        case .idle:
            break
        case .running:
            symbol = day.fractionRemaining > 0.5 ? "hourglass.tophalf.filled" : "hourglass.bottomhalf.filled"
            if day.remaining <= 3600 {
                title = Fmt.ms(day.remaining)
                red = true
            } else {
                title = Fmt.hmClock(day.remaining)
            }
        case .overtime:
            symbol = "hourglass.bottomhalf.filled"
            title = "+" + Fmt.hmClock(day.overtime)
            red = true
        }
        if !settings.showMenuBarCountdown { title = "" }

        let key = "\(symbol)|\(title)|\(red)"
        guard key != lastKey else { return }
        lastKey = key

        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Hourglass")
        image?.isTemplate = true
        button.image = image
        var attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)]
        if red { attrs[.foregroundColor] = NSColor.systemRed }
        button.attributedTitle = NSAttributedString(string: title.isEmpty ? "" : " \(title)", attributes: attrs)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        switch day.phase {
        case .running:
            menu.addItem(info("\(Fmt.hm(day.remaining)) left · ends \(Fmt.clock(day.end ?? day.now))", bold: true))
            menu.addItem(info("\(day.hoursDone) of \(day.totalHours) hours done"))
        case .overtime:
            menu.addItem(info("Day complete · \(Fmt.hm(day.overtime)) over", bold: true))
            menu.addItem(info("Your \(day.totalHours) hours ended at \(Fmt.clock(day.end ?? day.now))"))
        case .idle:
            let summary = day.idleSummary
            menu.addItem(info(summary.title, bold: true))
            menu.addItem(info(summary.detail))
        }
        menu.addItem(.separator())

        if day.phase == .idle {
            menu.addItem(action("Start \(settings.dayHours)-Hour Day Now", #selector(startNow), key: "s"))
        } else {
            menu.addItem(action("End Work Day", #selector(endDay)))
        }
        menu.addItem(.separator())

        let auto = NSMenu()
        auto.addItem(choice("At \(settings.startTimeLabel)", on: settings.startMode == .fixedTime,
                            #selector(setMode(_:)), value: StartMode.fixedTime.rawValue))
        auto.addItem(choice("When I Log In or Unlock", on: settings.startMode == .atLogin,
                            #selector(setMode(_:)), value: StartMode.atLogin.rawValue))
        auto.addItem(choice("Off (Start Manually)", on: settings.startMode == .manual,
                            #selector(setMode(_:)), value: StartMode.manual.rawValue))
        auto.addItem(.separator())
        auto.addItem(toggle("Weekdays Only", settings.weekdaysOnly, #selector(toggleWeekdays)))
        menu.addItem(submenu("Auto-Start", auto))

        let times = NSMenu()
        for minutes in stride(from: 6 * 60, through: 13 * 60, by: 30) {
            times.addItem(choice(Fmt.clock(minutesAfterMidnight: minutes), on: settings.startMinutes == minutes,
                                 #selector(setStartTime(_:)), value: minutes))
        }
        menu.addItem(submenu("Start Time", times))

        let lengths = NSMenu()
        for hours in 4...12 {
            lengths.addItem(choice("\(hours) hours", on: day.totalHours == hours, #selector(setDayLength(_:)), value: hours))
        }
        menu.addItem(submenu("Day Length", lengths))

        let island = NSMenu()
        island.addItem(toggle("Show Island Around Notch While Running", settings.showWings, #selector(toggleWings)))
        island.addItem(toggle("Show on All Displays", settings.islandScreens == .all, #selector(toggleAllDisplays)))
        island.addItem(.separator())
        island.addItem(action("Preview Hour Alert", #selector(previewAlert)))
        menu.addItem(submenu("Island", island))

        menu.addItem(toggle("Countdown in Menu Bar", settings.showMenuBarCountdown, #selector(toggleMenuBarCountdown)))
        menu.addItem(toggle("Sounds", settings.soundOn, #selector(toggleSound)))
        menu.addItem(toggle("Launch at Login", SMAppService.mainApp.status == .enabled, #selector(toggleLaunchAtLogin)))
        menu.addItem(.separator())
        menu.addItem(action("Quit Hourglass", #selector(quit), key: "q"))
    }

    private func info(_ title: String, bold: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: bold ? NSFont.boldSystemFont(ofSize: 13) : NSFont.menuFont(ofSize: 12),
            .foregroundColor: bold ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        return item
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    private func toggle(_ title: String, _ on: Bool, _ selector: Selector) -> NSMenuItem {
        let item = action(title, selector)
        item.state = on ? .on : .off
        return item
    }

    private func choice(_ title: String, on: Bool, _ selector: Selector, value: Any) -> NSMenuItem {
        let item = toggle(title, on, selector)
        item.representedObject = value
        return item
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    // MARK: - Actions

    @objc private func startNow() { day.startNow() }
    @objc private func endDay() { day.endDay() }

    @objc private func setMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = StartMode(rawValue: raw) else { return }
        settings.startMode = mode
        day.refreshNow()
    }

    @objc private func setStartTime(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int else { return }
        settings.startMinutes = minutes
        settings.startMode = .fixedTime
        day.refreshNow()
    }

    @objc private func setDayLength(_ sender: NSMenuItem) {
        guard let hours = sender.representedObject as? Int else { return }
        day.setDayHours(hours)
    }

    @objc private func toggleWeekdays() { settings.weekdaysOnly.toggle(); day.refreshNow() }
    @objc private func toggleWings() { settings.showWings.toggle() }
    @objc private func toggleAllDisplays() { settings.islandScreens = settings.islandScreens == .all ? .builtIn : .all }
    @objc private func previewAlert() { day.previewAlert() }
    @objc private func toggleMenuBarCountdown() { settings.showMenuBarCountdown.toggle() }
    @objc private func toggleSound() { settings.soundOn.toggle() }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Couldn't change Launch at Login"
            alert.runModal()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
