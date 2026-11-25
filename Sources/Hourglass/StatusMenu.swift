import AppKit
import Combine

@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let day: WorkDay
    private let settings: Settings
    private let windows: WindowPresenter
    private var cancellables = Set<AnyCancellable>()
    private var lastKey = ""

    init(day: WorkDay, settings: Settings, windows: WindowPresenter) {
        self.day = day
        self.settings = settings
        self.windows = windows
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
        var color: NSColor?
        switch day.phase {
        case .idle:
            break
        case .running where day.isPaused:
            symbol = "pause.circle"
            title = Fmt.ms(day.pauseElapsed)
            color = .systemBlue
        case .running:
            symbol = day.fractionRemaining > 0.5 ? "hourglass.tophalf.filled" : "hourglass.bottomhalf.filled"
            if day.remaining <= 3600 {
                title = Fmt.ms(day.remaining)
                color = .systemRed
            } else {
                title = Fmt.hmClock(day.remaining)
            }
        case .overtime:
            symbol = "hourglass.bottomhalf.filled"
            title = "+" + Fmt.hmClock(day.overtime)
            color = .systemRed
        }
        if !settings.showMenuBarCountdown { title = "" }

        let key = "\(symbol)|\(title)|\(String(describing: color))"
        guard key != lastKey else { return }
        lastKey = key

        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Hourglass")
        image?.isTemplate = true
        button.image = image
        var attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)]
        if let color { attrs[.foregroundColor] = color }
        button.attributedTitle = NSAttributedString(string: title.isEmpty ? "" : " \(title)", attributes: attrs)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let phase = day.phase

        switch phase {
        case .running where day.isPaused:
            menu.addItem(info("Paused · \(Fmt.ms(day.pauseElapsed))", bold: true))
            menu.addItem(info("\(Fmt.hm(day.remaining)) left when you're back"))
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
        if let one = day.oneThingText { menu.addItem(info("◎ \(Fmt.truncate(one, 48))")) }
        if let now = day.planNow { menu.addItem(info("Now: \(Fmt.truncate(now, 48))")) }
        menu.addItem(.separator())

        switch phase {
        case .idle:
            menu.addItem(action("Start \(settings.dayHours)-Hour Day Now", #selector(startNow), key: "s"))
        case .running:
            if settings.pauseEnabled {
                menu.addItem(action(day.isPaused ? "Resume Day" : "Pause Day", #selector(togglePause), key: "p"))
            }
            menu.addItem(action("End Work Day", #selector(endDay)))
        case .overtime:
            menu.addItem(action("End Work Day", #selector(endDay)))
        }
        menu.addItem(.separator())

        if settings.oneThing { menu.addItem(action("Set Today's One Thing…", #selector(oneThing), key: "1")) }
        if settings.checkIns, phase != .idle { menu.addItem(action("Check In Now…", #selector(checkIn), key: "k")) }
        if settings.hourPlan { menu.addItem(action("Plan Today…", #selector(plan))) }
        if settings.history { menu.addItem(action("History…", #selector(history))) }
        if settings.claudeRecap { menu.addItem(action("Today's Recap…", #selector(recap))) }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }

        menu.addItem(action("Preview Hour Alert", #selector(previewAlert)))
        menu.addItem(action("Settings…", #selector(openSettings), key: ","))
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

    // MARK: - Actions

    @objc private func startNow() { day.startNow() }
    @objc private func endDay() { day.endDay() }
    @objc private func togglePause() { day.togglePause() }
    @objc private func oneThing() { day.promptOneThing() }
    @objc private func checkIn() { day.promptCheckIn() }
    @objc private func plan() { windows.showPlanner() }
    @objc private func history() { windows.showHistory() }
    @objc private func recap() { windows.showRecap() }
    @objc private func previewAlert() { day.previewAlert() }
    @objc private func openSettings() { windows.showSettings() }
    @objc private func quit() { NSApp.terminate(nil) }
}
