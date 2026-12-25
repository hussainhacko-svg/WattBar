import Testing
@testable import WattBarCore

@Test func chargingWattageCalculationAndFormatting() {
    let reading = CompactBatteryReading(
        voltageMilliVolts: 12_800,
        amperageMilliAmps: 3_500,
        externalConnected: true,
        isCharging: true
    )

    #expect(reading.milliwatts == 44_800)
    #expect(reading.roundedDeciwatts == 448)
    #expect(reading.direction == .charging)
    #expect(WattFormatter.menuBarTitle(for: reading) == "+44.8W")
    #expect(WattFormatter.voltageAndCurrent(for: reading) == "12.80 V  ·  +3.50 A")
}

@Test func dischargingWattageCalculationAndFormatting() {
    let reading = CompactBatteryReading(
        voltageMilliVolts: 11_950,
        amperageMilliAmps: -1_030,
        externalConnected: false,
        isCharging: false
    )

    // 11_950 * -1_030 / 1000 = -12_308 mW -> -12.3 W
    #expect(reading.milliwatts == -12_308)
    #expect(reading.roundedDeciwatts == 123)
    #expect(reading.direction == .discharging)
    #expect(WattFormatter.menuBarTitle(for: reading) == "-12.3W")
    #expect(WattFormatter.voltageAndCurrent(for: reading) == "11.95 V  ·  -1.03 A")
}

@Test func idleAndNearZeroRounding() {
    let tinyNoise = CompactBatteryReading(
        voltageMilliVolts: 12_500,
        amperageMilliAmps: 2,
        externalConnected: true,
        isCharging: false
    )

    // 25 mW rounds to 0.0 W -> idle
    #expect(tinyNoise.roundedDeciwatts == 0)
    #expect(tinyNoise.direction == .idle)
    #expect(WattFormatter.menuBarTitle(for: tinyNoise) == "0.0W")
}

@Test func roundingHalfUpAtFiftyMilliwatts() {
    let reading = CompactBatteryReading(
        voltageMilliVolts: 10_000,
        amperageMilliAmps: -1_255,
        externalConnected: false,
        isCharging: false
    )

    // -12_550 mW rounds to -12.6 W
    #expect(reading.milliwatts == -12_550)
    #expect(reading.roundedDeciwatts == 126)
    #expect(WattFormatter.menuBarTitle(for: reading) == "-12.6W")
}

@Test func detailedStatusAndDurationFormatting() {
    let compact = CompactBatteryReading(
        voltageMilliVolts: 12_600,
        amperageMilliAmps: 0,
        externalConnected: true,
        isCharging: false
    )
    let fullyCharged = DetailedBatteryReading(
        compact: compact,
        percentage: 100,
        cycleCount: 42,
        temperatureCelsius: 30.2,
        timeRemainingMinutes: nil,
        healthPercent: 98,
        adapterWatts: 67,
        adapterName: "67W USB-C Power Adapter",
        fullyCharged: true
    )

    #expect(WattFormatter.statusDescription(for: fullyCharged) == "Fully Charged (0.0 W)")
    #expect(WattFormatter.durationString(minutes: 135) == "2h 15m")
    #expect(WattFormatter.durationString(minutes: 45) == "45m")
    #expect(WattFormatter.wattsOneDecimal(44.84) == "44.8 W")
    #expect(WattFormatter.wattsOneDecimal(-0.5) == "0.0 W")
}

