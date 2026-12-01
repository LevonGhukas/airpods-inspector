import Foundation

/// Parses `system_profiler SPBluetoothDataType -json`.
///
/// RELIABILITY: the tool is public, but its JSON keys (`device_batteryLevelLeft`, …) are not
/// documented and have been renamed between macOS releases before. Missing keys produce `nil`.
public enum SystemProfilerParser {
    public enum ParseError: Error, LocalizedError {
        case notJSON
        case unexpectedShape(String)

        public var errorDescription: String? {
            switch self {
            case .notJSON: "system_profiler output is not valid JSON"
            case .unexpectedShape(let detail): "Unexpected system_profiler JSON shape: \(detail)"
            }
        }
    }

    public static func parse(_ data: Data) throws -> [ProfiledDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.notJSON
        }
        guard let sections = root["SPBluetoothDataType"] as? [[String: Any]] else {
            throw ParseError.unexpectedShape("missing SPBluetoothDataType array")
        }

        var devices: [ProfiledDevice] = []
        for section in sections {
            for (key, connected) in [("device_connected", true), ("device_not_connected", false)] {
                // Each list entry is a single-key dictionary: { "<device name>": { properties } }.
                guard let entries = section[key] as? [[String: Any]] else { continue }
                for entry in entries {
                    for (name, value) in entry {
                        guard let properties = value as? [String: Any] else { continue }
                        devices.append(device(named: name, properties: properties, connected: connected))
                    }
                }
            }
        }
        return devices
    }

    private static func device(named name: String, properties p: [String: Any], connected: Bool) -> ProfiledDevice {
        func string(_ key: String) -> String? { p[key] as? String }
        return ProfiledDevice(
            name: name,
            address: string("device_address"),
            isConnected: connected,
            vendorID: string("device_vendorID"),
            productID: string("device_productID"),
            firmwareVersion: string("device_firmwareVersion"),
            caseFirmwareVersion: string("device_caseVersion"),
            minorType: string("device_minorType"),
            services: string("device_services"),
            rssi: string("device_rssi").flatMap { Int($0) },
            serialNumber: string("device_serialNumber"),
            serialNumberLeft: string("device_serialNumberLeft"),
            serialNumberRight: string("device_serialNumberRight"),
            batteryLeft: percent(string("device_batteryLevelLeft")),
            batteryRight: percent(string("device_batteryLevelRight")),
            batteryCase: percent(string("device_batteryLevelCase"))
        )
    }

    /// `"100%"` → 100. Anything else → nil (never a guessed value).
    static func percent(_ text: String?) -> Int? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("%"), let value = Int(trimmed.dropLast()), (0...100).contains(value) else {
            return nil
        }
        return value
    }
}
