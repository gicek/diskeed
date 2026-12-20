import DriveHealth
import Foundation

/// Driver counters for the current attachment. A missing counter is distinct from zero.
public struct IOHealth: Hashable, Sendable {
    public let readErrors, writeErrors, readRetries, writeRetries: UInt64?

    init(_ stats: [String: Any]? = nil) {
        func count(_ key: String) -> UInt64? {
            guard let n = stats?[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return UInt64(n.stringValue)
        }
        readErrors = count("Errors (Read)")
        writeErrors = count("Errors (Write)")
        readRetries = count("Retries (Read)")
        writeRetries = count("Retries (Write)")
    }
}

/// NVMe SMART data, read on demand rather than during volume enumeration.
public struct NVMeHealth: Sendable, Equatable {
    public let celsius: Int?
    public let warnings: UInt8
    public let spare: UInt8?
    public let used: UInt8
    public let mediaErrors, unsafeShutdowns: UInt64?
    public let written: Int64?

    init?(_ log: DriveLog) {
        guard log.kelvin != 0 || log.spare != 0 || log.used != 0 || log.warnings != 0 || log.writtenUnits != 0 || log.mediaErrors != 0
        else { return nil }
        celsius = log.kelvin > 0 && log.kelvin != .max ? Int(log.kelvin) - 273 : nil
        warnings = log.warnings
        spare = log.spare <= 100 ? log.spare : nil
        used = log.used
        mediaErrors = log.errorsValid ? log.mediaErrors : nil
        unsafeShutdowns = log.shutdownsValid ? log.unsafeShutdowns : nil
        let bytes = log.writtenUnits.multipliedReportingOverflow(by: 512_000)
        written = log.writtenValid && log.writtenUnits > 0 && !bytes.overflow ? Int64(exactly: bytes.partialValue) : nil
    }

    public static func read(_ volume: VolumeInfo) -> Self? {
        guard let bsd = volume.bsdName, let media = RegEntry.media(bsdName: bsd) else { return nil }
        for device in media.ancestry where device.bool("NVMe SMART Capable") {
            var log = DriveLog()
            if readNVMeLog(device.raw, &log) { return Self(log) }
        }
        return nil
    }
}
