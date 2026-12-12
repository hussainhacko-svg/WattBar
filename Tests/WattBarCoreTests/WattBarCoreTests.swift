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
}
