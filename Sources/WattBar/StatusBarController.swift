import AppKit
import CoreFoundation
import Foundation
import IOKit.ps
import WattBarCore

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private let reader: BatteryReader
    private let preferences: Preferences

    private let titleAttributes: [NSAttributedString.Key: Any]
    private var lastRenderedTitle: String = ""

    private nonisolated(unsafe) var timer: DispatchSourceTimer?
    private var powerTransitionWorkItems: [DispatchWorkItem] = []
    private var isSystemAsleep = false
    private var isScreenAsleep = false
    private var isPausedForSleep: Bool { isSystemAsleep || isScreenAsleep }
    private var lastExternalConnected: Bool?
    private nonisolated(unsafe) var powerSourceRunLoopSource: CFRunLoopSource?

    // Menu items reused in place to minimize allocations when opening the menu.
    private let statusHeaderItem = NSMenuItem(title: "Reading battery…", action: nil, keyEquivalent: "")
    private let powerDetailItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let systemPowerDetailItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let chargeDetailItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let adapterDetailItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let healthDetailItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let infoSeparator = NSMenuItem.separator()
    private let intervalMenuItem = NSMenuItem(title: "Refresh Interval", action: nil, keyEquivalent: "")
    private let modeMenuItem = NSMenuItem(title: "Current Reading", action: nil, keyEquivalent: "")
    private let launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    private let quitSeparator = NSMenuItem.separator()
    private let quitItem = NSMenuItem(title: "Quit WattBar", action: #selector(quitApp), keyEquivalent: "q")

    override init() {
        self.reader = BatteryReader()
        self.preferences = Preferences()
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.menu = NSMenu()

        let menuBarPointSize = NSFont.menuBarFont(ofSize: 0).pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: menuBarPointSize, weight: .regular)
        self.titleAttributes = [.font: font]

        super.init()

        configureMenu()
        statusItem.menu = menu

        lastExternalConnected = reader.isExternalPowerConnected()
        registerPowerSourceNotifications()
        registerSleepWakeNotifications()
        updateCompactDisplay()
        startTimer()
    }

    deinit {
        timer?.cancel()
        timer = nil
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerSourceRunLoopSource = nil
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func shutdown() {
        stopTimer()
        cancelPowerTransitionRefreshes()
        unregisterPowerSourceNotifications()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    // MARK: - Menu Setup

    private func configureMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        for item in [
            statusHeaderItem,
            powerDetailItem,
            systemPowerDetailItem,
            chargeDetailItem,
            adapterDetailItem,
            healthDetailItem
        ] {
            item.isEnabled = false
        }

        // Refresh interval submenu
        let intervalSubmenu = NSMenu()
        for interval in RefreshInterval.allCases {
            let item = NSMenuItem(
                title: interval.label,
                action: #selector(selectRefreshInterval(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = interval.rawValue
            intervalSubmenu.addItem(item)
        }
        intervalMenuItem.submenu = intervalSubmenu

        // Reading mode submenu
        let modeSubmenu = NSMenu()
        let instantItem = NSMenuItem(
            title: "Instantaneous",
            action: #selector(selectInstantMode),
            keyEquivalent: ""
        )
        instantItem.target = self
        instantItem.tag = 1

        let smoothedItem = NSMenuItem(
            title: "Average",
            action: #selector(selectSmoothedMode),
            keyEquivalent: ""
        )
        smoothedItem.target = self
        smoothedItem.tag = 0

        modeSubmenu.addItem(instantItem)
        modeSubmenu.addItem(smoothedItem)
        modeMenuItem.submenu = modeSubmenu

        launchAtLoginItem.target = self
        quitItem.target = self

        menu.addItem(statusHeaderItem)
        menu.addItem(powerDetailItem)
        menu.addItem(systemPowerDetailItem)
        menu.addItem(chargeDetailItem)
        menu.addItem(adapterDetailItem)
        menu.addItem(healthDetailItem)
        menu.addItem(infoSeparator)
        menu.addItem(intervalMenuItem)
        menu.addItem(modeMenuItem)
        menu.addItem(launchAtLoginItem)
        menu.addItem(quitSeparator)
        menu.addItem(quitItem)
    }

    // MARK: - NSMenuDelegate (Lazy Detail Refresh)

    func menuNeedsUpdate(_ menu: NSMenu) {
        // User interaction proves both system and display are awake; self-heal if a wake
        // notification was missed by macOS (e.g., external display or KVM transitions).
        if isPausedForSleep || timer == nil {
            isSystemAsleep = false
            isScreenAsleep = false
            startTimer()
        }

        autoreleasepool {
            populateDetailedMenuItems()
            syncPreferenceCheckmarks()
        }
    }

    private func populateDetailedMenuItems() {
        guard let details = reader.readDetailed(useInstantCurrent: preferences.useInstantCurrent) else {
            renderTitle("--W")
            statusHeaderItem.title = "Battery Reading Unavailable"
            powerDetailItem.isHidden = true
            systemPowerDetailItem.isHidden = true
            chargeDetailItem.isHidden = true
            adapterDetailItem.isHidden = true
            healthDetailItem.isHidden = true
            return
        }

        // Also keep the menu bar string fresh when opening the menu.
        renderTitle(WattFormatter.menuBarTitle(for: details.compact))

        statusHeaderItem.title = WattFormatter.statusDescription(for: details)

        powerDetailItem.title = WattFormatter.voltageAndCurrent(for: details.compact)
        powerDetailItem.isHidden = false

        var systemPowerParts: [String] = []
        if let adapterIn = details.adapterInputWatts, adapterIn > 0.05 {
            systemPowerParts.append("Adapter In: \(WattFormatter.wattsOneDecimal(adapterIn))")
        }
        if let sysLoad = details.systemLoadWatts, sysLoad > 0.05 {
            systemPowerParts.append("System Load: \(WattFormatter.wattsOneDecimal(sysLoad))")
        }
        if systemPowerParts.isEmpty {
            systemPowerDetailItem.isHidden = true
        } else {
            systemPowerDetailItem.title = systemPowerParts.joined(separator: "  ·  ")
            systemPowerDetailItem.isHidden = false
        }

        var chargeParts: [String] = []
        if let pct = details.percentage {
            chargeParts.append("Battery: \(pct)%")
        }
        if let mins = details.timeRemainingMinutes {
            let suffix = details.compact.direction == .charging ? "to full" : "remaining"
            chargeParts.append("\(WattFormatter.durationString(minutes: mins)) \(suffix)")
        }
        if chargeParts.isEmpty {
            chargeDetailItem.isHidden = true
        } else {
            chargeDetailItem.title = chargeParts.joined(separator: "  ·  ")
            chargeDetailItem.isHidden = false
        }

        if details.compact.externalConnected {
            adapterDetailItem.title = WattFormatter.adapterDescription(
                watts: details.adapterWatts,
                name: details.adapterName
            )
            adapterDetailItem.isHidden = false
        } else {
            adapterDetailItem.isHidden = true
        }

        var healthParts: [String] = []
        if let health = details.healthPercent {
            healthParts.append("Health: \(health)%")
        }
        if let cycles = details.cycleCount {
            healthParts.append("Cycles: \(cycles)")
        }
        if let temp = details.temperatureCelsius {
            let roundedTenths = Int((temp * 10.0).rounded())
            healthParts.append("\(roundedTenths / 10).\(roundedTenths % 10)°C")
        }
        if healthParts.isEmpty {
            healthDetailItem.isHidden = true
        } else {
            healthDetailItem.title = healthParts.joined(separator: "  ·  ")
            healthDetailItem.isHidden = false
        }
    }

    private func syncPreferenceCheckmarks() {
        let currentInterval = preferences.refreshInterval.rawValue
        if let items = intervalMenuItem.submenu?.items {
            for item in items {
                item.state = (item.tag == currentInterval) ? .on : .off
            }
        }

        let isInstant = preferences.useInstantCurrent
        if let items = modeMenuItem.submenu?.items {
            for item in items {
                item.state = ((item.tag == 1) == isInstant) ? .on : .off
            }
        }

        switch preferences.launchAtLoginState {
        case .unavailable:
            launchAtLoginItem.title = "Launch at Login (Requires .app)"
            launchAtLoginItem.isEnabled = false
            launchAtLoginItem.state = .off
        case .disabled:
            launchAtLoginItem.title = "Launch at Login"
            launchAtLoginItem.isEnabled = true
            launchAtLoginItem.state = .off
        case .enabled:
            launchAtLoginItem.title = "Launch at Login"
            launchAtLoginItem.isEnabled = true
            launchAtLoginItem.state = .on
        case .requiresApproval:
            launchAtLoginItem.title = "Launch at Login (Approve in Settings…)"
            launchAtLoginItem.isEnabled = true
            launchAtLoginItem.state = .mixed
        }
    }

    // MARK: - Polling (Coalesced & Minimal Allocation)

    private func startTimer() {
        stopTimer()
        guard !isPausedForSleep else { return }

        let interval = preferences.refreshInterval
        let source = DispatchSource.makeTimerSource(flags: [], queue: .main)
        source.schedule(
            deadline: .now() + .seconds(interval.rawValue),
            repeating: .seconds(interval.rawValue),
            leeway: .milliseconds(interval.leewayMilliseconds)
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.updateCompactDisplay()
            }
        }
        source.resume()
        timer = source
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func updateCompactDisplay() {
        autoreleasepool {
            guard let reading = reader.readCompact(useInstantCurrent: preferences.useInstantCurrent) else {
                renderTitle("--W")
                return
            }
            renderTitle(WattFormatter.menuBarTitle(for: reading))
        }
    }

    private func renderTitle(_ newTitle: String) {
        guard let button = statusItem.button else { return }
        // Avoid AppKit layout/WindowServer redraws when the text has not changed.
        guard newTitle != lastRenderedTitle else { return }
        lastRenderedTitle = newTitle
        button.attributedTitle = NSAttributedString(
            string: newTitle,
            attributes: titleAttributes
        )
    }

    // MARK: - Event-Driven Power & Sleep Observers

    private func registerPowerSourceNotifications() {
        let ptr = Unmanaged.passUnretained(self).toOpaque()

        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let controller = Unmanaged<StatusBarController>.fromOpaque(context).takeUnretainedValue()
                controller.handlePowerSourceChange()
            }
        }

        if let source = IOPSNotificationCreateRunLoopSource(callback, ptr)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = source
        }
    }

    private func unregisterPowerSourceNotifications() {
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerSourceRunLoopSource = nil
        }
    }

    private func handlePowerSourceChange() {
        guard !isPausedForSleep else { return }

        let currentExternal = reader.isExternalPowerConnected()
        let didTransitionPowerSource = (lastExternalConnected != currentExternal)
        lastExternalConnected = currentExternal

        updateCompactDisplay()

        // IOPS notifications fire on routine 1% battery drops and time-remaining updates too.
        // Only schedule the USB-PD ramp-up burst when external power actually attached or detached.
        guard didTransitionPowerSource else { return }

        // USB-PD chargers take ~1-4 seconds after attach to negotiate voltage and ramp up current.
        // Schedule brief one-shot follow-up reads so live charging speed appears immediately.
        cancelPowerTransitionRefreshes()
        for delay in [1.5, 3.5, 6.0] {
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isPausedForSleep else { return }
                    self.updateCompactDisplay()
                }
            }
            powerTransitionWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func cancelPowerTransitionRefreshes() {
        for item in powerTransitionWorkItems {
            item.cancel()
        }
        powerTransitionWorkItems.removeAll(keepingCapacity: true)
    }

    private func registerSleepWakeNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            self,
            selector: #selector(handleSystemSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleScreenSleep),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleScreenWake),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
    }

    private func pausePolling() {
        stopTimer()
        cancelPowerTransitionRefreshes()
    }

    private func resumePollingIfAwake() {
        guard !isPausedForSleep else { return }
        lastExternalConnected = reader.isExternalPowerConnected()
        updateCompactDisplay()
        if timer == nil {
            startTimer()
        }
    }

    @objc private func handleSystemSleep() {
        isSystemAsleep = true
        pausePolling()
    }

    @objc private func handleScreenSleep() {
        isScreenAsleep = true
        pausePolling()
    }

    @objc private func handleSystemWake() {
        isSystemAsleep = false
        reader.resetReconnectBackoff()
        resumePollingIfAwake()
    }

    @objc private func handleScreenWake() {
        isScreenAsleep = false
        isSystemAsleep = false
        reader.resetReconnectBackoff()
        resumePollingIfAwake()
    }

    // MARK: - Actions

    @objc private func selectRefreshInterval(_ sender: NSMenuItem) {
        guard let interval = RefreshInterval(rawValue: sender.tag) else { return }
        preferences.refreshInterval = interval
        isSystemAsleep = false
        isScreenAsleep = false
        startTimer()
    }

    @objc private func selectInstantMode() {
        preferences.useInstantCurrent = true
        updateCompactDisplay()
    }

    @objc private func selectSmoothedMode() {
        preferences.useInstantCurrent = false
        updateCompactDisplay()
    }

    @objc private func toggleLaunchAtLogin() {
        let currentState = preferences.launchAtLoginState
        if currentState == .requiresApproval {
            preferences.openLoginItemsSettings()
            return
        }

        let targetEnabled = (currentState != .enabled)
        do {
            let newState = try preferences.setLaunchAtLogin(targetEnabled)
            if newState == .requiresApproval {
                preferences.openLoginItemsSettings()
            }
        } catch {
            presentLaunchAtLoginError(error, enabling: targetEnabled)
        }
    }

    private func presentLaunchAtLoginError(_ error: Error, enabling: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = enabling
            ? "Could Not Enable Launch at Login"
            : "Could Not Disable Launch at Login"
        alert.informativeText = "\(error.localizedDescription)\n\nMake sure WattBar.app is installed in /Applications, or manage it in System Settings → General → Login Items."
        alert.addButton(withTitle: "Open Login Items")
        alert.addButton(withTitle: "OK")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            preferences.openLoginItemsSettings()
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
