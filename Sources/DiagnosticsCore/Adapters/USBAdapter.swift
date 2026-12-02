import Foundation

/// Lists AirPods charging cases connected by cable. Read-only (public tool, undocumented JSON keys).
public struct USBAdapter: Sendable {
    public let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    public func fetch() throws -> [USBChargingCase] {
        // SPUSBHostDataType exists on newer macOS; older versions only have SPUSBDataType.
        let host = try runner.run("/usr/sbin/system_profiler", arguments: ["SPUSBHostDataType", "-json"], timeout: 60)
        let cases = try USBParser.chargingCases(from: host)
        if !cases.isEmpty { return cases }
        let legacy = try runner.run("/usr/sbin/system_profiler", arguments: ["SPUSBDataType", "-json"], timeout: 60)
        return try USBParser.chargingCases(from: legacy)
    }
}
