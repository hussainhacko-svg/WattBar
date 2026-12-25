import CoreFoundation
import Foundation
import IOKit

/// Ultra-lightweight battery power reader.
///
/// Design choices for real-time accuracy + minimum CPU and RAM usage:
/// - Primary live source: `AppleSMC` (`B0AV`, `B0AC`/`B0IV`, `PDTR`, `PSTR`, `TB0T`), which updates every
///   second using fixed-size 80-byte structs so charging & discharging speed
///   changes appear immediately.
/// - Fallback & metadata source: persistent `io_service_t` handle to `AppleSmartBattery`, queried
///   on demand when the user opens the menu (or as fallback if AppleSMC is unavailable).
public final class BatteryReader {
    private let keyVoltage = "Voltage" as CFString
    private let keyInstantAmperage = "InstantAmperage" as CFString
    private let keyAmperage = "Amperage" as CFString
    private let keyExternalConnected = "ExternalConnected" as CFString
    private let keyIsCharging = "IsCharging" as CFString

    private static let validVoltageRangeMilliVolts: ClosedRange<Int64> = 5_000...25_000
    private static let maxValidAmperageMilliAmps: UInt64 = 100_000
    private static let maxValidTelemetryMilliWatts: Int64 = 500_000

    private let smc: SMCReader
    private var averager = CurrentAverager()
    private var service: io_service_t = 0

    public init() {
        self.smc = SMCReader()
        connect()
    }

    deinit {
        disconnect()
    }

    /// Clears SMC reconnect backoff so the next read can retry immediately (e.g., after wake).
    public func resetReconnectBackoff() {
        smc.resetReconnectBackoff()
    }

    /// Reads whether external power is connected from `AppleSmartBattery` (with auto-reconnect).
    public func isExternalPowerConnected() -> Bool {
        readExternalConnectedFromRegistry()
    }

    private static func adapterConnected(_ watts: Double?, registry: @autoclosure () -> Bool) -> Bool {
        // A connected adapter can draw no measurable power.
        (watts ?? 0) > 0.1 || registry()
    }

    /// Fast path used on periodic ticks while the menu is closed.
    public func readCompact(useInstantCurrent: Bool = true) -> CompactBatteryReading? {
        // 1. Prefer AppleSMC for true 1-second live battery charging/discharging power.
        if let live = smc.readPower() {
            let externalConnected = Self.adapterConnected(
                live.adapterInputWatts, registry: readExternalConnectedFromRegistry()
            )

            let average = recordSample(live.amperageMilliAmps, externalConnected: externalConnected)
            let amperage = useInstantCurrent ? live.amperageMilliAmps : average

            return CompactBatteryReading(
                voltageMilliVolts: live.voltageMilliVolts,
                amperageMilliAmps: amperage,
                externalConnected: externalConnected,
                isCharging: amperage > 0
            )
        }

        // 2. Fallback to AppleSmartBattery scalar IORegistry reads.
        return readCompactFromRegistry(useInstantCurrent: useInstantCurrent)
    }

    /// Rich path called lazily only when the user opens the menu.
    public func readDetailed(useInstantCurrent: Bool = true) -> DetailedBatteryReading? {
        var liveSMC = smc.readPower(includeDetails: true)
        let props = readRegistryProperties()

        if let live = liveSMC {
            let externalConnected = Self.adapterConnected(
                live.adapterInputWatts, registry: (props["ExternalConnected"] as? Bool) ?? false
            )
            let average = recordSample(live.amperageMilliAmps, externalConnected: externalConnected)
            if !useInstantCurrent {
                liveSMC = SMCPowerSnapshot(
                    voltageMilliVolts: live.voltageMilliVolts,
                    amperageMilliAmps: average,
                    adapterInputWatts: live.adapterInputWatts,
                    systemLoadWatts: live.systemLoadWatts,
                    temperatureCelsius: live.temperatureCelsius
                )
            }
        }

        return Self.parseDetailedReading(
            props: props,
            liveSMC: liveSMC,
            useInstantCurrent: useInstantCurrent
        )
    }

