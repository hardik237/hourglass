import AppKit
import Combine
import SwiftUI

// MARK: - Geometry

enum IslandMode: Equatable { case hidden, compact, expanded, alert }

struct IslandGeometry: Equatable {
    var hasNotch: Bool
    var notchWidth: CGFloat
    /// Notch height on notched screens, menu bar height elsewhere.
    var barHeight: CGFloat

    static let wing: CGFloat = 66
    static let bodyHeight: CGFloat = 118

    func size(for mode: IslandMode) -> CGSize {
        let compactWidth = hasNotch ? notchWidth + 2 * Self.wing : 132
        switch mode {
        case .hidden: return CGSize(width: hasNotch ? notchWidth : 0, height: barHeight)
        case .compact: return CGSize(width: compactWidth, height: barHeight)
        case .expanded, .alert: return CGSize(width: max(compactWidth, 420), height: barHeight + Self.bodyHeight)
        }
    }

    func topRadius(for mode: IslandMode) -> CGFloat {
        mode == .expanded || mode == .alert ? 12 : 6
    }

    func bottomRadius(for mode: IslandMode) -> CGFloat {
        switch mode {
        case .expanded, .alert: return 28
        default: return hasNotch ? 10 : barHeight / 2
        }
    }

    /// The panel is sized for the largest state, plus room for the shadow.
    var panelSize: CGSize {
        let open = size(for: .expanded)
        return CGSize(width: open.width + 2 * topRadius(for: .expanded) + 48, height: open.height + 40)
    }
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
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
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
    private var cancellables = Set<AnyCancellable>()

    init(screen: NSScreen, day: WorkDay, settings: Settings) {
        self.screen = screen
        self.day = day
        self.settings = settings
        state = IslandState(geometry: screen.islandGeometry)

        let size = state.geometry.panelSize
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                           width: size.width, height: size.height)
        panel = IslandPanel(contentRect: frame)
        let host = FirstMouseHostingView(rootView: IslandView(day: day, settings: settings, state: state))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.setFrame(frame, display: false)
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
        cancellables.removeAll()
        panel.orderOut(nil)
        panel.close()
    }

    private func refresh() {
        let mode: IslandMode
        if day.alert != nil { mode = .alert }
        else if hovering { mode = .expanded }
        else if day.phase != .idle && settings.showWings { mode = .compact }
        else { mode = .hidden }

        if state.mode != mode { state.mode = mode }
        let interactive = mode == .expanded || mode == .alert
        if panel.ignoresMouseEvents == interactive { panel.ignoresMouseEvents = !interactive }
    }

    private func rect(for mode: IslandMode) -> NSRect {
        let g = state.geometry
        let size = g.size(for: mode)
        let width = size.width + 2 * g.topRadius(for: mode)
        // A few points of slack above the top edge so the very top pixel row counts.
        return NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - size.height,
                      width: width, height: size.height + 4)
    }

    /// Where hovering opens the island: the notch itself (so the wings never get
    /// in the way of menu bar items beside it), or the pill on screens without one.
    private var hoverTarget: NSRect? {
        switch state.mode {
        case .alert, .expanded: return rect(for: .expanded)
        case .compact: return state.geometry.hasNotch ? rect(for: .hidden) : rect(for: .compact)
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

// MARK: - Views

enum Palette {
    static let calm = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let warning = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let critical = Color(red: 1.0, green: 0.27, blue: 0.23)

    static func color(_ urgency: Urgency) -> Color {
        switch urgency {
        case .calm: return calm
        case .warning: return warning
        case .critical, .over: return critical
        }
    }
}

/// Black shape hanging from the top edge, with the little outward flare real notches have.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let t = topRadius
        let b = min(bottomRadius, rect.height / 2, (rect.width - 2 * t) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t), control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY), control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b), control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var day: WorkDay
    @ObservedObject var settings: Settings
    @ObservedObject var state: IslandState

    var body: some View {
        let g = state.geometry
        let mode = state.mode
        let size = g.size(for: mode)
        let top = g.topRadius(for: mode)
        let open = mode == .expanded || mode == .alert

        ZStack(alignment: .top) {
            NotchShape(topRadius: top, bottomRadius: g.bottomRadius(for: mode))
                .fill(Color.black)
                .frame(width: size.width + 2 * top, height: size.height)
                .shadow(color: .black.opacity(open ? 0.45 : 0), radius: 16, y: 6)
            content(mode, g)
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(mode == .hidden ? 0 : 1)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: mode)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(_ mode: IslandMode, _ g: IslandGeometry) -> some View {
        switch mode {
        case .hidden:
            Color.clear
        case .compact:
            CompactContent(day: day, geometry: g).transition(.opacity)
        case .expanded:
            ExpandedContent(day: day, settings: settings, geometry: g).transition(.opacity)
        case .alert:
            AlertContent(day: day, geometry: g).transition(.opacity)
        }
    }
}

struct ProgressRing: View {
    let fraction: Double
    let tint: Color
    var size: CGFloat = 15
    var line: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: line)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }
}

