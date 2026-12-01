import Foundation

/// Reads AirPods-related events from Apple's unified logging system via `/usr/bin/log show`.
///
/// - Read-only, no administrator rights needed.
/// - Only events matching a narrow predicate are requested, so unrelated personal log data
///   is never read into the app.
/// - Reliability: `log` is a public tool, but the message texts are undocumented (see
///   `UnifiedLogParser`). Retention is typically several days and is controlled by macOS.
public struct UnifiedLogAdapter: Sendable {
    public let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    /// The `log` predicate. Each clause targets one message family parsed by `UnifiedLogParser`.
    public static let predicate = """
        (process == "audioaccessoryd" AND (\
        eventMessage CONTAINS "Batt " OR \
        eventMessage CONTAINS "AACP battery info" OR \
        eventMessage CONTAINS "Power source unpublish for battery" OR \
        eventMessage CONTAINS "Airpods fw version is")) \
        OR (process == "bluetoothd" AND (\
        eventMessage CONTAINS "Magic pairing completed" OR \
        eventMessage CONTAINS "ACL disconnected" OR \
        eventMessage CONTAINS "secondary bud state"))
        """

    /// Fetches and parses events between `start` and `end` (default: now).
    public func fetch(
        from start: Date, to end: Date? = nil, deviceAddress: String?, knownDeviceIdentifiers: Set<String> = []
    ) throws -> LogObservations {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"   // `log show --start` takes local time.

        var arguments = ["show", "--style", "ndjson", "--start", formatter.string(from: start)]
        if let end {
            arguments += ["--end", formatter.string(from: end)]
        }
        arguments += ["--predicate", Self.predicate]

        // Large windows (several days) can take minutes to scan.
        let data = try runner.run("/usr/bin/log", arguments: arguments, timeout: 900)
        var observations = UnifiedLogParser(deviceAddress: deviceAddress, knownDeviceIdentifiers: knownDeviceIdentifiers).parse(ndjson: data).observations
        observations.queriedFrom = start
        observations.queriedTo = end ?? Date()
        return observations
    }
}
