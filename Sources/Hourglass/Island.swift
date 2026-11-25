import AppKit
import Combine
import SwiftUI

// MARK: - Geometry

enum IslandMode: Equatable { case hidden, compact, banner, expanded, alert }

struct IslandGeometry: Equatable {
    var hasNotch: Bool
    var notchWidth: CGFloat
    /// Notch height on notched screens, menu bar height elsewhere.
    var barHeight: CGFloat

    static let wing: CGFloat = 66
    static let openWidth: CGFloat = 440

    var compactWidth: CGFloat { hasNotch ? notchWidth + 2 * Self.wing : 132 }

    func size(for mode: IslandMode, body: CGFloat) -> CGSize {
        switch mode {
        case .hidden: return CGSize(width: hasNotch ? notchWidth : 0, height: barHeight)
        case .compact: return CGSize(width: compactWidth, height: barHeight)
        case .banner: return CGSize(width: max(compactWidth, 400), height: barHeight + body)
        case .expanded, .alert: return CGSize(width: max(compactWidth, Self.openWidth), height: barHeight + body)
        }
    }

    func topRadius(for mode: IslandMode) -> CGFloat {
        switch mode {
        case .expanded, .alert, .banner: return 12
        default: return 6
        }
    }

    func bottomRadius(for mode: IslandMode) -> CGFloat {
        switch mode {
        case .expanded, .alert: return 28
        case .banner: return 22
        default: return hasNotch ? 10 : barHeight / 2
        }
    }

    /// Fixed panel width (room for the widest state plus its shadow).
    var panelWidth: CGFloat { max(compactWidth, Self.openWidth) + 2 * 12 + 48 }
}

extension NSScreen {
    var islandGeometry: IslandGeometry {
        if safeAreaInsets.top > 0, let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea {
            return IslandGeometry(hasNotch: true, notchWidth: frame.width - left.width - right.width,
                                  barHeight: safeAreaInsets.top)
        }
        let menuBar = frame.maxY - visibleFrame.maxY
        return IslandGeometry(hasNotch: false, notchWidth: 0, barHeight: menuBar > 4 ? menuBar : 24)
    }
}

// MARK: - Window

final class IslandPanel: NSPanel {
    /// Only true while an alert with a text field is showing.
    var allowsKey = false

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    // Let the panel sit over the menu bar / notch instead of being pushed below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class IslandState: ObservableObject {
    @Published var mode: IslandMode = .hidden
    @Published var body: CGFloat = 0
    let geometry: IslandGeometry
    init(geometry: IslandGeometry) { self.geometry = geometry }
}

// MARK: - One island per screen

@MainActor
final class IslandController {
    let screen: NSScreen
    private let panel: IslandPanel
    private let state: IslandState
    private let day: WorkDay
    private let settings: Settings
    private var hovering = false
    private var pendingHover: Task<Void, Never>?
    private var exitWatch: Task<Void, Never>?
    private var shrinkTask: Task<Void, Never>?
    private var focusedAlert: UUID?
    private var cancellables = Set<AnyCancellable>()

    init(screen: NSScreen, day: WorkDay, settings: Settings) {
        self.screen = screen
        self.day = day
        self.settings = settings
        state = IslandState(geometry: screen.islandGeometry)

        panel = IslandPanel(contentRect: .zero)
        let host = FirstMouseHostingView(rootView: IslandView(day: day, settings: settings, state: state))
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        setPanelHeight(state.geometry.barHeight + 40)
        panel.orderFrontRegardless()

        day.objectWillChange.merge(with: settings.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &cancellables)
        refresh()
    }

    func close() {
        pendingHover?.cancel()
        exitWatch?.cancel()
        shrinkTask?.cancel()
        cancellables.removeAll()
        panel.orderOut(nil)
        panel.close()
    }