@Test func smcEndiannessAndPayloadDecoding() {
    // 11926 mV = 0x2E96: little-endian [0x96, 0x2E] (Apple Silicon), big-endian [0x2E, 0x96] (Intel)
    #expect(SMCDecoder.detectLittleEndian(voltageBytes: 0x96, 0x2E) == true)
    #expect(SMCDecoder.detectLittleEndian(voltageBytes: 0x2E, 0x96) == false)

    #expect(SMCDecoder.decodeUInt16(0x96, 0x2E, littleEndian: true) == 11_926)
    #expect(SMCDecoder.decodeUInt16(0x2E, 0x96, littleEndian: false) == 11_926)

    // -270 mA = 0xFEF2: little-endian [0xF2, 0xFE], big-endian [0xFE, 0xF2]
    #expect(SMCDecoder.decodeInt16(0xF2, 0xFE, littleEndian: true) == -270)
    #expect(SMCDecoder.decodeInt16(0xFE, 0xF2, littleEndian: false) == -270)

    // +3500 mA = 0x0DAC: little-endian [0xAC, 0x0D]
    #expect(SMCDecoder.decodeInt16(0xAC, 0x0D, littleEndian: true) == 3_500)

    // IEEE-754 little-endian Float 44.8W
    let bits = Float(44.8).bitPattern
    let decoded = SMCDecoder.decodeFloat(
        UInt8(bits & 0xFF),
        UInt8((bits >> 8) & 0xFF),
        UInt8((bits >> 16) & 0xFF),
        UInt8((bits >> 24) & 0xFF)
    )
    #expect(decoded != nil)
    #expect(abs((decoded ?? 0) - 44.8) < 0.01)

    // Non-finite and out-of-range floats are rejected
    let nanBits = Float.nan.bitPattern
    #expect(SMCDecoder.decodeFloat(
        UInt8(nanBits & 0xFF),
        UInt8((nanBits >> 8) & 0xFF),
        UInt8((nanBits >> 16) & 0xFF),
        UInt8((nanBits >> 24) & 0xFF)
    ) == nil)

    let hugeBits = Float(999.0).bitPattern
    #expect(SMCDecoder.decodeFloat(
        UInt8(hugeBits & 0xFF),
        UInt8((hugeBits >> 8) & 0xFF),
        UInt8((hugeBits >> 16) & 0xFF),
        UInt8((hugeBits >> 24) & 0xFF)
    ) == nil)
}

@Test func adapterDescriptionFormatting() {
    #expect(
        WattFormatter.adapterDescription(watts: 67, name: "67W USB-C Power Adapter")
            == "Adapter: 67W USB-C Power Adapter"
    )
    #expect(
        WattFormatter.adapterDescription(watts: 67, name: "USB-C Power Adapter")
            == "Adapter: USB-C Power Adapter (67 W)"
    )
    #expect(
        WattFormatter.adapterDescription(watts: nil, name: "MagSafe Charger")
            == "Adapter: MagSafe Charger"
    )
    #expect(
        WattFormatter.adapterDescription(watts: 96, name: "   ")
            == "Adapter: 96 W connected"
    )
    #expect(
        WattFormatter.adapterDescription(watts: nil, name: nil)
            == "Adapter: Connected"
    )
}

@Test func parseDetailedReadingPrefersLiveSMCAndMergesMetadata() {
    let smc = SMCPowerSnapshot(
        voltageMilliVolts: 12_500,
        amperageMilliAmps: 2_400,
        adapterInputWatts: 48.2,
        systemLoadWatts: 18.0
    )
    let props: [String: Any] = [
        "Voltage": 12_000,
        "InstantAmperage": 500,
        "ExternalConnected": true,
        "FullyCharged": false,
        "CurrentCapacity": 72,
        "MaxCapacity": 100,
        "CycleCount": 88,
        "Temperature": 3145,
        "AvgTimeToFull": 42,
        "AvgTimeToEmpty": 65_535,
        "DesignCapacity": 5_000,
        "NominalChargeCapacity": 4_850,
        "AdapterDetails": [
            "Watts": 67,
            "Name": "67W USB-C Power Adapter"
        ]
    ]

    let detailed = BatteryReader.parseDetailedReading(
        props: props,
        liveSMC: smc,
        useInstantCurrent: true
    )

    #expect(detailed != nil)
    #expect(detailed?.compact.voltageMilliVolts == 12_500)
    #expect(detailed?.compact.amperageMilliAmps == 2_400)
    #expect(detailed?.compact.milliwatts == 30_000)
    #expect(detailed?.compact.externalConnected == true)
    #expect(detailed?.percentage == 72)
    #expect(detailed?.cycleCount == 88)
    #expect(detailed?.temperatureCelsius == 31.45)
    #expect(detailed?.timeRemainingMinutes == 42)
    #expect(detailed?.healthPercent == 97)
    #expect(detailed?.adapterWatts == 67)
    #expect(detailed?.adapterName == "67W USB-C Power Adapter")
    #expect(detailed?.adapterInputWatts == 48.2)
    #expect(detailed?.systemLoadWatts == 18.0)
}

