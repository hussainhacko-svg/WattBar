import CoreFoundation
import Foundation
import IOKit

/// Ultra-lightweight battery power reader.
///
/// Design choices for real-time accuracy + minimum CPU and RAM usage:
/// - Primary live source: `AppleSMC` (`B0AV`, `B0AC`/`B0IV`, `PDTR`, `PSTR`), which updates every
///   second with zero heap allocations (stack-only 80-byte structs) so charging & discharging speed
///   changes appear immediately.
/// - Fallback & metadata source: persistent `io_service_t` handle to `AppleSmartBattery`, queried
///   on demand when the user opens the menu (or as fallback if AppleSMC is unavailable).
public final class BatteryReader {
    private let keyVoltage = "Voltage" as CFString
    private let keyInstantAmperage = "InstantAmperage" as CFString
    private let keyAmperage = "Amperage" as CFString
    private let keyExternalConnected = "ExternalConnected" as CFString
    private let keyIsCharging = "IsCharging" as CFString

    private let smc: SMCReader
    private var service: io_service_t = 0

    public init() {
        self.smc = SMCReader()
        connect()
    }

    deinit {
        disconnect()
    }

    /// Fast, zero-allocation path used on periodic ticks while the menu is closed.
    public func readCompact(useInstantCurrent: Bool = true) -> CompactBatteryReading? {
        // 1. Prefer AppleSMC for true 1-second live battery charging/discharging power.
        if let live = smc.readPower(useInstantCurrent: useInstantCurrent, includeSystemLoad: false) {
            let externalConnected: Bool
            if let adapterIn = live.adapterInputWatts {
                externalConnected = adapterIn > 0.1
            } else {
                externalConnected = readExternalConnectedFromRegistry()
            }

            return CompactBatteryReading(
                voltageMilliVolts: live.voltageMilliVolts,
                amperageMilliAmps: live.amperageMilliAmps,
                externalConnected: externalConnected,
                isCharging: live.amperageMilliAmps > 0
            )
        }

        // 2. Fallback to AppleSmartBattery scalar IORegistry reads.
        return readCompactFromRegistry(useInstantCurrent: useInstantCurrent)
    }

    /// Rich path called lazily only when the user opens the menu.
    public func readDetailed(useInstantCurrent: Bool = true) -> DetailedBatteryReading? {
        let liveSMC = smc.readPower(useInstantCurrent: useInstantCurrent, includeSystemLoad: true)

        if service == 0 {
            connect()
        }

        var props: [String: Any] = [:]
        if service != 0 {
            var unmanagedProps: Unmanaged<CFMutableDictionary>?
            let status = IORegistryEntryCreateCFProperties(
                service,
                &unmanagedProps,
                kCFAllocatorDefault,
                0
            )
            if status == KERN_SUCCESS,
               let dict = unmanagedProps?.takeRetainedValue() as? [String: Any] {
                props = dict
            }
        }

        return Self.parseDetailedReading(
            props: props,
            liveSMC: liveSMC,
            useInstantCurrent: useInstantCurrent
        )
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
            let registryExternal = (props["ExternalConnected"] as? Bool) ?? false
            let smcExternal = (live.adapterInputWatts ?? 0) > 0.1
            compact = CompactBatteryReading(
                voltageMilliVolts: live.voltageMilliVolts,
                amperageMilliAmps: live.amperageMilliAmps,
                externalConnected: smcExternal || registryExternal,
                isCharging: live.amperageMilliAmps > 0
            )
        } else {
            guard let voltage = extractInt64(props["Voltage"]), voltage > 0 else {
                return nil
            }
            let primaryCurrent = useInstantCurrent
                ? extractInt64(props["InstantAmperage"])
                : extractInt64(props["Amperage"])
            let fallbackCurrent = useInstantCurrent
                ? extractInt64(props["Amperage"])
                : extractInt64(props["InstantAmperage"])
            let amperage = primaryCurrent ?? fallbackCurrent ?? 0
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

        // Percentage
        var percentage: Int?
        if let currentCap = extractInt64(props["CurrentCapacity"]),
           let maxCap = extractInt64(props["MaxCapacity"]),
           maxCap > 0 {
            let pct = Int((Double(currentCap) / Double(maxCap) * 100.0).rounded())
            percentage = min(max(pct, 0), 100)
        }

        // Cycle count
        let cycleCount = extractInt64(props["CycleCount"]).map(Int.init)

        // Temperature (reported in hundredths of a degree Celsius)
        let temperatureCelsius: Double? = extractInt64(props["Temperature"]).flatMap { raw in
            guard raw > 0 && raw < 15_000 else { return nil }
            return Double(raw) / 100.0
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

        // Battery health (NominalChargeCapacity / DesignCapacity)
        var healthPercent: Int?
        if let designCap = extractInt64(props["DesignCapacity"]), designCap > 0 {
            let fullCap = extractInt64(props["NominalChargeCapacity"])
                ?? extractInt64(props["AppleRawMaxCapacity"])
            if let fullCap, fullCap > 0 {
                let pct = Int((Double(fullCap) / Double(designCap) * 100.0).rounded())
                healthPercent = min(max(pct, 1), 100)
            }
        }

        // Adapter details (rated max watts from registry + live input watts from SMC/telemetry)
        var adapterWatts: Int?
        var adapterName: String?
        if let adapter = props["AdapterDetails"] as? [String: Any] {
            adapterWatts = extractInt64(adapter["Watts"]).map(Int.init)
            let rawName = (adapter["Name"] as? String) ?? (adapter["Description"] as? String)
            if let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                adapterName = trimmed
            }
        }

        var adapterInputWatts = liveSMC?.adapterInputWatts
        var systemLoadWatts = liveSMC?.systemLoadWatts
        if (adapterInputWatts == nil || systemLoadWatts == nil),
           let telemetry = props["PowerTelemetryData"] as? [String: Any] {
            if adapterInputWatts == nil, let sysInMW = extractInt64(telemetry["SystemPowerIn"]), sysInMW >= 0 {
                adapterInputWatts = Double(sysInMW) / 1000.0
            }
            if systemLoadWatts == nil, let sysLoadMW = extractInt64(telemetry["SystemLoad"]), sysLoadMW > 0 {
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

    private func readCompactFromRegistry(useInstantCurrent: Bool) -> CompactBatteryReading? {
        if service == 0 {
            connect()
        }
        guard service != 0 else { return nil }

        guard let voltage = readInt64(keyVoltage) else {
            reconnect()
            guard service != 0, let retryVoltage = readInt64(keyVoltage) else {
                return nil
            }
            return buildCompactFromRegistry(voltage: retryVoltage, useInstantCurrent: useInstantCurrent)
        }

        return buildCompactFromRegistry(voltage: voltage, useInstantCurrent: useInstantCurrent)
    }

    private func buildCompactFromRegistry(voltage: Int64, useInstantCurrent: Bool) -> CompactBatteryReading {
        let primaryKey = useInstantCurrent ? keyInstantAmperage : keyAmperage
        let fallbackKey = useInstantCurrent ? keyAmperage : keyInstantAmperage
        let amperage = readInt64(primaryKey) ?? readInt64(fallbackKey) ?? 0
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