    private func bodyHeight(for mode: IslandMode) -> CGFloat {
        switch mode {
        case .hidden, .compact: return 0
        case .banner: return 34
        case .expanded: return Self.expandedBody(day: day)
        case .alert:
            switch day.alert?.input ?? .none {
            case .none: return 118
            case .oneThing, .checkIn: return 164
            case .shipped: return 150
            case .windDown: return 140 + CGFloat(settings.windDownItems.count) * 24
            }
        }
    }

    /// Height of the hover view, sized to what it's showing.
    static func expandedBody(day: WorkDay) -> CGFloat {
        if day.isPaused { return 100 }
        switch day.phase {
        case .overtime: return 104
        case .idle: return day.oneThingText == nil ? 116 : 136
        case .running:
            var h: CGFloat = 96
            if day.oneThingText != nil { h += 23 }
            if !day.statusLine.isEmpty { h += 20 }
            if !day.meetingMarks.isEmpty { h += 6 }
            return h
        }
    }

    private func refresh() {
        let mode: IslandMode
        if let alert = day.alert {
            mode = alert.style == .banner ? (hovering ? .expanded : .banner) : .alert
        } else if hovering {
            mode = .expanded
        } else if day.phase != .idle && settings.showWings {
            mode = .compact
        } else {
            mode = .hidden
        }
        let body = bodyHeight(for: mode)
        if state.mode != mode { state.mode = mode }
        if state.body != body { state.body = body }

        let interactive = mode == .expanded || mode == .alert
        if panel.ignoresMouseEvents == interactive { panel.ignoresMouseEvents = !interactive }

        // Keyboard focus: only while a text-entry alert is up.
        let alert = day.alert
        let wantsKey = mode == .alert && alert?.input.needsTyping == true
        panel.allowsKey = wantsKey
        if wantsKey, let alert, alert.autoFocus, focusedAlert != alert.id,
           screen.frame.contains(NSEvent.mouseLocation) {
            focusedAlert = alert.id
            panel.makeKey()
        }
        if !wantsKey, panel.isKeyWindow {
            // Hand the keyboard back to whatever app you were in.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        updateFrame(for: mode, body: body)
    }

    // Grow the panel immediately; shrink it after the collapse animation finishes,
    // so transparent panel area never blocks clicks for long.
    private func updateFrame(for mode: IslandMode, body: CGFloat) {
        let needed = state.geometry.size(for: mode, body: body).height + 40
        let current = panel.frame.height
        if needed > current {
            shrinkTask?.cancel()
            setPanelHeight(needed)
        } else if needed < current, shrinkTask == nil {
            shrinkTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(550))
                guard let self, !Task.isCancelled else { return }
                self.shrinkTask = nil
                let target = self.state.geometry.size(for: self.state.mode, body: self.state.body).height + 40
                if target < self.panel.frame.height { self.setPanelHeight(target) }
            }
        }
    }

    private func setPanelHeight(_ height: CGFloat) {
        let width = state.geometry.panelWidth
        let frame = NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
        panel.setFrame(frame, display: true)
    }

    private func rect(for mode: IslandMode) -> NSRect {
        let g = state.geometry
        let size = g.size(for: mode, body: bodyHeight(for: mode))
        let width = size.width + 2 * g.topRadius(for: mode)
        // A few points of slack above the top edge so the very top pixel row counts.
        return NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - size.height,
                      width: width, height: size.height + 4)
    }

    /// Where hovering opens the island: the notch itself (so the wings never get
    /// in the way of menu bar items beside it), or the pill on screens without one.
    private var hoverTarget: NSRect? {
        switch state.mode {
        case .alert, .expanded: return nil
        case .compact, .banner: return state.geometry.hasNotch ? rect(for: .hidden) : rect(for: .compact)
        case .hidden: return state.geometry.hasNotch ? rect(for: .hidden) : nil
        }
    }

    func mouseMoved(to point: NSPoint) {
        guard !hovering else { return } // leaving is handled by the exit watcher
        guard let target = hoverTarget, target.contains(point) else {
            pendingHover?.cancel()
            pendingHover = nil
            return
        }
        guard pendingHover == nil else { return }
        pendingHover = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            self.pendingHover = nil
            if self.hoverTarget?.contains(NSEvent.mouseLocation) == true { self.setHovering(true) }
        }
    }

    private func setHovering(_ on: Bool) {
        hovering = on
        refresh()
        exitWatch?.cancel()
        guard on else { return }
        exitWatch = Task { [weak self] in
            var outside = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                guard let self else { return }
                let zone = self.rect(for: .expanded).insetBy(dx: -10, dy: -10)
                outside = zone.contains(NSEvent.mouseLocation) ? 0 : outside + 1
                if outside >= 3 {
                    self.hovering = false
                    self.refresh()
                    return
                }
            }
        }
    }
}

