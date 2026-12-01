import Foundation

/// Converts IOKit accessory power-source dictionaries into battery readings.
public enum PowerSourceParser {
    /// Apple's Bluetooth SIG company identifier (0x004C = 76).
    static let appleVendorID = 76

    /// Each dictionary is one power source as returned by `IOPSGetPowerSourceDescription`.
    /// Only Apple accessory sources with a recognised `Part Identifier` are kept.
    public static func readings(from descriptions: [[String: Any]], observedAt: Date) -> [BatteryReading] {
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
            return BatteryReading(
                component: component,
                percent: capacity,
                isCharging: charging,
                sources: nil,
                observedAt: observedAt,
                origin: .accessoryPowerSources
            )
        }
        .sorted { $0.component < $1.component }
    }
}
