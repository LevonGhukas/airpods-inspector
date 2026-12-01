import Foundation
@preconcurrency import IOBluetooth

/// Lists paired Bluetooth devices with the public IOBluetooth API. Read-only: it never opens a
/// connection, pairs, or removes a device.
///
/// In an app bundle this requires `NSBluetoothAlwaysUsageDescription` in Info.plist and the user's
/// Bluetooth permission. IOBluetooth exposes no AirPods battery data and treats the whole set as
/// one device with one address.
public struct BluetoothAdapter: Sendable {
    public init() {}

    @MainActor
    public func pairedDevices() -> [PairedBluetoothDevice] {
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return devices.map { device in
            PairedBluetoothDevice(
                name: device.name ?? device.nameOrAddress ?? "Unknown",
                address: device.addressString?.replacingOccurrences(of: "-", with: ":").uppercased(),
                isConnected: device.isConnected(),
                majorClass: Int(device.deviceClassMajor),
                minorClass: Int(device.deviceClassMinor),
                lastAccess: device.recentAccessDate()
            )
        }
    }
}
