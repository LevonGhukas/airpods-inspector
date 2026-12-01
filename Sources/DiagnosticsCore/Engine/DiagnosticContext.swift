import Foundation

/// Tunable thresholds. Defaults are deliberately conservative to avoid false alarms.
public struct DiagnosticThresholds: Sendable {
    /// A bud at or below this percentage is considered "near empty".
    public var stuckLowMaxPercent = 2
    /// How long a near-empty value must persist before it is flagged.
    public var stuckLowMinDuration: TimeInterval = 30 * 60
    /// How long a non-empty value may stay unchanged while "charging" before it is flagged.
    public var chargeStallMinDuration: TimeInterval = 60 * 60
    /// Minimum case-relay-only readings needed to call a bud "radio silent".
    public var radioSilenceMinRelayReadings = 3
    /// Minimum radio-path readings from the *other* bud in the same period (proves the set was active).
    public var radioSilenceMinOtherBudReadings = 3
    /// Minimum duration of the silence.
    public var radioSilenceMinDuration: TimeInterval = 60 * 60
    /// A rise of at least this many points while charging counts as a successful charge.
    public var chargeEpisodeMinRise = 10
    /// Readings further apart than this split a charging run.
    public var chargeRunMaxGap: TimeInterval = 2 * 60 * 60
    /// Sudden drop detection: from at least this value ...
    public var suddenDropFromPercent = 20
    /// ... to at most this value.
    public var suddenDropToPercent = 2
    /// ACL disconnections per 24 h above which the link is considered unstable.
    public var frequentDisconnectsPer24h = 10.0

    public init() {}
}

/// Everything a rule may look at, plus derived helpers shared by several rules.
public struct DiagnosticContext: Sendable {
    public let snapshot: InspectionSnapshot
    public let monitoringSamples: [BatteryReading]
    public let declaredModels: DeclaredModels
    public let now: Date
    public let thresholds: DiagnosticThresholds

    private let readingsByComponent: [Component: [BatteryReading]]

    public init(
        snapshot: InspectionSnapshot,
        monitoringSamples: [BatteryReading] = [],
        declaredModels: DeclaredModels = DeclaredModels(),
        now: Date = Date(),
        thresholds: DiagnosticThresholds = DiagnosticThresholds()
    ) {
        self.snapshot = snapshot
        self.monitoringSamples = monitoringSamples
        self.declaredModels = declaredModels
        self.now = now
        self.thresholds = thresholds

        // The same reading can arrive twice (current power source + monitoring sample); keep one.
        var seen = Set<BatteryReading>()
        let all = (snapshot.log.batteryReadings + snapshot.powerSourceReadings + monitoringSamples)
            .filter { seen.insert($0).inserted }
        var grouped = Dictionary(grouping: all, by: \.component)
        for key in grouped.keys {
            grouped[key]?.sort { $0.observedAt < $1.observedAt }
        }
        readingsByComponent = grouped
    }

    // MARK: - Readings

    /// All battery readings for a component from every source, oldest first.
    public func readings(for component: Component) -> [BatteryReading] {
        readingsByComponent[component] ?? []
    }

    /// The value macOS publishes *right now* (power sources, then system_profiler).
    public func currentBattery(for component: Component) -> (percent: Int, source: SourceKind)? {
        if let reading = snapshot.powerSourceReadings.first(where: { $0.component == component }) {
            return (reading.percent, .accessoryPowerSources)
        }
        if let value = snapshot.primaryAirPods?.battery(for: component) {
            return (value, .systemProfiler)
        }
        return nil
    }

    public func aacpReports(for component: Component) -> [AACPComponentReport] {
        snapshot.log.aacpReports.filter { $0.component == component }
    }

    // MARK: - Radio path

    /// The most recent moment the bud was demonstrably heard over a radio path:
    /// a battery value carried by HeadsetAdv/AACP, or an AACP report that knew its state.
    public func lastRadioContact(for component: Component) -> Date? {
        let lastReading = readings(for: component).last(where: \.provesBudRadioPath)?.observedAt
        let lastAACP = aacpReports(for: component).last(where: { $0.state != .disconnected })?.observedAt
        return [lastReading, lastAACP].compactMap { $0 }.max()
    }

    public struct RadioSilence: Sendable {
        public let lastContact: Date?
        public let firstRelayOnly: BatteryReading
        public let latestRelayOnly: BatteryReading
        public let relayOnlyCount: Int
        public let otherBudRadioCount: Int
    }

