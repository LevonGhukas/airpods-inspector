import Foundation

public enum AppInfo {
    public static let name = "AirPods Inspector"
    public static let version = "0.1.0"
}

/// The exported report. Contains every observation a conclusion was based on, with timestamps.
public struct DiagnosticReport: Codable, Sendable {
    public var schemaVersion = 1
    public var tool: String
    public var toolVersion: String
    public var generatedAt: Date
    public var macOSVersion: String
    /// True if identifiers (names, addresses, serials) were replaced before export.
    public var redacted: Bool
    public var notice: String

    public var device: ProfiledDevice?
    public var productName: String?
    public var declaredModels: DeclaredModels
    public var logWindowFrom: Date?
    public var logWindowTo: Date?
    public var sources: [SourceStatus]

    public var overall: Classification
    public var findings: [Finding]

    /// Battery readings with runs of identical values collapsed to their first and last entry.
    public var batteryTimeline: [BatteryReading]
    public var aacpReports: [AACPComponentReport]
    public var budStates: [BudStateObservation]
    public var connectionEvents: [ConnectionEvent]
    public var firmware: [FirmwareObservation]
    public var unpublishEvents: [UnpublishEvent]
    public var limitations: [String]

    public static let standardLimitations = [
        "Battery health, capacity, cycle count, voltage, temperature and charge current of AirPods are not exposed by macOS.",
        "Per-earbud firmware versions are not exposed; only one version for the set.",
        "Model numbers (A30xx) are not exposed; they can only be entered by the user.",
        "The unified-log message formats used here are undocumented and may change with any macOS update.",
        "Accessory battery data comes from an undocumented IOKit function (IOPSCopyPowerSourcesByType).",
        "macOS cannot distinguish a defective battery from a charging-circuit fault or unresponsive earbud firmware.",
        "The Mac only receives AirPods data while the set is nearby and active; gaps in the timeline are periods without data, not periods without activity.",
    ]
}

public enum ReportBuilder {
    public static func build(
        snapshot: InspectionSnapshot, result: DiagnosticResult, declaredModels: DeclaredModels,
        monitoringSamples: [BatteryReading], now: Date = Date()
    ) -> DiagnosticReport {
        let readings = snapshot.log.batteryReadings + snapshot.powerSourceReadings + monitoringSamples
        let isMock = snapshot.sourceStatuses.contains { $0.kind == .mock } || readings.contains { $0.origin == .mock }
        return DiagnosticReport(
            tool: AppInfo.name,
            toolVersion: AppInfo.version,
            generatedAt: now,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            redacted: false,
            notice: isMock
                ? "THIS REPORT CONTAINS MOCK DATA and does not describe a real device."
                : "All observations are live data read from this Mac. Every value lists its source. Nothing was modified on the AirPods or the Mac.",
            device: snapshot.primaryAirPods,
            productName: snapshot.log.productName,
            declaredModels: declaredModels,
            logWindowFrom: snapshot.log.queriedFrom,
            logWindowTo: snapshot.log.queriedTo,
            sources: snapshot.sourceStatuses,
            overall: result.overall,
            findings: result.findings,
            batteryTimeline: TimelineCompactor.collapse(readings),
            aacpReports: TimelineCompactor.collapseChanges(snapshot.log.aacpReports) { "\($0.component)|\($0.level)|\($0.rawState)" },
            budStates: TimelineCompactor.collapseChanges(snapshot.log.budStates) { "\($0.primaryState)|\($0.secondaryState)" },
            connectionEvents: snapshot.log.connectionEvents,
            firmware: snapshot.log.firmware,
            unpublishEvents: snapshot.log.unpublishEvents,
            limitations: DiagnosticReport.standardLimitations
        )
    }
}

public enum TimelineCompactor {
    /// Keeps the first and last reading of every run of identical values (per component and source),
    /// so the timeline stays exact at every change while dropping thousands of repeats.
    public static func collapse(_ readings: [BatteryReading]) -> [BatteryReading] {
        let groups = Dictionary(grouping: readings) { "\($0.component.rawValue)|\($0.origin.rawValue)|\($0.sources?.rawValue ?? -1)" }
        var kept: [BatteryReading] = []
        for (_, group) in groups {
            let sorted = group.sorted { $0.observedAt < $1.observedAt }
            for (index, reading) in sorted.enumerated() {
                let isEdge = index == 0 || index == sorted.count - 1
                let differsFromPrevious = index > 0 && !reading.sameValue(as: sorted[index - 1])
                let differsFromNext = index < sorted.count - 1 && !reading.sameValue(as: sorted[index + 1])
                if isEdge || differsFromPrevious || differsFromNext {
                    kept.append(reading)
                }
            }
        }
        return kept.sorted { ($0.observedAt, $0.component) < ($1.observedAt, $1.component) }
    }

    /// Keeps only entries whose key differs from the previous entry (plus the last one).
    public static func collapseChanges<T>(_ items: [T], key: (T) -> String) -> [T] {
        var result: [T] = []
        var previousKey: String?
        for (index, item) in items.enumerated() {
            let itemKey = key(item)
            if itemKey != previousKey || index == items.count - 1 {
                result.append(item)
            }
            previousKey = itemKey
        }
        return result
    }
}
