import Foundation

/// One line in the overnight watch log.
public struct WatchEvent: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case started, dataResumed, changed, recovered, stopped
    }

    public var id: String { "\(time.timeIntervalSince1970)-\(kind.rawValue)" }
    public let time: Date
    public let kind: Kind
    public let text: String
}

/// Long-running watch for an earbud that is not communicating (e.g. during a 12–24 h charge).
///
/// It is a pure state machine: the app feeds it a fresh `DiagnosticContext` periodically and
/// gets back an event to notify about. It reuses `RecoveryVerifier`, so "recovered" means
/// exactly what it means in the Recovery Assistant: the earbud was heard over its radio path again.
/// Each kind of event is reported only once per watch, so the user is never spammed at night.
public struct OvernightWatch: Codable, Sendable {
    public let component: Component
    public let baseline: RecoveryBaseline
    public private(set) var events: [WatchEvent] = []
    public private(set) var lastResult: RecoveryCheckResult?
    /// Time of the newest reading for the watched earbud received since the watch started.
    public private(set) var lastDataAt: Date?
    public private(set) var checks = 0
    private var reported: Set<WatchEvent.Kind> = []

    public init(component: Component, context: DiagnosticContext) {
        self.component = component
        baseline = RecoveryBaseline(stepID: "overnightWatch", component: component, context: context)
        let before = baseline.lastReading.map { "Last value before the watch: \($0.percent)% via \($0.sources?.summary ?? $0.origin.displayName)." } ?? "No earlier value for this earbud."
        events.append(WatchEvent(time: context.now, kind: .started,
                                 text: "Watching the \(component.lowercaseName). \(before)"))
    }

    public var startedAt: Date { baseline.startedAt }
    public var isRecovered: Bool { reported.contains(.recovered) }

    /// Evaluates the latest data. Returns a new event if something worth notifying happened.
    @discardableResult
    public mutating func update(with context: DiagnosticContext) -> WatchEvent? {
        checks += 1
        let result = RecoveryVerifier.check(baseline, against: context)
        lastResult = result
        if let newest = context.readings(for: component).last(where: { $0.observedAt > baseline.startedAt }) {
            lastDataAt = newest.observedAt
        }

        let kind: WatchEvent.Kind?
        switch result.outcome {
        case .recovered: kind = .recovered
        case .changed: kind = .changed
        case .noChange: kind = .dataResumed   // data is arriving, but identical to before
        case .noNewData: kind = nil
        }
        guard let kind, !reported.contains(kind) else { return nil }
        reported.insert(kind)

        let text: String = switch kind {
        case .recovered: "The \(component.lowercaseName) is communicating again. " + result.evidence.joined(separator: " ")
        case .changed: "Something changed for the \(component.lowercaseName), but it is not heard over Bluetooth yet. " + result.evidence.joined(separator: " ")
        case .dataResumed: "The Mac is receiving data from the case. No change for the \(component.lowercaseName) so far."
        case .started, .stopped: ""
        }
        let event = WatchEvent(time: context.now, kind: kind, text: text)
        events.append(event)
        return event
    }

    public mutating func stop(at time: Date) {
        let summary: String
        if isRecovered {
            summary = "Stopped. The earbud recovered during the watch."
        } else if reported.contains(.changed) {
            summary = "Stopped. Values changed, but the earbud was not heard over Bluetooth."
        } else if lastDataAt == nil {
            summary = "Stopped. No data for this earbud arrived during the watch (was the case lid open and near the Mac?)."
        } else {
            summary = "Stopped. Data arrived, but nothing changed for this earbud."
        }
        events.append(WatchEvent(time: time, kind: .stopped, text: summary))
    }
}