    /// Detects a bud that is only reported via the case relay while the other bud *is* heard
    /// over the radio in the same period. Comparing against the other bud is what separates a
    /// silent bud from a set that is simply lying unused in a closed case.
    public func radioSilence(for component: Component) -> RadioSilence? {
        guard let other = component.otherBud else { return nil }
        let lastContact = lastRadioContact(for: component)
        // Only readings that carry transport-path information (`sources`) can show a relay-only pattern.
        let after = readings(for: component).filter { reading in
            reading.sources != nil && reading.observedAt > (lastContact ?? .distantPast)
        }
        let relayOnly = after.filter { $0.sources?.isCaseRelayOnly ?? false }
        guard let first = relayOnly.first, let latest = relayOnly.last,
              relayOnly.count >= thresholds.radioSilenceMinRelayReadings,
              latest.observedAt.timeIntervalSince(first.observedAt) >= thresholds.radioSilenceMinDuration
        else { return nil }

        let otherRadio = readings(for: other).filter {
            $0.provesBudRadioPath && $0.observedAt > (lastContact ?? .distantPast)
        }
        guard otherRadio.count >= thresholds.radioSilenceMinOtherBudReadings else { return nil }

        return RadioSilence(
            lastContact: lastContact, firstRelayOnly: first, latestRelayOnly: latest,
            relayOnlyCount: relayOnly.count, otherBudRadioCount: otherRadio.count)
    }

    /// Earliest onset of radio silence across both buds (used to order pairing errors in time).
    public var earliestRadioSilenceOnset: Date? {
        [Component.left, .right].compactMap { radioSilence(for: $0)?.firstRelayOnly.observedAt }.min()
    }

    // MARK: - Charging behaviour

    public struct ChargeEpisode: Sendable {
        public let start: BatteryReading
        public let end: BatteryReading
        public var rise: Int { end.percent - start.percent }
    }

    /// The most recent run of "charging" readings in which the value rose by at least
    /// `chargeEpisodeMinRise` points. Proves the charging path worked at that time.
    public func lastSuccessfulCharge(for component: Component) -> ChargeEpisode? {
        var best: ChargeEpisode?
        var runStart: BatteryReading?
        var runMax: BatteryReading?
        var previous: BatteryReading?

        func closeRun() {
            if let start = runStart, let top = runMax, top.percent - start.percent >= thresholds.chargeEpisodeMinRise {
                best = ChargeEpisode(start: start, end: top)
            }
            runStart = nil
            runMax = nil
        }

        for reading in readings(for: component) {
            let gapTooLarge = previous.map { reading.observedAt.timeIntervalSince($0.observedAt) > thresholds.chargeRunMaxGap } ?? false
            if reading.isCharging != true || gapTooLarge {
                closeRun()
            }
            if reading.isCharging == true {
                if runStart == nil { runStart = reading }
                if reading.percent > (runMax?.percent ?? -1) { runMax = reading }
            }
            previous = reading
        }
        closeRun()
        return best
    }

    public struct FlatRun: Sendable {
        public let first: BatteryReading
        public let last: BatteryReading
        public let count: Int
        public let chargingCount: Int
        public var duration: TimeInterval { last.observedAt.timeIntervalSince(first.observedAt) }
    }

    /// The trailing run of readings that all satisfy `predicate` (walking back from the newest).
    public func trailingRun(for component: Component, where predicate: (BatteryReading) -> Bool) -> FlatRun? {
        let all = readings(for: component)
        guard let last = all.last, predicate(last) else { return nil }
        var first = last
        var count = 0
        var charging = 0
        for reading in all.reversed() {
            guard predicate(reading) else { break }
            first = reading
            count += 1
            if reading.isCharging == true { charging += 1 }
        }
        return FlatRun(first: first, last: last, count: count, chargingCount: charging)
    }

    /// The latest jump from a healthy value to near-empty between two consecutive readings.
    public func lastSuddenDrop(for component: Component) -> (before: BatteryReading, after: BatteryReading)? {
        let all = readings(for: component)
        guard all.count >= 2 else { return nil }
        for index in stride(from: all.count - 1, to: 0, by: -1) {
            let before = all[index - 1]
            let after = all[index]
            if before.percent >= thresholds.suddenDropFromPercent, after.percent <= thresholds.suddenDropToPercent {
                return (before, after)
            }
        }
        return nil
    }
}

// MARK: - Formatting helpers shared by rules

enum Fmt {
    static func date(_ date: Date?) -> String {
        guard let date else { return "unknown time" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func duration(_ interval: TimeInterval) -> String {
        let hours = interval / 3600
        if hours >= 48 { return String(format: "%.1f days", hours / 24) }
        if hours >= 1 { return String(format: "%.1f h", hours) }
        return "\(Int(interval / 60)) min"
    }

    static func reading(_ r: BatteryReading) -> String {
        var text = "\(r.percent)%"
        if let charging = r.isCharging { text += charging ? " (charging)" : " (not charging)" }
        if let sources = r.sources { text += " via \(sources.summary)" }
        return text
    }
}
