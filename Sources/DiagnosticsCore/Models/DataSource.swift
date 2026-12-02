import Foundation

/// Where an observation came from. Every value shown to the user carries one of these,
/// so a reader can always judge how much to trust it.
public enum SourceKind: String, Codable, Sendable, CaseIterable {
    case unifiedLog
    case accessoryPowerSources
    case systemProfiler
    case ioBluetooth
    case usb
    /// Values typed in by the user (e.g. model numbers printed on the parts).
    case userInput
    /// Synthetic data used by tests and previews. Never produced by a live adapter.
    case mock

    public var displayName: String {
        switch self {
        case .unifiedLog: "Unified log (bluetoothd / audioaccessoryd)"
        case .accessoryPowerSources: "IOKit accessory power sources"
        case .systemProfiler: "system_profiler SPBluetoothDataType"
        case .ioBluetooth: "IOBluetooth framework"
        case .usb: "system_profiler SPUSBHostDataType"
        case .userInput: "Entered by user"
        case .mock: "MOCK DATA"
        }
    }

    public var reliability: Reliability {
        switch self {
        case .unifiedLog: .publicToolUndocumentedFormat
        case .accessoryPowerSources: .undocumentedAPI
        case .systemProfiler: .publicToolUndocumentedFormat
        case .ioBluetooth: .publicAPI
        case .usb: .publicToolUndocumentedFormat
        case .userInput: .userDeclared
        case .mock: .mockData
        }
    }
}

/// How stable an interface is across macOS releases.
public enum Reliability: String, Codable, Sendable {
    /// Documented Apple API.
    case publicAPI
    /// A public command-line tool whose output format/message text is not documented and may change.
    case publicToolUndocumentedFormat
    /// An exported but undocumented function. May disappear or change behaviour in any macOS update.
    case undocumentedAPI
    /// Typed in by the user; not verified by the system.
    case userDeclared
    case mockData

    public var displayName: String {
        switch self {
        case .publicAPI: "Public API"
        case .publicToolUndocumentedFormat: "Public tool, undocumented format"
        case .undocumentedAPI: "Undocumented API"
        case .userDeclared: "User-declared"
        case .mockData: "Mock data"
        }
    }
}

/// Result of querying one adapter during a refresh.
public struct SourceStatus: Codable, Sendable, Hashable, Identifiable {
    public var id: SourceKind { kind }
    public var kind: SourceKind
    public var available: Bool
    public var itemCount: Int
    public var detail: String
    public var checkedAt: Date

    public init(kind: SourceKind, available: Bool, itemCount: Int, detail: String, checkedAt: Date) {
        self.kind = kind
        self.available = available
        self.itemCount = itemCount
        self.detail = detail
        self.checkedAt = checkedAt
    }
}
