import Foundation

/// The transport paths a battery value travelled over, as reported in the `sFL` field of
/// `AADeviceBatteryInfo` log lines. The bit values match the log exactly
/// (`0x1 HeadsetAdv`, `0x2 CaseAdv`, `0x4 AACPInfo`).
///
/// This is the key forensic field: a bud whose values arrive *only* via `CaseAdv`
/// is not being heard over its own Bluetooth radio path.
public struct ReadingSources: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The earbuds' own BLE advertisement.
    public static let headsetAdvertisement = ReadingSources(rawValue: 0x1)
    /// The charging case's BLE advertisement, relaying what the case knows about each part.
    public static let caseAdvertisement = ReadingSources(rawValue: 0x2)
    /// The Apple Accessory Control Protocol channel of an active connection.
    public static let aacp = ReadingSources(rawValue: 0x4)

    /// True if the value reached the Mac over a path that requires the earbuds' radio link.
    public var includesBudRadioPath: Bool {
        contains(.headsetAdvertisement) || contains(.aacp)
    }

    /// True if the case advertisement was the only path.
    public var isCaseRelayOnly: Bool { self == .caseAdvertisement }

    public var names: [String] {
        var result: [String] = []
        if contains(.headsetAdvertisement) { result.append("HeadsetAdv") }
        if contains(.caseAdvertisement) { result.append("CaseAdv") }
        if contains(.aacp) { result.append("AACPInfo") }
        return result
    }

    public var summary: String { names.isEmpty ? "none" : names.joined(separator: "+") }

    // Encoded as a readable list of names rather than a bare integer.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let names = try container.decode([String].self)
        var value = ReadingSources()
        for name in names {
            switch name {
            case "HeadsetAdv": value.insert(.headsetAdvertisement)
            case "CaseAdv": value.insert(.caseAdvertisement)
            case "AACPInfo": value.insert(.aacp)
            default: break
            }
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(names)
    }
}

/// A battery percentage for one component at one point in time.
/// Battery *percentage* only — never battery *health*.
public struct BatteryReading: Codable, Sendable, Hashable, Identifiable {
    public var component: Component
    public var percent: Int
    /// `nil` if the source does not say.
    public var isCharging: Bool?
    /// Transport path(s); only known for unified-log readings.
    public var sources: ReadingSources?
    /// When macOS logged / returned this value.
    public var observedAt: Date
    /// The device-side "last seen" timestamp embedded in log lines (`ls:`), if any.
    public var deviceLastSeen: Date?
    public var origin: SourceKind

    public init(
        component: Component, percent: Int, isCharging: Bool?, sources: ReadingSources?,
        observedAt: Date, deviceLastSeen: Date? = nil, origin: SourceKind
    ) {
        self.component = component
        self.percent = percent
        self.isCharging = isCharging
        self.sources = sources
        self.observedAt = observedAt
        self.deviceLastSeen = deviceLastSeen
        self.origin = origin
    }

    public var id: String {
        "\(component.rawValue)|\(observedAt.timeIntervalSince1970)|\(percent)|\(sources?.rawValue ?? -1)|\(origin.rawValue)"
    }

    /// True if this reading proves the bud was heard over its radio path.
    public var provesBudRadioPath: Bool { sources?.includesBudRadioPath ?? false }

    /// The parts of a reading that matter for "did anything change?" comparisons.
    func sameValue(as other: BatteryReading) -> Bool {
        component == other.component && percent == other.percent
            && isCharging == other.isCharging && sources == other.sources && origin == other.origin
    }
}

/// What the primary earbud reported about a component over AACP
/// (`Update with AACP battery info: id-4(Left) level-0 state-4(Disconnected) status-1(Good)`).
public struct AACPComponentReport: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        case charging, discharging, disconnected, other
    }

    public var component: Component
    public var level: Int
    public var state: State
    public var rawState: String
    /// The `status-N(...)` field. Observed to stay "Good" even while a bud was disconnected,
    /// so it is recorded but never interpreted as battery health.
    public var rawStatus: String
    public var observedAt: Date

    public init(component: Component, level: Int, state: State, rawState: String, rawStatus: String, observedAt: Date) {
        self.component = component
        self.level = level
        self.state = state
        self.rawState = rawState
        self.rawStatus = rawStatus
        self.observedAt = observedAt
    }
}

