import Foundation
import IOKit

/// Live power metrics read directly from AppleSMC without heap allocations.
public struct SMCPowerSnapshot: Equatable, Sendable {
    public let voltageMilliVolts: Int64
    public let amperageMilliAmps: Int64
    public let adapterInputWatts: Double?
    public let systemLoadWatts: Double?

    public init(
        voltageMilliVolts: Int64,
        amperageMilliAmps: Int64,
        adapterInputWatts: Double?,
        systemLoadWatts: Double?
    ) {
        self.voltageMilliVolts = voltageMilliVolts
        self.amperageMilliAmps = amperageMilliAmps
        self.adapterInputWatts = adapterInputWatts
        self.systemLoadWatts = systemLoadWatts
    }
}

/// Pure decoding helpers for AppleSMC byte payloads (unit-testable without hardware).
public enum SMCDecoder {
    /// Auto-detects integer endianness from raw `B0AV` battery voltage bytes.
    /// Real Mac battery voltages are always in the 5,000–25,000 mV range.
    public static func detectLittleEndian(voltageBytes b0: UInt8, _ b1: UInt8) -> Bool {
        let le = UInt16(b0) | (UInt16(b1) << 8)
        let be = (UInt16(b0) << 8) | UInt16(b1)
        let leValid = (5_000...25_000).contains(le)
        let beValid = (5_000...25_000).contains(be)
        if leValid && !beValid { return true }
        if beValid && !leValid { return false }
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    public static func decodeUInt16(_ b0: UInt8, _ b1: UInt8, littleEndian: Bool) -> UInt16 {
        if littleEndian {
            return UInt16(b0) | (UInt16(b1) << 8)
        } else {
            return (UInt16(b0) << 8) | UInt16(b1)
        }
    }

    public static func decodeInt16(_ b0: UInt8, _ b1: UInt8, littleEndian: Bool) -> Int16 {
        Int16(bitPattern: decodeUInt16(b0, b1, littleEndian: littleEndian))
    }

    public static func decodeFloat(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Double? {
        let bits = UInt32(b0)
            | (UInt32(b1) << 8)
            | (UInt32(b2) << 16)
            | (UInt32(b3) << 24)
        let value = Float(bitPattern: bits)
        guard value.isFinite, value >= -500.0, value <= 500.0 else { return nil }
        return Double(value)
    }
}

/// Zero-allocation AppleSMC reader for real-time battery voltage, current, adapter power, and system load.
///
/// Unlike `AppleSmartBattery` in IORegistry (which macOS refreshes roughly every 60 seconds),
/// AppleSMC updates `B0AV`, `B0AC`, `B0IV`, `PDTR`, and `PSTR` every second.
public final class SMCReader {
    // Exact 80-byte C ABI layout expected by AppleSMC user client (selector 2 = kSMCHandleYPCEvent).
    private struct KeyDataVers {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct KeyDataPLimit {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct KeyDataInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        // Match C struct trailing alignment padding (12 bytes total).
        var pad0: UInt8 = 0
        var pad1: UInt8 = 0
        var pad2: UInt8 = 0
    }

    private struct KeyData {
        var key: UInt32 = 0
        var vers = KeyDataVers()
        var pLimitData = KeyDataPLimit()
        var keyInfo = KeyDataInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private struct CachedKey {
        let code: UInt32
        let size: UInt32
        let type: UInt32
    }

    private static let kSMCUserClientOpen: UInt32 = 2
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCGetKeyInfo: UInt8 = 9
    private static let typeFloat = fourCC("flt ")
    private static let typeUI16 = fourCC("ui16")
    private static let typeSI16 = fourCC("si16")

    private var connection: io_connect_t = 0
    private var lastOpenAttemptUptime: TimeInterval = 0
    private static let reopenBackoffSeconds: TimeInterval = 60
    private var isLittleEndian: Bool = {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }()

    private var voltageKey: CachedKey?
    private var instantCurrentKey: CachedKey?
    private var averageCurrentKey: CachedKey?
    private var adapterPowerKey: CachedKey?
    private var systemLoadKey: CachedKey?

    public var isAvailable: Bool {
        connection != 0 && voltageKey != nil && (instantCurrentKey != nil || averageCurrentKey != nil)
    }

    public init() {
        open()
    }

    deinit {
        close()
    }

    /// Reads real-time battery voltage, current, and optional adapter/system power in watts.
    public func readPower(useInstantCurrent: Bool, includeSystemLoad: Bool = false) -> SMCPowerSnapshot? {
        if connection == 0 {
            attemptOpenIfAllowed()
        }
        if let snapshot = readPowerOnce(useInstantCurrent: useInstantCurrent, includeSystemLoad: includeSystemLoad) {
            return snapshot
        }

        // If an existing connection stopped responding (e.g., after sleep/wake), reconnect once and retry.
        if connection != 0 {
            reopen()
            return readPowerOnce(useInstantCurrent: useInstantCurrent, includeSystemLoad: includeSystemLoad)
        }
        return nil
    }

    // MARK: - Private

    private func readPowerOnce(useInstantCurrent: Bool, includeSystemLoad: Bool) -> SMCPowerSnapshot? {
        guard connection != 0, let vKey = voltageKey else { return nil }

        let currentKey = useInstantCurrent
            ? (instantCurrentKey ?? averageCurrentKey)
            : (averageCurrentKey ?? instantCurrentKey)
        guard let cKey = currentKey else { return nil }

        guard let vOut = readRaw(vKey), let cOut = readRaw(cKey) else {
            return nil
        }

        let voltage = Int64(SMCDecoder.decodeUInt16(vOut.bytes.0, vOut.bytes.1, littleEndian: isLittleEndian))
        // Sanity check voltage (mV) before trusting SMC values.
        guard voltage >= 5_000 && voltage <= 25_000 else {
            return nil
        }

        let amperage = Int64(SMCDecoder.decodeInt16(cOut.bytes.0, cOut.bytes.1, littleEndian: isLittleEndian))

        var adapterWatts: Double?
        if let pdKey = adapterPowerKey, let pdOut = readRaw(pdKey) {
            adapterWatts = SMCDecoder.decodeFloat(pdOut.bytes.0, pdOut.bytes.1, pdOut.bytes.2, pdOut.bytes.3)
        }

        var systemLoadWatts: Double?
        if includeSystemLoad, let psKey = systemLoadKey, let psOut = readRaw(psKey) {
            systemLoadWatts = SMCDecoder.decodeFloat(psOut.bytes.0, psOut.bytes.1, psOut.bytes.2, psOut.bytes.3)
        }

        return SMCPowerSnapshot(
            voltageMilliVolts: voltage,
            amperageMilliAmps: amperage,
            adapterInputWatts: adapterWatts,
            systemLoadWatts: systemLoadWatts
        )
    }

    private func attemptOpenIfAllowed() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastOpenAttemptUptime >= Self.reopenBackoffSeconds else { return }
        open()
    }

    private func reopen() {
        close()
        open()
    }

    private func open() {
        lastOpenAttemptUptime = ProcessInfo.processInfo.systemUptime
        assert(MemoryLayout<KeyData>.stride == 80, "AppleSMC KeyData struct must be exactly 80 bytes")
        guard let matching = IOServiceMatching("AppleSMC") else { return }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else {
            return
        }
        connection = conn

        voltageKey = lookupKey("B0AV", expectedType: Self.typeUI16, expectedSize: 2)
        instantCurrentKey = lookupKey("B0AC", expectedType: Self.typeSI16, expectedSize: 2)
        averageCurrentKey = lookupKey("B0IV", expectedType: Self.typeSI16, expectedSize: 2)
        adapterPowerKey = lookupKey("PDTR", expectedType: Self.typeFloat, expectedSize: 4)
        systemLoadKey = lookupKey("PSTR", expectedType: Self.typeFloat, expectedSize: 4)

        if let vKey = voltageKey, let vOut = readRaw(vKey) {
            isLittleEndian = SMCDecoder.detectLittleEndian(voltageBytes: vOut.bytes.0, vOut.bytes.1)
        }

        if !isAvailable {
            close()
        }
    }

    private func close() {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
        voltageKey = nil
        instantCurrentKey = nil
        averageCurrentKey = nil
        adapterPowerKey = nil
        systemLoadKey = nil
    }

    private func lookupKey(_ name: String, expectedType: UInt32, expectedSize: UInt32) -> CachedKey? {
        var input = KeyData()
        var output = KeyData()
        input.key = Self.fourCC(name)
        input.data8 = Self.kSMCGetKeyInfo
        var outSize = MemoryLayout<KeyData>.stride

        let kr = IOConnectCallStructMethod(
            connection,
            Self.kSMCUserClientOpen,
            &input,
            MemoryLayout<KeyData>.stride,
            &output,
            &outSize
        )
        guard kr == KERN_SUCCESS,
              output.result == 0,
              output.keyInfo.dataSize == expectedSize,
              output.keyInfo.dataType == expectedType
        else {
            return nil
        }

        return CachedKey(
            code: input.key,
            size: output.keyInfo.dataSize,
            type: output.keyInfo.dataType
        )
    }

    private func readRaw(_ key: CachedKey) -> KeyData? {
        var input = KeyData()
        var output = KeyData()
        input.key = key.code
        input.keyInfo.dataSize = key.size
        input.data8 = Self.kSMCReadKey
        var outSize = MemoryLayout<KeyData>.stride

        let kr = IOConnectCallStructMethod(
            connection,
            Self.kSMCUserClientOpen,
            &input,
            MemoryLayout<KeyData>.stride,
            &output,
            &outSize
        )
        guard kr == KERN_SUCCESS, output.result == 0 else {
            return nil
        }
        return output
    }

    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
