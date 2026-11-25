import SwiftUI

enum Palette {
    static let calm = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let warning = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let critical = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let info = Color(red: 0.38, green: 0.62, blue: 1.0)
    static let rest = Color(red: 0.30, green: 0.80, blue: 0.85)

    static func color(_ urgency: Urgency) -> Color {
        switch urgency {
        case .calm: return calm
        case .warning: return warning
        case .critical, .over: return critical
        }
    }

    @MainActor static func color(_ tint: AlertTint, day: WorkDay) -> Color {
        switch tint {
        case .urgency: return color(day.urgency)
        case .calm: return calm
        case .info: return info
        case .rest: return rest
        case .warning: return warning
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
        let size = g.size(for: mode, body: state.body)
        let top = g.topRadius(for: mode)
        let open = mode == .expanded || mode == .alert || mode == .banner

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
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: state.body)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func content(_ mode: IslandMode, _ g: IslandGeometry) -> some View {
        switch mode {
        case .hidden:
            Color.clear
        case .compact:
            CompactContent(day: day, geometry: g).transition(.opacity)
        case .banner:
            BannerContent(day: day, geometry: g).transition(.opacity)
        case .expanded:
            ExpandedContent(day: day, settings: settings, geometry: g).transition(.opacity)
        case .alert:
            AlertContent(day: day, settings: settings, geometry: g).transition(.opacity)
        }
    }
}

// MARK: - Pieces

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

/// One segment per hour; meetings are drawn as thin marks above it.
struct HourBar: View {
    let hours: Int
    let elapsed: Double
    let tint: Color
    var marks: [ClosedRange<Double>] = []

    var body: some View {
        let count = max(hours, 1)
        VStack(spacing: 3) {
            if !marks.isEmpty {
                GeometryReader { geo in
                    let spacing: CGFloat = 4
                    let segment = (geo.size.width - spacing * CGFloat(count - 1)) / CGFloat(count)
                    let x: (Double) -> CGFloat = { h in
                        let whole = min(Double(count - 1), floor(h))
                        return CGFloat(whole) * (segment + spacing) + CGFloat(h - whole) * segment
                    }
                    ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                        Capsule()
                            .fill(Palette.info.opacity(0.9))
                            .frame(width: max(3, x(m.upperBound) - x(m.lowerBound)), height: 3)
                            .offset(x: x(m.lowerBound))
                    }
                }
                .frame(height: 3)
            }
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { i in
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
}

/// A tiny hourglass: sand drains from the top bulb into the bottom one.
struct SandGlass: View {
    let fraction: Double
    let tint: Color
    let flowing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !flowing)) { context in
            Canvas { g, size in
                let w = size.width, h = size.height, mid = h / 2
                let neck: CGFloat = 2.5
                let f = min(max(fraction, 0), 1)
                func halfWidth(_ y: CGFloat) -> CGFloat {
                    // Bulb width shrinks linearly to the neck at the middle.
                    let d = abs(y - mid) / mid
                    return neck / 2 + (w / 2 - neck / 2) * d
                }
                var glass = Path()
                glass.move(to: CGPoint(x: 0, y: 0))
                glass.addLine(to: CGPoint(x: w, y: 0))
                glass.addLine(to: CGPoint(x: w / 2 + neck / 2, y: mid))
                glass.addLine(to: CGPoint(x: w, y: h))
                glass.addLine(to: CGPoint(x: 0, y: h))
                glass.addLine(to: CGPoint(x: w / 2 - neck / 2, y: mid))
                glass.closeSubpath()

                // Top bulb: sand from its surface down to the neck.
                if f > 0 {
                    let surface = mid * (1 - CGFloat(sqrt(f)))
                    var top = Path()
                    top.move(to: CGPoint(x: w / 2 - halfWidth(surface), y: surface))
                    top.addLine(to: CGPoint(x: w / 2 + halfWidth(surface), y: surface))
                    top.addLine(to: CGPoint(x: w / 2 + neck / 2, y: mid))
                    top.addLine(to: CGPoint(x: w / 2 - neck / 2, y: mid))
                    top.closeSubpath()
                    g.fill(top, with: .color(tint))
                }
                // Bottom bulb: a pile that grows with elapsed time.
                let pile = (h - mid) * CGFloat(sqrt(1 - f))
                if pile > 0.5 {
                    let y = h - pile
                    var bottom = Path()
                    bottom.move(to: CGPoint(x: 0, y: h))
                    bottom.addLine(to: CGPoint(x: w, y: h))
                    bottom.addLine(to: CGPoint(x: w / 2 + halfWidth(y), y: y + 1.5))
                    bottom.addQuadCurve(to: CGPoint(x: w / 2 - halfWidth(y), y: y + 1.5), control: CGPoint(x: w / 2, y: y - 2))
                    bottom.closeSubpath()
                    g.fill(bottom, with: .color(tint.opacity(0.85)))
                }
                // Falling grains.
                if flowing && f > 0 && f < 1 {
                    let t = context.date.timeIntervalSinceReferenceDate
                    let fall = (h - pile) - mid
                    for i in 0..<5 {
                        let phase = (t * 1.6 + Double(i) / 5).truncatingRemainder(dividingBy: 1)
                        let y = mid + CGFloat(phase) * fall
                        g.fill(Path(ellipseIn: CGRect(x: w / 2 - 0.9, y: y, width: 1.8, height: 1.8)), with: .color(tint))
                    }
                }
                g.stroke(glass, with: .color(.white.opacity(0.35)), lineWidth: 1)
            }
        }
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

struct PillButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.38 : 0.22)))
            .foregroundStyle(tint)
            .contentShape(Capsule())
    }
}

