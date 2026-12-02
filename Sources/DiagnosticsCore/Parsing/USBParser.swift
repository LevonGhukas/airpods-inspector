import Foundation

/// Finds AirPods charging cases in `system_profiler SPUSBHostDataType -json` (macOS 15+) or
/// `SPUSBDataType -json` (older macOS). Keys differ between the two, so both spellings are accepted.
public enum USBParser {
    public static func chargingCases(from data: Data) throws -> [USBChargingCase] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            throw SystemProfilerParser.ParseError.notJSON
        }
        var found: [USBChargingCase] = []
        collect(root, into: &found)
        return found
    }

    private static func collect(_ node: Any, into found: inout [USBChargingCase]) {
        if let dict = node as? [String: Any] {
            let name = dict["_name"] as? String ?? ""
            let vendor = ((dict["USBDeviceKeyVendorID"] ?? dict["vendor_id"]) as? String ?? "").lowercased()
            let serial = (dict["USBDeviceKeySerialNumber"] ?? dict["serial_num"]) as? String
            if name.localizedCaseInsensitiveContains("Charging Case"), vendor.contains("05ac"),
               let serial, !serial.isEmpty {
                found.append(USBChargingCase(
                    name: name, productID: (dict["USBDeviceKeyProductID"] ?? dict["product_id"]) as? String,
                    serialNumber: serial))
            }
            for value in dict.values { collect(value, into: &found) }
        } else if let array = node as? [Any] {
            for value in array { collect(value, into: &found) }
        }
    }
}
