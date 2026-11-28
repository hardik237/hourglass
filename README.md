# Hourglass

A 10-hour work-day countdown for the Mac that lives in the notch, like a Dynamic Island.

<p align="center"><img src="docs/demo.gif" alt="Hourglass demo: the notch island at day start, the halfway check-in, the final hour and day done" width="600"></p>

- **Compact island** around the notch: a draining ring on the left, time left on the right.
  Green, then amber after the halfway mark, then pulsing red in the final hour.
- **Hover the notch** to open it: countdown with falling sand, your One Thing, the hour bar
  (meetings marked in blue), what's planned now/next, active time and focus time left.
- **Every hour** the island pops open with a sound and a check-in box: "7 HOURS LEFT".
- **Menu bar** countdown with quick actions; everything else lives in **Settings… (⌘,)**.
- Screens without a notch (external displays) get a small pill at the top centre.

## Features (each has its own switch in Settings)

| Tab | Feature | Default |
|---|---|---|
| Focus | Hourly check-ins: type what you got done when each hour alert pops | on |
| Focus | The One Thing: set at day start, shown in the island, "Did you ship it?" at the end | on |
| Focus | Hour plan: plan each hour (menu → Plan Today…); island shows now / next | on |
| Focus | Streaks & history: heatmap, streaks, average start, this week (menu → History…) | on |
| Awareness | Calendar: next meeting, heads-up banner, meeting marks, hold alerts during meetings | on |
| Awareness | App activity: time per app per hour (names only, stored locally) | on |
| Awareness | Idle detection: away-from-keyboard time, "Active 5h 12m" | on |
| Awareness | Distraction nudges for apps you pick | off |
| Urgency | Trackpad haptic taps on each alert | on |
| Urgency | Red screen-edge glow through the final hour | on |
| Urgency | Spoken alerts ("Seven hours left") | off |
| Urgency | Falling-sand hourglass in the open island | on |
| Urgency | Wind-down checklist + tomorrow's first task, 30 min before the end | on |
| Structure | Sprints (50/10 by default) with break banners | off |
| Structure | Lunch pause, auto-resumes after 60 min, pushes the end time back | on |
| Structure | Break nudges: eyes 20-20-20, stand, water | off |
| Recap | End-of-day recap and standup draft written by Claude | on (needs an API key) |

The recap sends the day's check-ins, One Thing, plan, app totals, meeting titles and your git
commit messages (repos under `~/data/projects` by default) to the Anthropic API using your key,
stored in the macOS Keychain. Recaps are saved as Markdown in
`~/Library/Application Support/Hourglass/recaps/`.

## Data

One JSON file per day in `~/Library/Application Support/Hourglass/days/`.

## Build & install

Needs only the Xcode Command Line Tools (no Xcode).

```bash
./build.sh install   # build, copy to ~/Applications, launch
./build.sh demo      # preview: a whole 10-hour day in 2 minutes (nothing saved)
./build.sh           # just build build/Hourglass.app
.build/release/Hourglass --snapshot /tmp/snaps   # render island states to PNGs
```

`build.sh` signs with your Apple Development certificate when there is one, so macOS keeps the
Calendar and Keychain permissions across rebuilds.

Note: with the Command Line Tools toolchain, SwiftUI's `@State` macro isn't available, so views
keep local state in small `ObservableObject`s instead.

## How the day starts

Settings → General → **Auto-start**:
- **At a fixed time** (default 10:00 AM, weekdays). If the Mac was asleep or locked then, it starts
  when you're back, still counted from 10:00.
- **When I log in or unlock**: the first login/unlock of the day (between 5 AM and 4 PM).
- **Off**: start it from the menu or by hovering the notch.

One day per day. Alerts are held while the screen is locked, while paused, and (optionally)
during meetings, then shown when you're back.

## Files

- `WorkDay.swift`: the engine (timer, alerts, pauses, sprints, nudges, activity tracking)
- `DayRecord.swift`: per-day data, storage, history stats
- `Island.swift` / `IslandViews.swift`: notch panel, hover handling, edge glow, SwiftUI views
- `Windows.swift`: Settings, Plan Today, History, Recap windows
- `Services.swift`: calendar, haptics, idle time, git scanning, Keychain, Claude API client
- `StatusMenu.swift`, `Settings.swift`, `Snapshot.swift`, `main.swift`

## License

MIT. See [LICENSE](LICENSE).
