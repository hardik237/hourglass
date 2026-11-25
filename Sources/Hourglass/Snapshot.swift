import AppKit
import SwiftUI

/// `Hourglass --snapshot <dir>` renders every island state to PNG (dev aid, no screen
/// recording permission needed), then exits.
@MainActor
enum Snapshot {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settings = Settings()
        let notch = NSScreen.screens.map(\.islandGeometry).first(where: \.hasNotch)
            ?? IslandGeometry(hasNotch: true, notchWidth: 185, barHeight: 32)
        let pill = IslandGeometry(hasNotch: false, notchWidth: 0, barHeight: 24)

        let scenarios: [(name: String, hoursAgo: Double?, mode: IslandMode)] = [
            ("1-compact-early", 1.3, .compact),
            ("2-compact-afternoon", 6.4, .compact),
            ("3-compact-final-hour", 9.4, .compact),
            ("4-expanded-running", 6.4, .expanded),
            ("5-expanded-idle", nil, .expanded),
            ("6-expanded-overtime", 10.3, .expanded),
            ("7-alert-hourly", 3.02, .alert),
            ("8-alert-final", 9.02, .alert),
        ]

        for (prefix, geometry) in [("notch", notch), ("pill", pill)] {
            for s in scenarios {
                let day = WorkDay(settings: settings, demo: true)
                day.debugState(hoursAgo: s.hoursAgo, alert: s.mode == .alert)
                let state = IslandState(geometry: geometry)
                state.mode = s.mode
                let size = geometry.panelSize
                let view = IslandView(day: day, settings: settings, state: state)
                    .frame(width: size.width, height: size.height)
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
