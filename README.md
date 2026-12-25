<p align="center">
  <img src="assets/app-icon.png" width="128" height="128" alt="WattBar App Icon" />
</p>

<h1 align="center">WattBar</h1>

<p align="center">
  Ultra-lightweight macOS menu bar utility written in Swift with AppKit, IOKit, and a small C interface that displays live battery charging (<code>+44.8W</code>) and discharging (<code>-12.3W</code>) wattage with minimal CPU and RAM usage.
</p>

## What’s new in 1.1

WattBar’s new icon pairs a white lightning bolt and power gauge with a black glass tile. The menu bar still shows live wattage, so you can see at a glance whether your Mac is charging or drawing battery power.

## Preview

<table>
  <tr>
    <td align="center" width="50%">
      <img src="assets/preview-charging.png" alt="WattBar charging in the macOS menu bar and dropdown" />
      <br />
      <sub><strong>Charging</strong> — live battery charge rate, adapter input, and system load</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/preview-discharging.png" alt="WattBar discharging in the macOS menu bar and dropdown" />
      <br />
      <sub><strong>Discharging</strong> — live power draw, time remaining, and battery health</sub>
    </td>
  </tr>
</table>

## Features

- **Live menu bar wattage**: Shows signed battery power at a glance (`+44.8W` charging, `-12.3W` discharging, `0.0W` idle).
- **On-demand power telemetry**: Click the menu bar readout to inspect voltage & current, live adapter input wattage, system load, battery percentage & time remaining, connected power adapter details, battery health, cycle count, and temperature.
- **Configurable polling & reading modes**: Choose refresh intervals from `1 second` to `30 seconds` (`5 seconds` default) and switch between **Instantaneous** and **Average** (rolling mean of up to the last 60 seconds) current readings. If neither reading is available, WattBar shows `--W`.
- **Native Launch at Login**: Toggle automatic startup directly from the menu bar dropdown when running `WattBar.app`.

## Efficiency Architecture

- **Pure AppKit, no SwiftUI / Combine**: Avoids SwiftUI runtime and view-graph memory overhead.
- **AppleSMC polling**: WattBar reads voltage (`B0AV`), current (`B0AC` / `B0IV`), and adapter input power (`PDTR`) at the selected interval using fixed-size 80-byte request and response structures. If input is negligible or unavailable, it checks the battery registry for a connected adapter.
- **Persistent `AppleSmartBattery` fallback & lazy dropdown details**: Battery percentage, time remaining, rated adapter wattage, health, cycle count, and temperature are only queried when you click the menu bar item (`NSMenuDelegate.menuNeedsUpdate`).
- **Zero unnecessary redraws**: Caches the last rendered menu bar string and skips updating `NSStatusItem` when the wattage text is unchanged.
- **Pure ASCII menu bar text**: Uses monospaced-digit system font with `+` / `-` / `W` (no color emojis, avoiding mapping the Apple Color Emoji font atlas into RAM).
- **Coalesced timer + sleep gating**: Uses `DispatchSourceTimer` with generous OS leeway, pauses completely on system or display sleep (`screensDidSleepNotification`), and updates instantly on charger plug/unplug via `IOPSNotificationCreateRunLoopSource`.

## Requirements

- macOS 13.0 (Ventura) or later
- Swift 6.0+ (for building from source)

## Build & Run

### Run tests
```bash
swift test
```

### Build `.app` bundle
```bash
./scripts/build-app.sh
open build/WattBar.app
```

### Install to `/Applications`
```bash
cp -R build/WattBar.app /Applications/
open /Applications/WattBar.app
```

Once running from `WattBar.app`, you can enable **Launch at Login** directly from the menu bar dropdown.

### Package Release (`.zip` & `.dmg`)
```bash
./scripts/package-release.sh
```

For signed & notarized distribution with a Developer ID certificate:
```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notarytool-profile" \
./scripts/package-release.sh
```

Regenerate the app icon (`Resources/AppIcon.icns`) and README preview (`assets/app-icon.png`) together.
```bash
./scripts/generate-icon.swift
```
