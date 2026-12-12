import Foundation
import ServiceManagement

enum RefreshInterval: Int, CaseIterable {
    case realtime = 1
    case fast = 2
    case balanced = 5
    case light = 10
    case ultraLight = 30

    var label: String {
        switch self {
        case .realtime: return "1 second"
        case .fast: return "2 seconds"
        case .balanced: return "5 seconds (Recommended)"
        case .light: return "10 seconds"
        case .ultraLight: return "30 seconds"
        }
    }

    var leewayMilliseconds: Int {
        switch self {
        case .realtime: return 200
        case .fast: return 500
        case .balanced: return 1_000
        case .light: return 2_000
        case .ultraLight: return 5_000
        }
    }
}

enum LaunchAtLoginState: Equatable {
    case unavailable
    case disabled
    case enabled
    case requiresApproval
}

@MainActor
final class Preferences {
    private enum Keys {
        static let refreshInterval = "WattBar.refreshIntervalSeconds"
        static let useInstantCurrent = "WattBar.useInstantCurrent"
    }

    private let defaults = UserDefaults.standard

    var refreshInterval: RefreshInterval {
        get {
            let stored = defaults.integer(forKey: Keys.refreshInterval)
            return RefreshInterval(rawValue: stored) ?? .balanced
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.refreshInterval)
        }
    }

    var useInstantCurrent: Bool {
        get {
            if defaults.object(forKey: Keys.useInstantCurrent) == nil {
                return true
            }
            return defaults.bool(forKey: Keys.useInstantCurrent)
        }
        set {
            defaults.set(newValue, forKey: Keys.useInstantCurrent)
        }
    }

    var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var launchAtLoginState: LaunchAtLoginState {
        guard isRunningFromAppBundle else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .disabled
        @unknown default:
            return .disabled
        }
    }

    @discardableResult
    func setLaunchAtLogin(_ enabled: Bool) throws -> LaunchAtLoginState {
        guard isRunningFromAppBundle else { return .unavailable }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
        return launchAtLoginState
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
