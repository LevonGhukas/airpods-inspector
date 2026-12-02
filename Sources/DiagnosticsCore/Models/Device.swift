import Foundation

/// An AirPods-like device as described by `system_profiler SPBluetoothDataType`.
public struct ProfiledDevice: Codable, Sendable, Hashable {
    public var name: String
    public var address: String?
    public var isConnected: Bool
    public var vendorID: String?
    public var productID: String?
    public var firmwareVersion: String?
    public var caseFirmwareVersion: String?
    public var minorType: String?
    public var services: String?
    public var rssi: Int?
    public var serialNumber: String?
    public var serialNumberLeft: String?
    public var serialNumberRight: String?
    public var batteryLeft: Int?
    public var batteryRight: Int?
    public var batteryCase: Int?

    public init(
        name: String, address: String? = nil, isConnected: Bool, vendorID: String? = nil,
        productID: String? = nil, firmwareVersion: String? = nil, caseFirmwareVersion: String? = nil,
        minorType: String? = nil, services: String? = nil, rssi: Int? = nil, serialNumber: String? = nil,
        serialNumberLeft: String? = nil, serialNumberRight: String? = nil,
        batteryLeft: Int? = nil, batteryRight: Int? = nil, batteryCase: Int? = nil
    ) {
        self.name = name
        self.address = address
        self.isConnected = isConnected
        self.vendorID = vendorID
        self.productID = productID
        self.firmwareVersion = firmwareVersion
        self.caseFirmwareVersion = caseFirmwareVersion
        self.minorType = minorType
        self.services = services
        self.rssi = rssi
        self.serialNumber = serialNumber
        self.serialNumberLeft = serialNumberLeft
        self.serialNumberRight = serialNumberRight
        self.batteryLeft = batteryLeft
        self.batteryRight = batteryRight
        self.batteryCase = batteryCase
    }

    public var isApple: Bool { vendorID?.lowercased() == "0x004c" }

    /// Product ID as an integer (`"0x201B"` → 8219).
    public var productIDValue: Int? {
        guard let productID else { return nil }
        let hex = productID.lowercased().hasPrefix("0x") ? String(productID.dropFirst(2)) : productID
        return Int(hex, radix: 16)
    }

    /// Apple devices that speak AACP or carry per-bud serials are treated as AirPods-family headphones.
    public var looksLikeAirPods: Bool {
        guard isApple else { return false }
        if serialNumberLeft != nil || serialNumberRight != nil { return true }
        return services?.contains("AACP") ?? false
    }

    public func battery(for component: Component) -> Int? {
        switch component {
        case .left: batteryLeft
        case .right: batteryRight
        case .chargingCase: batteryCase
        }
    }

    public func serial(for component: Component) -> String? {
        switch component {
        case .left: serialNumberLeft
        case .right: serialNumberRight
        case .chargingCase: nil
        }
    }
}

/// An AirPods charging case connected to the Mac with a cable, as listed by `system_profiler SPUSBHostDataType`.
/// Its USB serial number equals the set serial number Bluetooth reports (`device_serialNumber`),
/// which is how a cable-connected case is matched to its AirPods set (verified on macOS 26.5).
public struct USBChargingCase: Codable, Sendable, Hashable {
    public var name: String
    public var productID: String?
    public var serialNumber: String

    public init(name: String, productID: String?, serialNumber: String) {
        self.name = name
        self.productID = productID
        self.serialNumber = serialNumber
    }
}

/// A paired device as returned by the public IOBluetooth API.
public struct PairedBluetoothDevice: Codable, Sendable, Hashable {
    public var name: String
    public var address: String?
    public var isConnected: Bool
    public var majorClass: Int
    public var minorClass: Int
    public var lastAccess: Date?

    public init(name: String, address: String?, isConnected: Bool, majorClass: Int, minorClass: Int, lastAccess: Date?) {
        self.name = name
        self.address = address
        self.isConnected = isConnected
        self.majorClass = majorClass
        self.minorClass = minorClass
        self.lastAccess = lastAccess
    }

    /// Bluetooth major device class 4 = Audio/Video.
    public var isAudio: Bool { majorClass == 4 }
}

/// Model numbers the user typed in (they are printed on the parts but not exposed by macOS).
public struct DeclaredModels: Codable, Sendable, Hashable {
    public var left: String
    public var right: String
    public var chargingCase: String

    public init(left: String = "", right: String = "", chargingCase: String = "") {
        self.left = left
        self.right = right
        self.chargingCase = chargingCase
    }

    public var isEmpty: Bool {
        left.trimmingCharacters(in: .whitespaces).isEmpty
            && right.trimmingCharacters(in: .whitespaces).isEmpty
            && chargingCase.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// All data collected in one inspection pass.
public struct InspectionSnapshot: Codable, Sendable {
    public var capturedAt: Date
    public var profiledDevices: [ProfiledDevice]
    public var pairedDevices: [PairedBluetoothDevice]
    public var powerSourceReadings: [BatteryReading]
    public var log: LogObservations
    public var sourceStatuses: [SourceStatus]
    /// Bluetooth address of the AirPods set being diagnosed. When set, only that set is used, even if
    /// it is no longer paired (then `primaryAirPods` is nil, which correctly means "not paired").
    public var targetAddress: String?
    /// Charging cases connected by cable.
    public var usbCases: [USBChargingCase]

    public init(
        capturedAt: Date, profiledDevices: [ProfiledDevice] = [], pairedDevices: [PairedBluetoothDevice] = [],
        powerSourceReadings: [BatteryReading] = [], log: LogObservations = LogObservations(),
        sourceStatuses: [SourceStatus] = [], targetAddress: String? = nil, usbCases: [USBChargingCase] = []
    ) {
        self.targetAddress = targetAddress?.uppercased()
        self.usbCases = usbCases
        self.capturedAt = capturedAt
        self.profiledDevices = profiledDevices
        self.pairedDevices = pairedDevices
        self.powerSourceReadings = powerSourceReadings
        self.log = log
        self.sourceStatuses = sourceStatuses
    }

    /// All AirPods-family sets this Mac knows.
    public var airPodsDevices: [ProfiledDevice] { profiledDevices.filter(\.looksLikeAirPods) }

    /// The AirPods set being diagnosed: the target set if one was chosen, otherwise the default choice.
    public var primaryAirPods: ProfiledDevice? {
        if let targetAddress {
            return airPodsDevices.first { $0.address?.uppercased() == targetAddress }
        }
        return Self.defaultTarget(in: airPodsDevices, usbCases: usbCases)
    }

    /// True if this set's charging case is connected to the Mac by cable.
    public func isConnectedByCable(_ device: ProfiledDevice) -> Bool {
        Self.isConnectedByCable(device, usbCases: usbCases)
    }

    static func isConnectedByCable(_ device: ProfiledDevice, usbCases: [USBChargingCase]) -> Bool {
        guard let serial = device.serialNumber?.uppercased(), !serial.isEmpty else { return false }
        return usbCases.contains { $0.serialNumber.uppercased() == serial }
    }

    /// Default when the user has not chosen: the set whose case is on a cable, then a set connected
    /// over Bluetooth, then the first known.
    public static func defaultTarget(in devices: [ProfiledDevice], usbCases: [USBChargingCase] = []) -> ProfiledDevice? {
        devices.first { isConnectedByCable($0, usbCases: usbCases) }
            ?? devices.first(where: \.isConnected)
            ?? devices.first
    }
}
