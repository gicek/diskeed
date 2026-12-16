import Foundation
import IOKit

/// A thin wrapper around an IORegistry entry.
final class RegEntry {
    let raw: io_registry_entry_t
    init(adopting raw: io_registry_entry_t) { self.raw = raw }
    deinit { IOObjectRelease(raw) }

    static func services(_ cls: String) -> [RegEntry] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return [] }
        return drain(it)
    }

    static func media(bsdName: String) -> RegEntry? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, bsdName))
        return s == 0 ? nil : RegEntry(adopting: s)
    }

    private static func drain(_ it: io_iterator_t) -> [RegEntry] {
        defer { IOObjectRelease(it) }
        var out: [RegEntry] = []
        while case let e = IOIteratorNext(it), e != 0 { out.append(RegEntry(adopting: e)) }
        return out
    }

    /// Nil if the registry does not tell, so that two entries never share a made-up ID.
    var id: UInt64? {
        var v: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(raw, &v) == KERN_SUCCESS ? v : nil
    }
    lazy var className: String = IOObjectCopyClass(raw)?.takeRetainedValue() as String? ?? ""
    var name: String {
        var buf = [CChar](repeating: 0, count: 128)
        IORegistryEntryGetName(raw, &buf)
        return String(cBuffer: buf)
    }

    subscript(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(raw, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    func string(_ k: String) -> String? { self[k] as? String }
    func int(_ k: String) -> Int? { (self[k] as? NSNumber)?.intValue }
    /// For flags: one that is missing is not set.
    func bool(_ k: String) -> Bool { (self[k] as? NSNumber)?.boolValue ?? false }
    func strings(_ k: String) -> [String] { self[k] as? [String] ?? [] }
    func dict(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }
    func isKind(of cls: String) -> Bool { IOObjectConformsTo(raw, cls) != 0 }

    var parent: RegEntry? {
        var p: io_registry_entry_t = 0
        return IORegistryEntryGetParentEntry(raw, kIOServicePlane, &p) == KERN_SUCCESS ? RegEntry(adopting: p) : nil
    }

    /// The entry itself, followed by its parents.
    var ancestry: [RegEntry] {
        var out: [RegEntry] = [self]
        while let p = out.last?.parent, out.count < 80 { out.append(p) }
        return out
    }

    var children: [RegEntry] {
        var it: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(raw, kIOServicePlane, &it) == KERN_SUCCESS else { return [] }
        return Self.drain(it)
    }
}
