import Foundation

/// One accessory power source plus the identity fields needed to tell AirPods sets apart.
public struct PowerSourceEntry: Sendable, Hashable {
    public let reading: BatteryReading
    /// Same value as the device UUID in unified-log lines (`AADevice id:`), for the earbuds and case of one set.
    public let accessoryIdentifier: String?
    /// Groups the parts of one set within a single query. It changes over time, so never store it as identity.
    public let groupIdentifier: String?
    public let name: String?
}

/// Converts IOKit accessory power-source dictionaries into battery readings.
public enum PowerSourceParser {
    /// Apple's Bluetooth SIG company identifier (0x004C = 76).
    static let appleVendorID = 76

    /// Each dictionary is one power source as returned by `IOPSGetPowerSourceDescription`.
    /// Only Apple accessory sources with a recognised `Part Identifier` are kept.
    public static func entries(from descriptions: [[String: Any]], observedAt: Date) -> [PowerSourceEntry] {
        descriptions.compactMap { description in
            guard (description["Type"] as? String) == "Accessory Source",
                  (description["Vendor ID"] as? Int) == appleVendorID,
                  let part = description["Part Identifier"] as? String,
                  let component = Component(partIdentifier: part),
                  let capacity = description["Current Capacity"] as? Int,
                  (0...100).contains(capacity)
            else { return nil }

            let charging: Bool? = (description["Is Charging"] as? Bool)
                ?? (description["Is Charging"] as? Int).map { $0 != 0 }
            let reading = BatteryReading(
                component: component, percent: capacity, isCharging: charging, sources: nil,
                observedAt: observedAt, origin: .accessoryPowerSources)
            return PowerSourceEntry(
                reading: reading,
                accessoryIdentifier: (description["Accessory Identifier"] as? String)?.uppercased(),
                groupIdentifier: description["Group Identifier"] as? String,
                name: description["Name"] as? String)
        }
    }

    /// All readings, without telling sets apart. Use `select` when more than one set may be present.
    public static func readings(from descriptions: [[String: Any]], observedAt: Date) -> [BatteryReading] {
        entries(from: descriptions, observedAt: observedAt).map(\.reading).sorted { $0.component < $1.component }
    }

    /// The readings of exactly one AirPods set.
    ///
    /// macOS publishes Left/Right/Case for *every* nearby set, so parts must be matched to the inspected
    /// device: first by accessory identifier (= the device UUID learned from the log), then by name
    /// ("Name" for the earbuds, "Name Case" for the case). If neither matches and several sets are
    /// present, nothing is returned rather than guessing.
    public static func select(_ entries: [PowerSourceEntry], deviceName: String?, deviceIdentifiers: Set<String>) -> [BatteryReading] {
        let groups = Dictionary(grouping: entries) { $0.groupIdentifier ?? $0.accessoryIdentifier ?? "ungrouped" }
        let identifiers = Set(deviceIdentifiers.map { $0.uppercased() })

        let byIdentifier = groups.values.filter { group in
            group.contains { $0.accessoryIdentifier.map(identifiers.contains) ?? false }
        }
        let byName = groups.values.filter { group in
            guard let deviceName else { return false }
            return group.contains { $0.name == deviceName || $0.name == deviceName + " Case" }
        }
        let chosen: [PowerSourceEntry]?
        if byIdentifier.count == 1 {
            chosen = byIdentifier.first
        } else if byName.count == 1 {
            chosen = byName.first
        } else if groups.count == 1, byIdentifier.isEmpty, byName.isEmpty, deviceName == nil {
            chosen = groups.values.first   // only one set and nothing to match against
        } else {
            chosen = nil
        }
        return (chosen ?? []).map(\.reading).sorted { $0.component < $1.component }
    }
}