@Test func parseDetailedReadingRegistryFallbackAndEdgeCases() {
    let props: [String: Any] = [
        "Voltage": 11_500,
        "InstantAmperage": -1_500,
        "Amperage": -1_200,
        "ExternalConnected": false,
        "IsCharging": false,
        "AvgTimeToEmpty": 65_535, // calculating/unavailable -> nil
        "Temperature": 25_000,    // out of sane range -> nil
        "PowerTelemetryData": [
            "SystemPowerIn": 0,
            "SystemLoad": 14_250
        ]
    ]

    let smoothed = BatteryReader.parseDetailedReading(
        props: props,
        liveSMC: nil,
        useInstantCurrent: false
    )
    #expect(smoothed != nil)
    #expect(smoothed?.compact.amperageMilliAmps == -1_200)
    #expect(smoothed?.timeRemainingMinutes == nil)
    #expect(smoothed?.temperatureCelsius == nil)
    #expect(smoothed?.adapterInputWatts == 0.0)
    #expect(smoothed?.systemLoadWatts == 14.25)

    // Tiny noise (idle) suppresses timeRemainingMinutes even when raw value exists
    let idleSMC = SMCPowerSnapshot(
        voltageMilliVolts: 12_600,
        amperageMilliAmps: 2,
        adapterInputWatts: 0.0,
        systemLoadWatts: nil
    )
    let idle = BatteryReader.parseDetailedReading(
        props: ["AvgTimeToFull": 15, "FullyCharged": true],
        liveSMC: idleSMC,
        useInstantCurrent: true
    )
    #expect(idle?.compact.direction == .idle)
    #expect(idle?.timeRemainingMinutes == nil)

    // Missing/zero voltage in fallback path returns nil
    #expect(BatteryReader.parseDetailedReading(props: [:], liveSMC: nil, useInstantCurrent: true) == nil)
}

@Test func smcKeyDataCStructLayout() {
    #expect(SMCReader.keyDataStride == 80)
}

@Test func smcReconnectGateBackoffAndReset() {
    var gate = SMCReconnectGate(backoffSeconds: 60)
    #expect(gate.canOpen(now: 10) == true)
    #expect(gate.canReopen(now: 10) == true)

    gate.recordOpenAttempt(now: 10)
    #expect(gate.canOpen(now: 10) == false)
    #expect(gate.canOpen(now: 69.9) == false)
    #expect(gate.canOpen(now: 70.0) == true)
    // First reopen on a live connection is still allowed before any prior reopen
    #expect(gate.canReopen(now: 15) == true)

    gate.recordReopenAttempt(now: 15)
    #expect(gate.canReopen(now: 16) == false)
    #expect(gate.canOpen(now: 16) == false)
    #expect(gate.canReopen(now: 74.9) == false)
    #expect(gate.canReopen(now: 75.0) == true)
    #expect(gate.canOpen(now: 75.0) == true)

    gate.reset()
    #expect(gate.canOpen(now: 16) == true)
    #expect(gate.canReopen(now: 16) == true)
}

@Test func formatterHandlesExtremeAndNonFiniteValuesSafely() {
    #expect(WattFormatter.wattsOneDecimal(.nan) == "0.0 W")
    #expect(WattFormatter.wattsOneDecimal(.infinity) == "0.0 W")
    #expect(WattFormatter.wattsOneDecimal(-.infinity) == "0.0 W")
    #expect(WattFormatter.wattsOneDecimal(1e30) == "10000.0 W")
    #expect(WattFormatter.durationString(minutes: -15) == "0m")

    let minReading = CompactBatteryReading(
        voltageMilliVolts: Int64.min,
        amperageMilliAmps: Int64.min,
        externalConnected: false,
        isCharging: false
    )
    let minFormatted = WattFormatter.voltageAndCurrent(for: minReading)
    #expect(minFormatted.contains(" V  ·  -"))
    #expect(minFormatted.hasSuffix(" A"))

    let maxReading = CompactBatteryReading(
        voltageMilliVolts: Int64.max,
        amperageMilliAmps: Int64.max,
        externalConnected: true,
        isCharging: true
    )
    let maxFormatted = WattFormatter.voltageAndCurrent(for: maxReading)
    #expect(maxFormatted.contains(" V  ·  +"))
    #expect(maxFormatted.hasSuffix(" A"))
}

