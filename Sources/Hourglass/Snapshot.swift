import AppKit
import SwiftUI

/// `Hourglass --snapshot <dir>` renders island states to PNG (dev aid, no screen
/// recording permission needed), then exits. Uses an in-memory day, nothing is saved.
@MainActor
enum Snapshot {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settings = Settings()
        let notch = NSScreen.screens.map(\.islandGeometry).first(where: \.hasNotch)
            ?? IslandGeometry(hasNotch: true, notchWidth: 185, barHeight: 32)
        let pill = IslandGeometry(hasNotch: false, notchWidth: 0, barHeight: 24)

        func meeting(_ title: String, inHours h: Double, length: Double, hourLength: TimeInterval) -> Meeting {
            let start = Date().addingTimeInterval(h * hourLength)
            return Meeting(id: title, title: title, start: start, end: start.addingTimeInterval(length * hourLength))
        }

        typealias Scenario = (name: String, mode: IslandMode, body: CGFloat, setup: (WorkDay) -> Void)
        let plan = ["Inbox + reviews", "Onboarding flow", "", "", "Lunch", "Bug bash", "", "Docs", "", "Wrap up"]
        let scenarios: [Scenario] = [
            ("01-compact", .compact, 0, { $0.debugState(hoursAgo: 6.4) }),
            ("02-compact-paused", .compact, 0, { $0.debugState(hoursAgo: 4.2, pausedFor: 0.3) }),
            ("03-compact-final-hour", .compact, 0, { $0.debugState(hoursAgo: 9.4) }),
            ("04-banner-meeting", .banner, 34, { d in
                d.debugState(hoursAgo: 3.5, alert: IslandAlert(style: .banner, tint: .info, symbol: "calendar",
                                                               headline: "Design review in 5 min", tagline: "Wrap up your current thought."))
            }),
            ("05-expanded-running", .expanded, 0, { d in
                d.debugState(hoursAgo: 3.3, configure: { $0.oneThing = "Ship the onboarding flow"; $0.plan = plan },
                             meetings: [meeting("Standup", inHours: -3.0, length: 0.25, hourLength: d.hourLength),
                                        meeting("Design review", inHours: 1.2, length: 0.75, hourLength: d.hourLength)])
            }),
            ("06-expanded-paused", .expanded, 0, { $0.debugState(hoursAgo: 4.2, pausedFor: 0.4) }),
            ("07-expanded-idle", .expanded, 0, { $0.debugState(hoursAgo: nil) }),
            ("08-alert-start", .alert, 164, { d in
                d.debugState(hoursAgo: 0.001)
                d.debugState(hoursAgo: nil, alert: IslandAlert(tint: .calm, eyebrow: "DAY STARTED · ENDS 8:00 PM · 4-DAY STREAK",
                                                               headline: "10 HOURS. GO.", input: .oneThing, sound: nil))
            }),
            ("09-alert-checkin", .alert, 164, { d in
                d.debugState(hoursAgo: 3.01, configure: { $0.plan = plan })
                d.debugState(hoursAgo: nil, alert: d.hourlyAlert(mark: 3, total: 10))
            }),
            ("10-alert-shipped", .alert, 150, { d in
                d.debugState(hoursAgo: 10.01, configure: { $0.oneThing = "Ship the onboarding flow" })
                d.debugState(hoursAgo: nil, alert: IslandAlert(tint: .calm, eyebrow: "8:00 PM", headline: "10 HOURS DONE",
                                                               tagline: "Did you ship: Ship the onboarding flow?", input: .shipped))
            }),
            ("11-alert-winddown", .alert, 140 + CGFloat(settings.windDownItems.count) * 24, { d in
                d.debugState(hoursAgo: 9.5, configure: { $0.windDownDone = [settings.windDownItems.first ?? ""] })
                d.debugState(hoursAgo: nil, alert: d.windDownAlert())
            }),
        ]

        for (prefix, geometry) in [("notch", notch), ("pill", pill)] {
            for s in scenarios {
                if prefix == "pill" && !["01-compact", "05-expanded-running", "09-alert-checkin"].contains(s.name) { continue }
                let day = WorkDay(settings: settings, demo: true)
                s.setup(day)
                let state = IslandState(geometry: geometry)
                state.mode = s.mode
                state.body = s.mode == .expanded ? IslandController.expandedBody(day: day) : s.body
                let height = geometry.size(for: s.mode, body: state.body).height + 40
                let view = IslandView(day: day, settings: settings, state: state)
                    .frame(width: geometry.panelWidth, height: height)
                    .background(LinearGradient(colors: [Color(white: 0.78), Color(white: 0.9)], startPoint: .top, endPoint: .bottom))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
                try? png.write(to: dir.appendingPathComponent("\(prefix)-\(s.name).png"))
            }
        }
        print("notch geometry: \(notch)")
    }
}
