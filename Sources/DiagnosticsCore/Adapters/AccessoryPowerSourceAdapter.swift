import Foundation
import IOKit.ps

/// Reads per-part AirPods batteries from IOKit's power-source registry.
///
/// ⚠️ UNDOCUMENTED INTERFACE. The public `IOPSCopyPowerSourcesInfo()` does not return accessory
/// batteries. This adapter resolves `IOPSCopyPowerSourcesByType` at runtime with `dlsym` and asks
/// for type `0x4` (`kIOPSSourceForAccessories` in Apple's private header). This is the same data
/// `pmset -g accps` prints. It is read-only, needs no privileges, and was verified on macOS 26.5,
/// but Apple may remove or change it at any time; the adapter then reports itself as unavailable.
public struct AccessoryPowerSourceAdapter: Sendable {
    /// `kIOPSSourceForAccessories` from IOPowerSourcesPrivate.h.
    static let accessorySourceType: Int32 = 0x4

    public init() {}

    private typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?

    /// Raw dictionaries, exposed for diagnostics display.
    public func fetchDescriptions() throws -> [[String: Any]] {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else {
            throw AdapterError.unavailable("IOKit could not be opened")
        }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "IOPSCopyPowerSourcesByType") else {
            throw AdapterError.unavailable("IOPSCopyPowerSourcesByType is not exported on this macOS version")
        }
        let copyByType = unsafeBitCast(symbol, to: CopyByType.self)
        guard let info = copyByType(Self.accessorySourceType)?.takeRetainedValue() else {
            throw AdapterError.unavailable("IOPSCopyPowerSourcesByType returned no data")
        }
        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return []
        }
        return list.compactMap { source in
            IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
        }
    }

    /// All accessory power sources with their identity fields (all nearby sets).
    public func fetchEntries(observedAt: Date = Date()) throws -> [PowerSourceEntry] {
        PowerSourceParser.entries(from: try fetchDescriptions(), observedAt: observedAt)
    }
}