    /// Feeds the rolling average in both modes so switching to Average is meaningful immediately.
    private func recordSample(_ milliAmps: Int64, externalConnected: Bool) -> Int64 {
        // CLOCK_MONOTONIC_RAW keeps counting during sleep, so pre-sleep samples expire.
        let now = TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
        return averager.add(milliAmps, externalConnected: externalConnected, now: now)
    }

    /// Pure parser for AppleSmartBattery IORegistry properties combined with an optional live SMC snapshot.
    /// Exposed as a static helper for deterministic unit testing without live hardware.
    public static func parseDetailedReading(
        props: [String: Any],
        liveSMC: SMCPowerSnapshot?,
        useInstantCurrent: Bool
    ) -> DetailedBatteryReading? {
        let compact: CompactBatteryReading
        if let live = liveSMC {
            compact = CompactBatteryReading(
                voltageMilliVolts: live.voltageMilliVolts,
                amperageMilliAmps: live.amperageMilliAmps,
                externalConnected: adapterConnected(
                    live.adapterInputWatts, registry: (props["ExternalConnected"] as? Bool) ?? false
                ),
                isCharging: live.amperageMilliAmps > 0
            )
        } else {
            guard let voltage = extractInt64(props["Voltage"]), isValidVoltage(voltage) else {
                return nil
            }
            let primaryRaw = useInstantCurrent
                ? extractInt64(props["InstantAmperage"])
                : extractInt64(props["Amperage"])
            let fallbackRaw = useInstantCurrent
                ? extractInt64(props["Amperage"])
                : extractInt64(props["InstantAmperage"])
            let primaryCurrent = primaryRaw.flatMap { isValidAmperage($0) ? $0 : nil }
            let fallbackCurrent = fallbackRaw.flatMap { isValidAmperage($0) ? $0 : nil }
            guard let amperage = primaryCurrent ?? fallbackCurrent else { return nil }
            let externalConnected = (props["ExternalConnected"] as? Bool) ?? false
            let isCharging = (props["IsCharging"] as? Bool) ?? (amperage > 0)
            compact = CompactBatteryReading(
                voltageMilliVolts: voltage,
                amperageMilliAmps: amperage,
                externalConnected: externalConnected,
                isCharging: isCharging
            )
        }

        let fullyCharged = (props["FullyCharged"] as? Bool) ?? false

        // Percentage (clamp in Double before converting to Int to avoid overflow traps)
        var percentage: Int?
        if let currentCap = extractInt64(props["CurrentCapacity"]),
           let maxCap = extractInt64(props["MaxCapacity"]),
           maxCap > 0 {
            let rawPct = (Double(currentCap) / Double(maxCap)) * 100.0
            if rawPct.isFinite {
                let clamped = min(max(rawPct, 0.0), 100.0)
                percentage = Int(clamped.rounded())
            }
        }

        // Cycle count
        let cycleCount = extractInt64(props["CycleCount"]).flatMap { raw in
            (raw >= 0 && raw < 100_000) ? Int(raw) : nil
        }

        // Temperature (registry reports hundredths of a degree Celsius; newer macOS versions omit
        // it, so fall back to the SMC battery sensor)
        let registryTemperature: Double? = extractInt64(props["Temperature"]).flatMap { raw in
            guard raw > 0 && raw < 15_000 else { return nil }
            return Double(raw) / 100.0
        }
        let temperatureCelsius = registryTemperature ?? liveSMC?.temperatureCelsius.flatMap { celsius in
            (celsius > 0 && celsius < 150) ? celsius : nil
        }

        // Time remaining in minutes (65535 means calculating / unavailable).
        // Skip when idle (e.g., fully charged or negligible 1–2 mA noise).
        let timeRemainingMinutes: Int?
        if compact.direction == .idle {
            timeRemainingMinutes = nil
        } else {
            let rawTime: Int64?
            if compact.direction == .charging {
                rawTime = extractInt64(props["AvgTimeToFull"]) ?? extractInt64(props["TimeRemaining"])
            } else {
                rawTime = extractInt64(props["AvgTimeToEmpty"]) ?? extractInt64(props["TimeRemaining"])
            }
            timeRemainingMinutes = rawTime.flatMap { mins in
                (mins > 0 && mins < 65_535) ? Int(mins) : nil
            }
        }

        // Battery health (NominalChargeCapacity / DesignCapacity). Newer macOS versions nest these
        // keys in BatteryData instead of publishing them at the top level.
        let batteryData = props["BatteryData"] as? [String: Any]
        func capacity(_ key: String) -> Int64? {
            extractInt64(props[key]) ?? extractInt64(batteryData?[key])
        }
        var healthPercent: Int?
        if let designCap = capacity("DesignCapacity"), designCap > 0 {
            let fullCap = capacity("NominalChargeCapacity")
                ?? capacity("AppleRawMaxCapacity")
            if let fullCap, fullCap > 0 {
                let rawHealth = (Double(fullCap) / Double(designCap)) * 100.0
                if rawHealth.isFinite {
                    let clamped = min(max(rawHealth, 1.0), 100.0)
                    healthPercent = Int(clamped.rounded())
                }
            }
        }

        // Adapter details (rated max watts from registry + live input watts from SMC/telemetry)
        var adapterWatts: Int?
        var adapterName: String?
        if let adapter = props["AdapterDetails"] as? [String: Any] {
            adapterWatts = extractInt64(adapter["Watts"]).flatMap { raw in
                (raw > 0 && raw <= 10_000) ? Int(raw) : nil
            }
            let rawName = (adapter["Name"] as? String) ?? (adapter["Description"] as? String)
            if let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                adapterName = trimmed
            }
        }