struct HourBar: View {
    let hours: Int
    let elapsed: Double
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(hours, 1), id: \.self) { i in
                let fill = min(max(elapsed - Double(i), 0), 1)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.14))
                        Capsule().fill(tint).frame(width: geo.size.width * fill)
                    }
                }
            }
        }
        .frame(height: 6)
    }
}

/// The row that shares the notch's height: text sits left and right of the camera.
struct TopRow<Leading: View>: View {
    let geometry: IslandGeometry
    let trailing: String
    @ViewBuilder let leading: Leading

    var body: some View {
        HStack(spacing: 0) {
            leading.frame(maxWidth: .infinity, alignment: .leading)
            if geometry.hasNotch { Color.clear.frame(width: geometry.notchWidth + 8) }
            Text(trailing).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.6))
        .lineLimit(1)
        .padding(.horizontal, 20)
        .frame(height: geometry.barHeight)
    }
}

struct CompactContent: View {
    @ObservedObject var day: WorkDay
    let geometry: IslandGeometry

    var body: some View {
        let tint = Palette.color(day.urgency)
        let urgent = day.urgency == .critical || day.urgency == .over
        let text: String = {
            switch day.phase {
            case .overtime: return "+" + Fmt.hm(day.overtime)
            case .running: return urgent ? Fmt.ms(day.remaining) : Fmt.hm(day.remaining)
            case .idle: return ""
            }
        }()
        let label = Text(text)
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(tint)
            .opacity(urgent && !day.pulse ? 0.5 : 1)
            .animation(.easeInOut(duration: 0.8), value: day.pulse)
        let ring = ProgressRing(fraction: day.phase == .overtime ? 1 : day.fractionRemaining, tint: tint)

        Group {
            if geometry.hasNotch {
                HStack(spacing: 0) {
                    ring.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
                    Color.clear.frame(width: geometry.notchWidth)
                    label.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 12)
                }
            } else {
                HStack(spacing: 8) { ring; label }.frame(maxWidth: .infinity)
            }
        }
        .frame(height: geometry.barHeight)
    }
}

struct PillButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.38 : 0.22)))
            .foregroundStyle(tint)
    }
}

struct ExpandedContent: View {
    @ObservedObject var day: WorkDay
    @ObservedObject var settings: Settings
    let geometry: IslandGeometry

    var body: some View {
        let tint = Palette.color(day.urgency)
        VStack(spacing: 0) {
            TopRow(geometry: geometry, trailing: day.phase == .idle ? "" : "ENDS \(Fmt.clock(day.end ?? day.now).uppercased())") {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass")
                    Text(day.phase == .idle ? "HOURGLASS" : "WORK DAY")
                }
            }
            Group {
                switch day.phase {
                case .running: running(tint)
                case .overtime: overtime
                case .idle: idle
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func running(_ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Fmt.hms(day.remaining))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                Text("left").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.white.opacity(0.55))
                Spacer(minLength: 0)
                Text("\(day.hoursDone) of \(day.totalHours) h done")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            HourBar(hours: day.totalHours, elapsed: day.hoursElapsed, tint: tint)
            if let next = day.nextCheckIn {
                Text("Next check-in at \(Fmt.clock(next))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.4))
            }
        }
    }

    private var overtime: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("+" + Fmt.hms(day.overtime))
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Palette.critical)
                Text("over").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.white.opacity(0.55))
            }
            HStack {
                Text("Your \(day.totalHours) hours are done. Wrap up.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.6))
                Spacer()
                Button("End day") { day.endDay() }.buttonStyle(PillButtonStyle(tint: Palette.critical))
            }
        }
    }

    private var idle: some View {
        let summary = day.idleSummary
        return VStack(alignment: .leading, spacing: 5) {
            Text(summary.title)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white)
            Text(summary.detail)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
            Spacer(minLength: 6).frame(maxHeight: 12)
            Button {
                day.startNow()
            } label: {
                Label("Start \(settings.dayHours)-hour day now", systemImage: "play.fill")
            }
            .buttonStyle(PillButtonStyle(tint: Palette.calm))
        }
    }
}

struct AlertContent: View {
    @ObservedObject var day: WorkDay
    let geometry: IslandGeometry

    var body: some View {
        let alert = day.alert
        let tint = alert?.kind == .hourly ? Palette.color(day.urgency) : Palette.calm
        VStack(spacing: 0) {
            TopRow(geometry: geometry, trailing: day.end.map { "ENDS \(Fmt.clock($0).uppercased())" } ?? "") {
                HStack(spacing: 6) {
                    ProgressRing(fraction: day.fractionRemaining, tint: tint, size: 12, line: 2.5)
                    Text("HOURGLASS")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(alert?.eyebrow ?? "")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.55))
                Text(alert?.headline ?? "")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HourBar(hours: day.totalHours, elapsed: day.hoursElapsed, tint: tint)
                Text(alert?.tagline ?? "")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.75))
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .onTapGesture { day.dismissAlert() }
    }
}
