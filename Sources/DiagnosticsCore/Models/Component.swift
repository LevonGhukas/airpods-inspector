import Foundation

/// One physical part of an AirPods set.
public enum Component: String, Codable, Sendable, CaseIterable, Identifiable, Comparable {
    case left
    case right
    case chargingCase = "case"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .left: "Left AirPod"
        case .right: "Right AirPod"
        case .chargingCase: "Charging Case"
        }
    }

    /// For use mid-sentence: "the left AirPod".
    public var lowercaseName: String {
        switch self {
        case .left: "left AirPod"
        case .right: "right AirPod"
        case .chargingCase: "charging case"
        }
    }

    /// The other earbud; `nil` for the case.
    public var otherBud: Component? {
        switch self {
        case .left: .right
        case .right: .left
        case .chargingCase: nil
        }
    }

    public var isBud: Bool { self != .chargingCase }

    /// `L` / `R` / `C` as used in `AADeviceBatteryInfo` log lines.
    public init?(logLetter: String) {
        switch logLetter {
        case "L": self = .left
        case "R": self = .right
        case "C": self = .chargingCase
        default: return nil
        }
    }

    /// `Left` / `Right` / `Case` as used by power-source `Part Identifier` and AACP log lines.
    public init?(partIdentifier: String) {
        switch partIdentifier.lowercased() {
        case "left": self = .left
        case "right": self = .right
        case "case": self = .chargingCase
        default: return nil
        }
    }

    private var sortOrder: Int {
        switch self {
        case .left: 0
        case .right: 1
        case .chargingCase: 2
        }
    }

    public static func < (lhs: Component, rhs: Component) -> Bool { lhs.sortOrder < rhs.sortOrder }
}
