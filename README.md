# Hourglass

A 10-hour work-day countdown for the Mac that lives in the notch, like a Dynamic Island.

- **Compact island** around the notch: a draining ring on the left, time left on the right.
  Green, then amber after the halfway mark, then pulsing red in the final hour.
- **Hover the notch** to open it: a big H:MM:SS countdown, a 10-segment hour bar, the end time.
- **Every hour** the island pops open with a sound: "7 HOURS LEFT", plus a one-line nudge.
- **Menu bar** countdown (the hourglass icon drains too) with every setting in its menu.
- Screens without a notch (external displays) get a small pill at the top centre.

## Build & install

Needs only the Xcode Command Line Tools (no Xcode).

```bash
./build.sh install   # build, copy to ~/Applications, launch
./build.sh demo      # preview: a whole 10-hour day in 2 minutes (nothing saved)
./build.sh           # just build build/Hourglass.app
```

## How the day starts

Menu bar → **Auto-Start**:
- **At 10:00 AM** (default, weekdays). If the Mac was asleep or locked at 10:00, it starts
  the moment you're back, still counted from 10:00.
- **When I Log In or Unlock**: the first login/unlock of the day (between 5 AM and 4 PM).
- **Off**: start it from the menu or by hovering the notch.

One day per day: once today's day has started (or you ended it), it won't auto-start again.
Alerts are held while the screen is locked and shown when you unlock.

## Files

- `Sources/Hourglass/WorkDay.swift`: the timer engine (everything derives from the start time)
- `Sources/Hourglass/Island.swift`: notch panel, hover handling, SwiftUI island views
- `Sources/Hourglass/StatusMenu.swift`: menu bar item and settings menu
- `Sources/Hourglass/Settings.swift`: persisted preferences + formatting
