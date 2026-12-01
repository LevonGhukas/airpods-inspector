import Foundation

/// Replaces personal identifiers (device names, Bluetooth addresses, serial numbers) in exported
/// text, so reports can be shared publicly, e.g. in a GitHub issue.
public struct Redactor: Sendable {
    /// (original, replacement) pairs, longest original first so that "Alex's AirPods Case"
    /// is handled before "Alex's AirPods".
    public let replacements: [(String, String)]

    public init(snapshot: InspectionSnapshot) {
        var pairs: [(String, String)] = []
        var nameIndex = 0
        var seenNames = Set<String>()
        let names = snapshot.profiledDevices.map(\.name) + snapshot.pairedDevices.map(\.name)
        for name in names where !name.isEmpty && seenNames.insert(name).inserted {
            nameIndex += 1
            pairs.append((name, "[device-\(nameIndex)]"))
            // JSON output escapes "/" and may contain the typographic apostrophe; cover the escaped form too.
            let escaped = name.replacingOccurrences(of: "/", with: "\\/")
            if escaped != name { pairs.append((escaped, "[device-\(nameIndex)]")) }
        }
        for device in snapshot.profiledDevices {
            if let serial = device.serialNumber { pairs.append((serial, "[serial-set]")) }
            if let serial = device.serialNumberLeft { pairs.append((serial, "[serial-left]")) }
            if let serial = device.serialNumberRight { pairs.append((serial, "[serial-right]")) }
        }
        replacements = pairs.sorted { $0.0.count > $1.0.count }
    }

    public init(replacements: [(String, String)]) {
        self.replacements = replacements.sorted { $0.0.count > $1.0.count }
    }

    private static let macAddressPattern = #"\b[0-9A-Fa-f]{2}([:-])[0-9A-Fa-f]{2}(\1[0-9A-Fa-f]{2}){4}\b"#

    public func redact(_ text: String) -> String {
        var result = text
        for (original, replacement) in replacements {
            result = result.replacingOccurrences(of: original, with: replacement)
        }
        // Any Bluetooth/MAC address, including ones not known to the snapshot.
        result = result.replacingOccurrences(
            of: Self.macAddressPattern, with: "XX:XX:XX:XX:XX:XX", options: .regularExpression)
        return result
    }
}