@MainActor
final class IslandManager {
    private let day: WorkDay
    private let settings: Settings
    private var controllers: [IslandController] = []
    private var monitors: [Any] = []
    private var cancellables = Set<AnyCancellable>()

    init(day: WorkDay, settings: Settings) {
        self.day = day
        self.settings = settings
        rebuild()

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in () }
            .merge(with: settings.$islandScreens.dropFirst().map { _ in () })
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.rebuild() } }
            .store(in: &cancellables)

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouseMoved() }
            return event
        }) { monitors.append(m) }
    }

    private func mouseMoved() {
        let point = NSEvent.mouseLocation
        controllers.forEach { $0.mouseMoved(to: point) }
    }

    private func rebuild() {
        controllers.forEach { $0.close() }
        let screens: [NSScreen]
        switch settings.islandScreens {
        case .all:
            screens = NSScreen.screens
        case .builtIn:
            let notched = NSScreen.screens.filter { $0.islandGeometry.hasNotch }
            screens = notched.isEmpty ? Array(NSScreen.screens.prefix(1)) : notched
        }
        controllers = screens.map { IslandController(screen: $0, day: day, settings: settings) }
    }
}

// MARK: - Edge glow (final hour)

@MainActor
final class GlowState: ObservableObject {
    @Published var intensity: Double = 0
}

struct GlowView: View {
    @ObservedObject var state: GlowState

    var body: some View {
        Rectangle()
            .strokeBorder(Palette.critical.opacity(state.intensity), lineWidth: 10)
            .blur(radius: 16)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 1.5), value: state.intensity)
    }
}

/// A click-through red glow around every screen edge that brightens through the final hour.
@MainActor
final class GlowManager {
    private let day: WorkDay
    private let settings: Settings
    private let state = GlowState()
    private var windows: [NSWindow] = []
    private var cancellables = Set<AnyCancellable>()

    init(day: WorkDay, settings: Settings) {
        self.day = day
        self.settings = settings
        day.objectWillChange.merge(with: settings.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.closeWindows(); self?.refresh() } }
            .store(in: &cancellables)
    }

    private var target: Double {
        guard settings.edgeGlow, !day.isPaused else { return 0 }
        switch day.phase {
        case .running where day.remaining <= 3600:
            let progress = 1 - day.remaining / 3600
            return ((0.25 + 0.55 * progress) * 20).rounded() / 20 // 20 steps, so it rarely redraws
        case .overtime:
            return 0.8
        default:
            return 0
        }
    }

    private func refresh() {
        let value = target
        if value == 0 {
            if !windows.isEmpty, state.intensity == 0 { closeWindows() }
            if state.intensity != 0 { state.intensity = 0 }
            return
        }
        if windows.isEmpty { openWindows() }
        if state.intensity != value { state.intensity = value }
    }

    private func openWindows() {
        windows = NSScreen.screens.map { screen in
            let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: GlowView(state: state))
            host.sizingOptions = []
            w.contentView = host
            w.setFrame(screen.frame, display: false)
            w.orderFrontRegardless()
            return w
        }
    }

    private func closeWindows() {
        windows.forEach { $0.orderOut(nil); $0.close() }
        windows = []
    }
}