        var adapterInputWatts = liveSMC?.adapterInputWatts
        var systemLoadWatts = liveSMC?.systemLoadWatts
        if (adapterInputWatts == nil || systemLoadWatts == nil),
           let telemetry = props["PowerTelemetryData"] as? [String: Any] {
            if adapterInputWatts == nil,
               let sysInMW = extractInt64(telemetry["SystemPowerIn"]),
               sysInMW >= 0,
               sysInMW <= Self.maxValidTelemetryMilliWatts {
                adapterInputWatts = Double(sysInMW) / 1000.0
            }
            if systemLoadWatts == nil,
               let sysLoadMW = extractInt64(telemetry["SystemLoad"]),
               sysLoadMW > 0,
               sysLoadMW <= Self.maxValidTelemetryMilliWatts {
                systemLoadWatts = Double(sysLoadMW) / 1000.0
            }
        }

        return DetailedBatteryReading(
            compact: compact,
            percentage: percentage,
            cycleCount: cycleCount,
            temperatureCelsius: temperatureCelsius,
            timeRemainingMinutes: timeRemainingMinutes,
            healthPercent: healthPercent,
            adapterWatts: adapterWatts,
            adapterName: adapterName,
            adapterInputWatts: adapterInputWatts,
            systemLoadWatts: systemLoadWatts,
            fullyCharged: fullyCharged
        )
    }

    // MARK: - Private (AppleSmartBattery IORegistry Fallback)

    private static func isValidVoltage(_ voltageMilliVolts: Int64) -> Bool {
        validVoltageRangeMilliVolts.contains(voltageMilliVolts)
    }

    private static func isValidAmperage(_ amperageMilliAmps: Int64) -> Bool {
        amperageMilliAmps.magnitude <= maxValidAmperageMilliAmps
    }

    private func readRegistryProperties() -> [String: Any] {
        if service == 0 {
            connect()
        }
        guard service != 0 else { return [:] }

        if let dict = copyRegistryProperties() {
            return dict
        }

        // Stale io_service_t handle (e.g., after sleep/wake): reconnect once and retry.
        reconnect()
        guard service != 0 else { return [:] }
        return copyRegistryProperties() ?? [:]
    }

    private func copyRegistryProperties() -> [String: Any]? {
        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        let status = IORegistryEntryCreateCFProperties(
            service,
            &unmanagedProps,
            kCFAllocatorDefault,
            0
        )
        guard status == KERN_SUCCESS,
              let dict = unmanagedProps?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return dict
    }

    private func readCompactFromRegistry(useInstantCurrent: Bool) -> CompactBatteryReading? {
        if service == 0 {
            connect()
        }
        guard service != 0 else { return nil }

        guard let voltage = readInt64(keyVoltage), Self.isValidVoltage(voltage) else {
            reconnect()
            guard service != 0,
                  let retryVoltage = readInt64(keyVoltage),
                  Self.isValidVoltage(retryVoltage) else {
                return nil
            }
            return buildCompactFromRegistry(voltage: retryVoltage, useInstantCurrent: useInstantCurrent)
        }

        return buildCompactFromRegistry(voltage: voltage, useInstantCurrent: useInstantCurrent)
    }

    private func buildCompactFromRegistry(voltage: Int64, useInstantCurrent: Bool) -> CompactBatteryReading? {
        let primaryKey = useInstantCurrent ? keyInstantAmperage : keyAmperage
        let fallbackKey = useInstantCurrent ? keyAmperage : keyInstantAmperage
        let primaryCurrent = readInt64(primaryKey).flatMap { Self.isValidAmperage($0) ? $0 : nil }
        guard let amperage = primaryCurrent ?? readInt64(fallbackKey).flatMap({
            Self.isValidAmperage($0) ? $0 : nil
        }) else { return nil }
        let externalConnected = readBool(keyExternalConnected) ?? false
        let isCharging = readBool(keyIsCharging) ?? (amperage > 0)

        return CompactBatteryReading(
            voltageMilliVolts: voltage,
            amperageMilliAmps: amperage,
            externalConnected: externalConnected,
            isCharging: isCharging
        )
    }

    private func readExternalConnectedFromRegistry() -> Bool {
        if service == 0 {
            connect()
        }
        guard service != 0 else { return false }
        if let connected = readBool(keyExternalConnected) {
            return connected
        }
        reconnect()
        guard service != 0 else { return false }
        return readBool(keyExternalConnected) ?? false
    }

    private func connect() {
        guard let matching = IOServiceMatching("AppleSmartBattery") else { return }
        service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
    }

    private func disconnect() {
        if service != 0 {
            IOObjectRelease(service)
            service = 0
        }
    }

    private func reconnect() {
        disconnect()
        connect()
    }

    private func readInt64(_ key: CFString) -> Int64? {
        guard let ref = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        guard CFGetTypeID(ref) == CFNumberGetTypeID() else {
            return nil
        }
        var value: Int64 = 0
        // swiftlint:disable:next force_cast
        let number = ref as! CFNumber
        guard CFNumberGetValue(number, .sInt64Type, &value) else {
            return nil
        }
        return value
    }

    private func readBool(_ key: CFString) -> Bool? {
        guard let ref = IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        guard CFGetTypeID(ref) == CFBooleanGetTypeID() else {
            return nil
        }
        // swiftlint:disable:next force_cast
        let flag = ref as! CFBoolean
        return CFBooleanGetValue(flag)
    }

    private static func extractInt64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }
            return number.int64Value
        }
        if let intVal = value as? Int {
            return Int64(intVal)
        }
        if let int64Val = value as? Int64 {
            return int64Val
        }
        if let uint64Val = value as? UInt64 {
            return Int64(bitPattern: uint64Val)
        }
        return nil
    }
}
