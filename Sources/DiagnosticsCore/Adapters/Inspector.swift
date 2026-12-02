import Foundation

/// Runs all adapters and assembles one `InspectionSnapshot`.
/// A failing adapter never aborts the inspection; it is recorded in `sourceStatuses`.
public struct Inspector: Sendable {
    public let systemProfiler: SystemProfilerAdapter
    public let unifiedLog: UnifiedLogAdapter
    public let powerSources: AccessoryPowerSourceAdapter
    public let bluetooth: BluetoothAdapter
    public let usb: USBAdapter

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        systemProfiler = SystemProfilerAdapter(runner: runner)
        usb = USBAdapter(runner: runner)
        unifiedLog = UnifiedLogAdapter(runner: runner)
        powerSources = AccessoryPowerSourceAdapter()
        bluetooth = BluetoothAdapter()
    }

    /// Full inspection: device info, current batteries, and `logHistory` seconds of log events.
    /// - Parameter preferredAddress: the AirPods set to diagnose. If nil, the connected set (or the first
    ///   known one) is chosen. If given, it is kept even when that set is not paired any more.
    public func inspect(logHistory: TimeInterval, preferredAddress: String? = nil, now: Date = Date()) async -> InspectionSnapshot {
        var snapshot = InspectionSnapshot(capturedAt: now)

        // 1. system_profiler first: it provides the Bluetooth address used to filter log events.
        //    The USB scan (which case is on a cable) runs at the same time.
        async let usbResult = Task.detached { [usb] in Result { try usb.fetch() } }.value
        let profiler = await Task.detached { [systemProfiler] in
            Result { try systemProfiler.fetch() }
        }.value
        switch await usbResult {
        case .success(let cases):
            snapshot.usbCases = cases
            snapshot.sourceStatuses.append(SourceStatus(
                kind: .usb, available: true, itemCount: cases.count,
                detail: cases.isEmpty ? "No AirPods case connected by cable" : "Connected by cable: \(cases.map(\.name).joined(separator: ", "))",
                checkedAt: now))
        case .failure(let error):
            snapshot.sourceStatuses.append(SourceStatus(
                kind: .usb, available: false, itemCount: 0, detail: error.localizedDescription, checkedAt: now))
        }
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
        snapshot.targetAddress = preferredAddress?.uppercased()
            ?? InspectionSnapshot.defaultTarget(in: snapshot.airPodsDevices, usbCases: snapshot.usbCases)?.address?.uppercased()
        let deviceName = snapshot.primaryAirPods?.name

        // 2. IOBluetooth must be used from the main thread.
        let paired = await MainActor.run { bluetooth.pairedDevices() }
        snapshot.pairedDevices = paired
        snapshot.sourceStatuses.append(SourceStatus(
            kind: .ioBluetooth, available: true, itemCount: paired.count,
            detail: "\(paired.count) paired device(s), \(paired.filter(\.isConnected).count) connected", checkedAt: now))

        // Without a target set, log events and power sources cannot be attributed to any set:
        // reading them unfiltered would mix in whatever AirPods happen to be nearby.
        guard let address = snapshot.targetAddress else {
            let detail = "Skipped: no AirPods set is paired or selected, so events cannot be attributed to a set"
            snapshot.sourceStatuses.append(SourceStatus(kind: .unifiedLog, available: true, itemCount: 0, detail: detail, checkedAt: now))
            snapshot.sourceStatuses.append(SourceStatus(kind: .accessoryPowerSources, available: true, itemCount: 0, detail: detail, checkedAt: now))
            snapshot.sourceStatuses.sort { $0.kind.rawValue < $1.kind.rawValue }
            return snapshot
        }

        // 3. Log history for the target set only.
        let logResult = await fetchLog(from: now.addingTimeInterval(-logHistory), to: nil, deviceAddress: address)

        let (log, logStatus) = logResult
        snapshot.log = log
        snapshot.sourceStatuses.append(logStatus)

        // 4. Power sources last: matching them to the set needs the device UUIDs learned from the log.
        //    Time-stamped when actually read, which is after the (possibly long) log scan.
        let (power, powerStatus) = await fetchPowerSources(
            observedAt: Date(), deviceName: deviceName, deviceIdentifiers: Set(log.deviceIdentifiers))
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

    /// Current batteries of the inspected set only (other nearby sets are filtered out).
    public func fetchPowerSources(
        observedAt: Date, deviceName: String?, deviceIdentifiers: Set<String>
    ) async -> ([BatteryReading], SourceStatus) {
        let result = await Task.detached { [powerSources] in
            Result { try powerSources.fetchEntries(observedAt: observedAt) }
        }.value
        switch result {
        case .success(let entries):
            let readings = PowerSourceParser.select(entries, deviceName: deviceName, deviceIdentifiers: deviceIdentifiers)
            let sets = Set(entries.map { $0.groupIdentifier ?? $0.accessoryIdentifier ?? "?" }).count
            let parts = readings.map(\.component.displayName).joined(separator: ", ")
            var detail = readings.isEmpty ? "No batteries published for the inspected set" : "Published for the inspected set: \(parts)"
            if sets > 1 { detail += " (\(sets) sets published in total; others ignored)" }
            return (readings, SourceStatus(
                kind: .accessoryPowerSources, available: true, itemCount: readings.count,
                detail: detail, checkedAt: observedAt))
        case .failure(let error):
            return ([], SourceStatus(
                kind: .accessoryPowerSources, available: false, itemCount: 0,
                detail: error.localizedDescription, checkedAt: observedAt))
        }
    }
}
