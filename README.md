# WattBar

Ultra-lightweight macOS menu bar utility written in pure Swift + AppKit + IOKit that displays live battery charging (`+44.8W`) and discharging (`-12.3W`) wattage with minimal CPU and RAM usage.

## Efficiency Architecture

- **Pure AppKit, no SwiftUI / Combine**: Avoids SwiftUI runtime and view-graph memory overhead.
- **Real-time `AppleSMC` polling (zero heap allocations)**: Background ticks read live hardware voltage (`B0AV`), current (`B0AC` / `B0IV`), and adapter input power (`PDTR`) directly from `AppleSMC` using stack-allocated 80-byte structs — updating every second instead of waiting on `AppleSmartBattery`'s ~60-second IORegistry cache.
- **Persistent `AppleSmartBattery` fallback & lazy dropdown details**: Battery percentage, time remaining, rated adapter wattage, health, cycle count, and temperature are only queried when you click the menu bar item (`NSMenuDelegate.menuNeedsUpdate`).
- **Zero unnecessary redraws**: Caches the last rendered menu bar string and skips updating `NSStatusItem` when the wattage text is unchanged.
- **Pure ASCII menu bar text**: Uses monospaced-digit system font with `+` / `-` / `W` (no color emojis, avoiding mapping the Apple Color Emoji font atlas into RAM).
- **Coalesced timer + sleep gating**: Uses `DispatchSourceTimer` with generous OS leeway, pauses completely on system or display sleep (`screensDidSleepNotification`), and updates instantly on charger plug/unplug via `IOPSNotificationCreateRunLoopSource`.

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

To regenerate the app icon (`Resources/AppIcon.icns`):
```bash
./scripts/generate-icon.swift
```
