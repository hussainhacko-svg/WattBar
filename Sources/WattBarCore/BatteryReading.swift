import Foundation

public enum PowerDirection: Equatable, Sendable {
    case charging
    case discharging
    case idle
}

/// Minimal snapshot read on background ticks using only scalar IOKit properties.
public struct CompactBatteryReading: Equatable, Sendable {
    public let voltageMilliVolts: Int64
    public let amperageMilliAmps: Int64
    public let externalConnected: Bool
    public let isCharging: Bool

    public init(
        voltageMilliVolts: Int64,
        amperageMilliAmps: Int64,
        externalConnected: Bool,
        isCharging: Bool
    ) {
        self.voltageMilliVolts = voltageMilliVolts
        self.amperageMilliAmps = amperageMilliAmps
        self.externalConnected = externalConnected
        self.isCharging = isCharging
    }

    /// Signed battery power in milliwatts (positive = charging, negative = discharging).
    /// Computed with integer math: (mV * mA) / 1000 = uW / 1000 = mW.
    public var milliwatts: Int64 {
        (voltageMilliVolts &* amperageMilliAmps) / 1000
    }

    /// Signed battery power in watts.
    public var watts: Double {
        Double(milliwatts) / 1000.0
    }

    /// Magnitude rounded to tenths of a watt (e.g. 12.4 W -> 124).
    public var roundedDeciwatts: Int64 {
        let magnitude = milliwatts < 0 ? -milliwatts : milliwatts
        return (magnitude + 50) / 100
    }

    public var direction: PowerDirection {
        if roundedDeciwatts == 0 {
            return .idle
        }
        return milliwatts > 0 ? .charging : .discharging
    }
}

/// Rich snapshot read lazily only when the user opens the menu.
public struct DetailedBatteryReading: Equatable, Sendable {
    public let compact: CompactBatteryReading
    public let percentage: Int?
    public let cycleCount: Int?
    public let temperatureCelsius: Double?
    public let timeRemainingMinutes: Int?
    public let healthPercent: Int?
    public let adapterWatts: Int?
    public let adapterName: String?
    public let adapterInputWatts: Double?
    public let systemLoadWatts: Double?
    public let fullyCharged: Bool

    public init(
        compact: CompactBatteryReading,
        percentage: Int?,
        cycleCount: Int?,
        temperatureCelsius: Double?,
        timeRemainingMinutes: Int?,
        healthPercent: Int?,
        adapterWatts: Int?,
        adapterName: String?,
        adapterInputWatts: Double? = nil,
        systemLoadWatts: Double? = nil,
        fullyCharged: Bool
    ) {
        self.compact = compact
        self.percentage = percentage
        self.cycleCount = cycleCount
        self.temperatureCelsius = temperatureCelsius
        self.timeRemainingMinutes = timeRemainingMinutes
        self.healthPercent = healthPercent
        self.adapterWatts = adapterWatts
        self.adapterName = adapterName
        self.adapterInputWatts = adapterInputWatts
        self.systemLoadWatts = systemLoadWatts
        self.fullyCharged = fullyCharged
    }
}

/// Zero-NumberFormatter formatting for menu bar text and dropdown details.
public enum WattFormatter {
    /// Formats a compact menu bar title such as "+44.8W", "-12.3W", or "0.0W".
    /// Uses pure ASCII to avoid loading color emoji font atlases into RAM.
    public static func menuBarTitle(for reading: CompactBatteryReading) -> String {
        let deciwatts = reading.roundedDeciwatts
        let whole = deciwatts / 10
        let frac = deciwatts % 10

        let prefix: String
        switch reading.direction {
        case .charging:
            prefix = "+"
        case .discharging:
            prefix = "-"
        case .idle:
            prefix = ""
        }

        return "\(prefix)\(whole).\(frac)W"
    }

    public static func statusDescription(for reading: DetailedBatteryReading) -> String {
        switch reading.compact.direction {
        case .charging:
            return "Charging at \(absWattString(for: reading.compact))"
        case .discharging:
            return "Discharging at \(absWattString(for: reading.compact))"
        case .idle:
            if reading.fullyCharged {
                return "Fully Charged (0.0 W)"
            }
            if reading.compact.externalConnected {
                return "On Power Adapter (0.0 W)"
            }
            return "Battery Idle (0.0 W)"
        }
    }

    public static func absWattString(for reading: CompactBatteryReading) -> String {
        let deciwatts = reading.roundedDeciwatts
        return "\(deciwatts / 10).\(deciwatts % 10) W"
    }

    public static func voltageAndCurrent(for reading: CompactBatteryReading) -> String {
        let vMag = reading.voltageMilliVolts.magnitude
        let voltsHundredths = (vMag / 10) + ((vMag % 10) >= 5 ? 1 : 0)
        let vWhole = voltsHundredths / 100
        let vFrac = voltsHundredths % 100
        let vFracStr = vFrac < 10 ? "0\(vFrac)" : "\(vFrac)"

        let ampsSign = reading.amperageMilliAmps > 0 ? "+" : (reading.amperageMilliAmps < 0 ? "-" : "")
        let aMag = reading.amperageMilliAmps.magnitude
        let ampsHundredths = (aMag / 10) + ((aMag % 10) >= 5 ? 1 : 0)
        let aWhole = ampsHundredths / 100
        let aFrac = ampsHundredths % 100
        let aFracStr = aFrac < 10 ? "0\(aFrac)" : "\(aFrac)"

        return "\(vWhole).\(vFracStr) V  ·  \(ampsSign)\(aWhole).\(aFracStr) A"
    }

    public static func wattsOneDecimal(_ watts: Double) -> String {
        guard watts.isFinite else { return "0.0 W" }
        let clamped = min(max(0.0, watts), 10_000.0)
        let deciwatts = Int((clamped * 10.0).rounded())
        return "\(deciwatts / 10).\(deciwatts % 10) W"
    }

    public static func durationString(minutes: Int) -> String {
        let safeMinutes = max(0, minutes)
        let hours = safeMinutes / 60
        let mins = safeMinutes % 60
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }

    public static func adapterDescription(watts: Int?, name: String?) -> String {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = (trimmedName?.isEmpty == false) ? trimmedName : nil

        if let cleanName {
            if let watts, watts > 0 {
                let lower = cleanName.lowercased()
                let alreadyMentionsWatts = lower.contains("\(watts)w") || lower.contains("\(watts) w")
                if alreadyMentionsWatts {
                    return "Adapter: \(cleanName)"
                }
                return "Adapter: \(cleanName) (\(watts) W)"
            }
            return "Adapter: \(cleanName)"
        }

        if let watts, watts > 0 {
            return "Adapter: \(watts) W connected"
        }
        return "Adapter: Connected"
    }
}
