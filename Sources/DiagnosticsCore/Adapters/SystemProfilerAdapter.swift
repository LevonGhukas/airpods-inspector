import Foundation

/// Reads paired/connected Bluetooth devices via `system_profiler`. Read-only.
/// Reliability: public tool, undocumented JSON keys.
public struct SystemProfilerAdapter: Sendable {
    public let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    public func fetch() throws -> [ProfiledDevice] {
        let data = try runner.run(
            "/usr/sbin/system_profiler",
            arguments: ["SPBluetoothDataType", "-json"],
            timeout: 60
        )
        return try SystemProfilerParser.parse(data)
    }
}