// MARK: - Compact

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
            .foregroundStyle(day.isPaused ? Color.white.opacity(0.45) : tint)
            .opacity(urgent && !day.pulse && !day.isPaused ? 0.5 : 1)
            .animation(.easeInOut(duration: 0.8), value: day.pulse)

        Group {
            if geometry.hasNotch {
                HStack(spacing: 0) {
                    leftWing(tint).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
                    Color.clear.frame(width: geometry.notchWidth)
                    label.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 12)
                }
            } else {
                HStack(spacing: 8) { leftWing(tint); label }.frame(maxWidth: .infinity)
            }
        }
        .frame(height: geometry.barHeight)
    }

    @ViewBuilder
    private func leftWing(_ tint: Color) -> some View {
        if day.isPaused {
            status("pause.fill", Fmt.hm(day.pauseElapsed), Palette.info)
        } else if let sprint = day.sprint, sprint.onBreak {
            status("cup.and.saucer.fill", Fmt.hm(sprint.left), Palette.rest)
        } else {
            ProgressRing(fraction: day.phase == .overtime ? 1 : day.fractionRemaining, tint: tint)
        }
    }

    private func status(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            Text(text).font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .foregroundStyle(color)
    }
}

// MARK: - Banner

struct BannerContent: View {
    @ObservedObject var day: WorkDay
    let geometry: IslandGeometry

    var body: some View {
        let alert = day.alert
        let tint = Palette.color(alert?.tint ?? .info, day: day)
        VStack(spacing: 0) {
            CompactContent(day: day, geometry: geometry)
            HStack(spacing: 8) {
                Image(systemName: alert?.symbol ?? "bell.fill").foregroundStyle(tint)
                Text(alert?.headline ?? "").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                Text(alert?.tagline ?? "").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.white.opacity(0.6))
                Spacer(minLength: 0)
            }
            .lineLimit(1)
            .padding(.horizontal, 22)
            .frame(height: 30)
        }
    }
}

// MARK: - Expanded (hover)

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
                if day.isPaused {
                    paused
                } else {
                    switch day.phase {
                    case .running: running(tint)
                    case .overtime: overtime
                    case .idle: idle
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var secondary: Color { Color.white.opacity(0.55) }

    private func running(_ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 12) {
                if settings.sandAnimation {
                    SandGlass(fraction: day.fractionRemaining, tint: tint, flowing: true).frame(width: 20, height: 34)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Fmt.hms(day.remaining))
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                    Text("left").font(.system(size: 13, weight: .medium)).foregroundStyle(secondary)
                }
                Spacer(minLength: 0)
                if settings.pauseEnabled {
                    Button { day.pause() } label: { Label("Pause", systemImage: "pause.fill") }
                        .buttonStyle(PillButtonStyle(tint: Palette.info))
                }
            }
            if let one = day.oneThingText {
                Label(one, systemImage: "scope")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .lineLimit(1)
            }
            HourBar(hours: day.totalHours, elapsed: day.hoursElapsed, tint: tint, marks: day.meetingMarks)
            HStack(spacing: 6) {
                Text(planLine).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(day.hoursDone) of \(day.totalHours) h")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(secondary)
            let status = day.statusLine
            if !status.isEmpty {
                Text(status).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.4)).lineLimit(1)
            }
        }
    }

    private var planLine: String {
        if let sprint = day.sprint {
            return sprint.onBreak ? "Sprint break · \(Fmt.hm(sprint.left)) left" : "Sprint · \(Fmt.hm(sprint.left)) to break"
        }
        if let now = day.planNow {
            if let next = day.planNext { return "Now: \(Fmt.truncate(now, 22)) → \(Fmt.clock(next.time)) \(Fmt.truncate(next.text, 18))" }
            return "Now: \(Fmt.truncate(now, 40))"
        }
        return day.nextCheckIn.map { "Next check-in at \(Fmt.clock($0))" } ?? ""
    }

    private var paused: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "pause.circle.fill").font(.system(size: 26)).foregroundStyle(Palette.info)
                Text(Fmt.ms(day.pauseElapsed))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Palette.info)
                Text("on break").font(.system(size: 13, weight: .medium)).foregroundStyle(secondary)
                Spacer(minLength: 0)
                Button { day.resume() } label: { Label("Resume", systemImage: "play.fill") }
                    .buttonStyle(PillButtonStyle(tint: Palette.calm))
            }
            if let resume = day.pauseResumesAt {
                Text("Auto-resumes at \(Fmt.clock(resume)) · \(Fmt.hms(day.remaining)) left when you're back")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(secondary)
            }
            Text(settings.pauseExtendsDay ? "Your end time moves back while you're paused." : "The day keeps counting while you're paused.")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.4))
        }
    }

    private var overtime: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("+" + Fmt.hms(day.overtime))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Palette.critical)
                Text("over").font(.system(size: 13, weight: .medium)).foregroundStyle(secondary)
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
                .foregroundStyle(secondary)
            if let one = day.oneThingText {
                Label(one, systemImage: "scope").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8)).lineLimit(1)
            }
            Spacer(minLength: 6).frame(maxHeight: 14)
            Button {
                day.startNow()
            } label: {
                Label("Start \(settings.dayHours)-hour day now", systemImage: "play.fill")
            }
            .buttonStyle(PillButtonStyle(tint: Palette.calm))
        }
    }
}

