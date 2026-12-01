import Foundation

/// Runs all adapters and assembles one `InspectionSnapshot`.
/// A failing adapter never aborts the inspection; it is recorded in `sourceStatuses`.
public struct Inspector: Sendable {
    public let systemProfiler: SystemProfilerAdapter
    public let unifiedLog: UnifiedLogAdapter
    public let powerSources: AccessoryPowerSourceAdapter
    public let bluetooth: BluetoothAdapter

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        systemProfiler = SystemProfilerAdapter(runner: runner)
        unifiedLog = UnifiedLogAdapter(runner: runner)
        powerSources = AccessoryPowerSourceAdapter()
        bluetooth = BluetoothAdapter()
    }

    /// Full inspection: device info, current batteries, and `logHistory` seconds of log events.
    public func inspect(logHistory: TimeInterval, now: Date = Date()) async -> InspectionSnapshot {
        var snapshot = InspectionSnapshot(capturedAt: now)

        // 1. system_profiler first: it provides the Bluetooth address used to filter log events.
        let profiler = await Task.detached { [systemProfiler] in
            Result { try systemProfiler.fetch() }
        }.value
        switch profiler {
        case .success(let devices):
            snapshot.profiledDevices = devices
            let airPods = devices.filter(\.looksLikeAirPods)
            snapshot.sourceStatuses.append(SourceStatus(
                kind: .systemProfiler, available: true, itemCount: airPods.count,
                detail: airPods.isEmpty ? "No AirPods-family device listed" : "\(airPods.count) AirPods-family device(s)",
                checkedAt: now))
        case .failure(let error):
            snapshot.sourceStatuses.append(SourceStatus(
                kind: .systemProfiler, available: false, itemCount: 0,
                detail: error.localizedDescription, checkedAt: now))
        }
        let address = snapshot.primaryAirPods?.address

        // 2. Log history and power sources in parallel (both are blocking calls).
        async let logResult = fetchLog(from: now.addingTimeInterval(-logHistory), to: nil, deviceAddress: address)
        async let powerResult = fetchPowerSources(observedAt: now)

        // 3. IOBluetooth must be used from the main thread.
        let paired = await MainActor.run { bluetooth.pairedDevices() }
        snapshot.pairedDevices = paired
        snapshot.sourceStatuses.append(SourceStatus(
            kind: .ioBluetooth, available: true, itemCount: paired.count,
            detail: "\(paired.count) paired device(s), \(paired.filter(\.isConnected).count) connected", checkedAt: now))

        let (log, logStatus) = await logResult
        snapshot.log = log
        snapshot.sourceStatuses.append(logStatus)

        let (power, powerStatus) = await powerResult
        snapshot.powerSourceReadings = power
        snapshot.sourceStatuses.append(powerStatus)

        snapshot.sourceStatuses.sort { $0.kind.rawValue < $1.kind.rawValue }
        return snapshot
    }

    public func fetchLog(
        from start: Date, to end: Date?, deviceAddress: String?, knownDeviceIdentifiers: Set<String> = []
    ) async -> (LogObservations, SourceStatus) {
        let checkedAt = Date()
        let result = await Task.detached { [unifiedLog] in
            Result { try unifiedLog.fetch(from: start, to: end, deviceAddress: deviceAddress, knownDeviceIdentifiers: knownDeviceIdentifiers) }
        }.value
        switch result {
        case .success(let observations):
            return (observations, SourceStatus(
                kind: .unifiedLog, available: true, itemCount: observations.batteryReadings.count,
                detail: "\(observations.batteryReadings.count) battery readings, \(observations.aacpReports.count) AACP reports, \(observations.connectionEvents.count) connection events",
                checkedAt: checkedAt))
        case .failure(let error):
            var empty = LogObservations()
            empty.queriedFrom = start
            empty.queriedTo = end ?? checkedAt
            return (empty, SourceStatus(
                kind: .unifiedLog, available: false, itemCount: 0, detail: error.localizedDescription, checkedAt: checkedAt))
        }
    }

    public func fetchPowerSources(observedAt: Date) async -> ([BatteryReading], SourceStatus) {
        let result = await Task.detached { [powerSources] in
            Result { try powerSources.fetch(observedAt: observedAt) }
        }.value
        switch result {
        case .success(let readings):
            let parts = readings.map(\.component.displayName).joined(separator: ", ")
            return (readings, SourceStatus(
                kind: .accessoryPowerSources, available: true, itemCount: readings.count,
                detail: readings.isEmpty ? "No accessory batteries published" : "Published: \(parts)",
                checkedAt: observedAt))
        case .failure(let error):
            return ([], SourceStatus(
                kind: .accessoryPowerSources, available: false, itemCount: 0,
                detail: error.localizedDescription, checkedAt: observedAt))
        }
    }
}