@Test func parseDetailedReadingRejectsCorruptTelemetryAndExtremeRatios() {
    // Out-of-range voltage returns nil
    #expect(BatteryReader.parseDetailedReading(props: ["Voltage": 0], liveSMC: nil, useInstantCurrent: true) == nil)
    #expect(BatteryReader.parseDetailedReading(props: ["Voltage": 1_000], liveSMC: nil, useInstantCurrent: true) == nil)
    #expect(BatteryReader.parseDetailedReading(props: ["Voltage": 100_000], liveSMC: nil, useInstantCurrent: true) == nil)
    #expect(BatteryReader.parseDetailedReading(props: ["Voltage": true], liveSMC: nil, useInstantCurrent: true) == nil)

    // Extreme capacity ratios clamp safely without Int overflow, corrupt currents fall back,
    // out-of-range telemetry/adapter/cycle values and booleans are rejected.
    let props: [String: Any] = [
        "Voltage": 12_000,
        "InstantAmperage": Int64.min,
        "Amperage": -1_500,
        "CurrentCapacity": Int64.max,
        "MaxCapacity": 1,
        "NominalChargeCapacity": Int64.max,
        "DesignCapacity": 1,
        "CycleCount": true,
        "AdapterDetails": [
            "Watts": 999_999,
            "Name": "Corrupt Adapter"
        ],
        "PowerTelemetryData": [
            "SystemPowerIn": Int64.max,
            "SystemLoad": 999_999_999
        ]
    ]

    let parsed = BatteryReader.parseDetailedReading(
        props: props,
        liveSMC: nil,
        useInstantCurrent: true
    )
    #expect(parsed != nil)
    #expect(parsed?.compact.amperageMilliAmps == -1_500)
    #expect(parsed?.percentage == 100)
    #expect(parsed?.healthPercent == 100)
    #expect(parsed?.cycleCount == nil)
    #expect(parsed?.adapterWatts == nil)
    #expect(parsed?.adapterInputWatts == nil)
    #expect(parsed?.systemLoadWatts == nil)
}

// Recent macOS versions nest capacity values in BatteryData and omit Temperature.
@Test func healthIsReadFromNestedBatteryData() {
    let detailed = BatteryReader.parseDetailedReading(
        props: [
            "CycleCount": 10,
            "BatteryData": ["DesignCapacity": 5_000, "NominalChargeCapacity": 4_600]
        ],
        liveSMC: SMCPowerSnapshot(
            voltageMilliVolts: 12_355, amperageMilliAmps: -383, adapterInputWatts: 0, systemLoadWatts: 4
        ),
        useInstantCurrent: true
    )
    #expect(detailed?.healthPercent == 92)
}

@Test func temperatureFallsBackToSMCSensor() {
    func temperature(props: [String: Any], sensor: Double?) -> Double? {
        BatteryReader.parseDetailedReading(
            props: props,
            liveSMC: SMCPowerSnapshot(
                voltageMilliVolts: 12_355, amperageMilliAmps: -383, adapterInputWatts: 0,
                systemLoadWatts: 4, temperatureCelsius: sensor
            ),
            useInstantCurrent: true
        )?.temperatureCelsius
    }
    #expect(temperature(props: [:], sensor: 30.1) == 30.1)
    #expect(temperature(props: ["Temperature": 3145], sensor: 30.1) == 31.45)
    #expect(temperature(props: [:], sensor: 0) == nil)
    #expect(temperature(props: [:], sensor: 200) == nil)
}

@Test func averageCurrentIsMeanOfRecentSamples() {
    var averager = CurrentAverager(windowSeconds: 60)
    #expect(averager.add(-200, externalConnected: false, now: 0) == -200)
    #expect(averager.add(-400, externalConnected: false, now: 5) == -300)
    #expect(averager.add(-900, externalConnected: false, now: 10) == -500)
}

@Test func averageCurrentDropsSamplesOlderThanWindow() {
    var averager = CurrentAverager(windowSeconds: 60)
    _ = averager.add(-1_000, externalConnected: false, now: 0)
    _ = averager.add(-200, externalConnected: false, now: 30)
    #expect(averager.add(-400, externalConnected: false, now: 61) == -300)
}

@Test func averageCurrentRestartsWhenAdapterChanges() {
    var averager = CurrentAverager(windowSeconds: 60)
    _ = averager.add(-1_000, externalConnected: false, now: 0)
    #expect(averager.add(3_000, externalConnected: true, now: 5) == 3_000)
}