// MARK: - Alerts

struct AlertContent: View {
    @ObservedObject var day: WorkDay
    @ObservedObject var settings: Settings
    let geometry: IslandGeometry
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let alert = day.alert
        let tint = Palette.color(alert?.tint ?? .urgency, day: day)
        let input = alert?.input ?? .none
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
                    .lineLimit(1)
                Text(alert?.headline ?? "")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if input != .windDown, day.phase != .idle {
                    HourBar(hours: day.totalHours, elapsed: day.hoursElapsed, tint: tint)
                }
                if let tagline = alert?.tagline, !tagline.isEmpty {
                    Text(tagline)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                }
                inputView(input, tint: tint)
            }
            .padding(.horizontal, 22)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .contentShape(Rectangle())
        .onTapGesture { if input == .none { day.dismissAlert() } }
        .onChange(of: fieldFocused) { _, focused in day.inputFocused = focused }
        .onAppear {
            if alert?.autoFocus == true { DispatchQueue.main.async { fieldFocused = true } }
        }
    }

    @ViewBuilder
    private func inputView(_ input: AlertInput, tint: Color) -> some View {
        switch input {
        case .none:
            EmptyView()
        case .oneThing:
            field("What's the one thing for today?", tint: tint)
            hint(extra: settings.hourPlan ? AnyView(Button("Plan hours…") { day.dismissAlert(); day.openPlanner?() }
                .buttonStyle(.plain).foregroundStyle(tint)) : nil)
        case .checkIn(let hour):
            field("What did you get done in hour \(hour)?", tint: tint)
            hint(extra: nil)
        case .shipped:
            HStack(spacing: 8) {
                Button { day.answerShipped(true) } label: { Label("Shipped it", systemImage: "checkmark") }
                    .buttonStyle(PillButtonStyle(tint: Palette.calm))
                Button { day.answerShipped(false) } label: { Text("Not yet") }
                    .buttonStyle(PillButtonStyle(tint: Color.white.opacity(0.8)))
            }
            .padding(.top, 2)
        case .windDown:
            VStack(alignment: .leading, spacing: 4) {
                ForEach(settings.windDownItems, id: \.self) { item in
                    let done = day.record?.windDownDone.contains(item) == true
                    Button { day.toggleWindDownItem(item) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(done ? Palette.calm : Color.white.opacity(0.5))
                            Text(item).strikethrough(done).foregroundStyle(Color.white.opacity(done ? 0.5 : 0.9))
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(height: 20)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            field("Tomorrow's first task", tint: tint)
            hint(extra: nil, submitLabel: "Done")
        }
    }

    private func field(_ placeholder: String, tint: Color) -> some View {
        TextField(placeholder, text: $day.draft)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(fieldFocused ? 0.14 : 0.09)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(fieldFocused ? tint.opacity(0.7) : .clear, lineWidth: 1))
            .focused($fieldFocused)
            .onSubmit { day.submitAlert() }
            .onExitCommand { day.dismissAlert() }
            .padding(.top, 2)
    }

    private func hint(extra: AnyView?, submitLabel: String = "Save") -> some View {
        HStack(spacing: 10) {
            Text(fieldFocused ? "↩ \(submitLabel.lowercased()) · esc skip" : "Click to type")
                .foregroundStyle(Color.white.opacity(0.4))
            Spacer(minLength: 0)
            if let extra { extra }
            Button("Skip") { day.dismissAlert() }.buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.55))
            Button(submitLabel) { day.submitAlert() }.buttonStyle(.plain).foregroundStyle(Palette.calm)
        }
        .font(.system(size: 11, weight: .semibold))
    }
}