/// `primary bud state = in case, secondary bud state = unknown`
public struct BudStateObservation: Codable, Sendable, Hashable {
    public var primaryState: String
    public var secondaryState: String
    public var observedAt: Date

    public init(primaryState: String, secondaryState: String, observedAt: Date) {
        self.primaryState = primaryState
        self.secondaryState = secondaryState
        self.observedAt = observedAt
    }
}

/// Pairing / link events from `bluetoothd`.
public struct ConnectionEvent: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// `Magic pairing completed with device ... status:N, NAME`
        case magicPairing
        /// `ACL disconnected: ADDR, result N, reason N`
        case aclDisconnect
    }

    public var kind: Kind
    public var code: Int
    public var detail: String
    public var observedAt: Date

    public init(kind: Kind, code: Int, detail: String, observedAt: Date) {
        self.kind = kind
        self.code = code
        self.detail = detail
        self.observedAt = observedAt
    }

    public var isError: Bool {
        switch kind {
        case .magicPairing: code != 0
        case .aclDisconnect: true
        }
    }
}

/// `Airpods fw version is 9B47, ...`
public struct FirmwareObservation: Codable, Sendable, Hashable {
    public var version: String
    public var observedAt: Date
    public var origin: SourceKind

    public init(version: String, observedAt: Date, origin: SourceKind) {
        self.version = version
        self.observedAt = observedAt
        self.origin = origin
    }
}

/// `Power source unpublish for battery: Left` — macOS stopped publishing a component's battery.
public struct UnpublishEvent: Codable, Sendable, Hashable {
    public var component: Component
    public var observedAt: Date

    public init(component: Component, observedAt: Date) {
        self.component = component
        self.observedAt = observedAt
    }
}

/// Everything extracted from the unified log for a time window.
public struct LogObservations: Codable, Sendable, Hashable {
    public var batteryReadings: [BatteryReading] = []
    public var aacpReports: [AACPComponentReport] = []
    public var budStates: [BudStateObservation] = []
    public var connectionEvents: [ConnectionEvent] = []
    public var firmware: [FirmwareObservation] = []
    public var unpublishEvents: [UnpublishEvent] = []
    /// Marketing name as logged (`PrNm AirPods 4 (ANC)`), latest seen.
    public var productName: String?
    /// Device identifiers (UUIDs) learned to belong to the inspected AirPods. Passed into later,
    /// shorter log windows so they can filter messages that carry only an identifier.
    public var deviceIdentifiers: [String] = []
    /// The window that was queried (not necessarily the span of returned events).
    public var queriedFrom: Date?
    public var queriedTo: Date?

    public init() {}

    public var isEmpty: Bool {
        batteryReadings.isEmpty && aacpReports.isEmpty && budStates.isEmpty
            && connectionEvents.isEmpty && firmware.isEmpty && unpublishEvents.isEmpty
    }

    /// Appends a later window, keeping every list sorted and free of exact duplicates.
    public mutating func merge(_ other: LogObservations) {
        batteryReadings = Self.mergeSorted(batteryReadings, other.batteryReadings, by: \.observedAt)
        aacpReports = Self.mergeSorted(aacpReports, other.aacpReports, by: \.observedAt)
        budStates = Self.mergeSorted(budStates, other.budStates, by: \.observedAt)
        connectionEvents = Self.mergeSorted(connectionEvents, other.connectionEvents, by: \.observedAt)
        firmware = Self.mergeSorted(firmware, other.firmware, by: \.observedAt)
        unpublishEvents = Self.mergeSorted(unpublishEvents, other.unpublishEvents, by: \.observedAt)
        productName = other.productName ?? productName
        deviceIdentifiers = Array(Set(deviceIdentifiers).union(other.deviceIdentifiers)).sorted()
        queriedFrom = [queriedFrom, other.queriedFrom].compactMap { $0 }.min()
        queriedTo = [queriedTo, other.queriedTo].compactMap { $0 }.max()
    }

    private static func mergeSorted<T: Hashable>(_ a: [T], _ b: [T], by key: (T) -> Date) -> [T] {
        var seen = Set<T>()
        return (a + b).filter { seen.insert($0).inserted }.sorted { key($0) < key($1) }
    }
}
