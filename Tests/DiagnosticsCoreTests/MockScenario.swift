import Foundation
@testable import DiagnosticsCore

/// Builds synthetic snapshots for engine tests.
/// Every reading is labelled `origin: .mock` — none of this is live device data.
struct MockScenario {
    let start = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00 UTC
    var log = LogObservations()
    var powerSources: [BatteryReading] = []
    var device: ProfiledDevice? = ProfiledDevice(
        name: "Test AirPods", address: "AA:BB:CC:DD:EE:01", isConnected: true,
        vendorID: "0x004C", productID: "0x201B", firmwareVersion: "9B47", caseFirmwareVersion: "9B47",
        services: "0x980019 < HFP AVRCP A2DP AACP GATT ACL >",
        serialNumber: "MOCKSET", serialNumberLeft: "MOCKLEFT", serialNumberRight: "MOCKRIGHT")

    func time(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3600) }

    mutating func battery(
        _ component: Component, _ percent: Int, charging: Bool?, _ sources: ReadingSources, at hours: Double
    ) {
        log.batteryReadings.append(BatteryReading(
            component: component, percent: percent, isCharging: charging, sources: sources,
            observedAt: time(hours), origin: .mock))
    }

    mutating func aacp(_ component: Component, level: Int, _ state: AACPComponentReport.State, at hours: Double) {
        log.aacpReports.append(AACPComponentReport(
            component: component, level: level, state: state, rawState: state.rawValue.capitalized,
            rawStatus: "Good", observedAt: time(hours)))
    }

    mutating func pairing(code: Int, _ name: String, at hours: Double) {
        log.connectionEvents.append(ConnectionEvent(kind: .magicPairing, code: code, detail: name, observedAt: time(hours)))
    }

    mutating func disconnect(at hours: Double) {
        log.connectionEvents.append(ConnectionEvent(kind: .aclDisconnect, code: 10719, detail: "result 0", observedAt: time(hours)))
    }

    mutating func publish(_ component: Component, _ percent: Int, charging: Bool, at hours: Double) {
        powerSources.append(BatteryReading(
            component: component, percent: percent, isCharging: charging, sources: nil,
            observedAt: time(hours), origin: .mock))
    }

    func snapshot(windowHours: Double) -> InspectionSnapshot {
        var log = log
        log.batteryReadings.sort { $0.observedAt < $1.observedAt }
        log.aacpReports.sort { $0.observedAt < $1.observedAt }
        log.connectionEvents.sort { $0.observedAt < $1.observedAt }
        log.queriedFrom = start
        log.queriedTo = time(windowHours)
        return InspectionSnapshot(
            capturedAt: time(windowHours),
            profiledDevices: device.map { [$0] } ?? [],
            powerSourceReadings: powerSources,
            log: log,
            sourceStatuses: [SourceStatus(kind: .mock, available: true, itemCount: 0, detail: "MOCK", checkedAt: start)])
    }

    func context(windowHours: Double, models: DeclaredModels = DeclaredModels()) -> DiagnosticContext {
        DiagnosticContext(snapshot: snapshot(windowHours: windowHours), declaredModels: models, now: time(windowHours))
    }

    // MARK: - Prepared scenarios

    /// Mirrors the failure pattern investigated in docs/INVESTIGATION.md, with synthetic values:
    /// left works and charges normally, drops to 1 %, then is only relayed by the case for days
    /// while the right earbud keeps working. Pairing errors appear later and then resolve.
    static func leftStuckAfterDeepDischarge() -> MockScenario {
        var s = MockScenario()
        // Hours 0–2: both earbuds in use, heard directly.
        for (i, hour) in stride(from: 0.0, through: 2.0, by: 0.25).enumerated() {
            s.battery(.left, 100 - i * 5, charging: false, [.headsetAdvertisement, .aacp], at: hour)
            s.battery(.right, 100 - i * 5, charging: false, [.headsetAdvertisement, .aacp], at: hour)
            s.aacp(.left, level: 100 - i * 5, .discharging, at: hour)
        }
        // Hours 2–3: back in the case, left charges 60 → 100 (relayed by the case).
        for (i, hour) in stride(from: 2.1, through: 3.0, by: 0.1).enumerated() {
            s.battery(.left, min(100, 60 + i * 5), charging: true, .caseAdvertisement, at: hour)
        }
        // Hour 14: last normal value. Hour 17: 1 %.
        s.battery(.left, 97, charging: true, .caseAdvertisement, at: 14)
        // Hours 17–90: left stuck at 1 % via case relay only; right keeps working over the radio.
        for hour in stride(from: 17.0, through: 90.0, by: 2.0) {
            s.battery(.left, 1, charging: true, .caseAdvertisement, at: hour)
            s.battery(.right, 100, charging: true, [.headsetAdvertisement, .caseAdvertisement, .aacp], at: hour + 0.01)
            s.aacp(.left, level: 0, .disconnected, at: hour + 0.02)
        }
        // Hour 85: reset attempts cause pairing errors, later resolved.
        s.pairing(code: 2, "KEY_NOT_FOUND", at: 85)
        s.pairing(code: 2, "KEY_NOT_FOUND", at: 85.1)
        s.pairing(code: 0, "SUCCESS", at: 86)
        s.disconnect(at: 20)
        s.disconnect(at: 60)
        s.publish(.right, 100, charging: true, at: 90)
        s.publish(.chargingCase, 100, charging: true, at: 90)
        return s
    }

    /// Both earbuds and the case behave normally.
    static func healthySet() -> MockScenario {
        var s = MockScenario()
        for (i, hour) in stride(from: 0.0, through: 3.0, by: 0.25).enumerated() {
            s.battery(.left, 100 - i * 4, charging: false, [.headsetAdvertisement, .aacp], at: hour)
            s.battery(.right, 100 - i * 4, charging: false, [.headsetAdvertisement, .aacp], at: hour)
            s.aacp(.left, level: 100 - i * 4, .discharging, at: hour)
        }
        for (i, hour) in stride(from: 3.1, through: 4.0, by: 0.1).enumerated() {
            s.battery(.left, 52 + i * 5, charging: true, [.headsetAdvertisement, .caseAdvertisement], at: hour)
            s.battery(.right, 52 + i * 5, charging: true, [.headsetAdvertisement, .caseAdvertisement], at: hour)
        }
        s.pairing(code: 0, "SUCCESS", at: 0)
        s.publish(.left, 97, charging: true, at: 4)
        s.publish(.right, 97, charging: true, at: 4)
        s.publish(.chargingCase, 80, charging: false, at: 4)
        return s
    }
}
