import Foundation

/// A compact description of one earbud's state at one moment. Used by the clean slate
/// (before/after) and by `airpods-inspector-cli --earbud-status`.
public struct EarbudStatus: Codable, Sendable, Hashable {
    public enum Radio: String, Codable, Sendable {
        /// Heard over its own radio path (HeadsetAdv/AACP) in the inspected period.
        case heard
        /// Readings exist, but none proves the earbud's radio.
        case notHeard = "not-heard"
        /// No readings for this earbud at all.
        case noData = "no-data"
    }

    public let component: Component
    public let capturedAt: Date
    public let paired: Bool
    public let connected: Bool
    public let radio: Radio
    public let lastRadioContact: Date?
    public let latestReading: BatteryReading?
    public let aacpState: String?

    /// - Parameter since: only radio contact after this moment counts as "heard"
    ///   (e.g. after re-pairing). `nil` accepts any contact in the context.
    public init(component: Component, context: DiagnosticContext, since: Date? = nil) {
        self.component = component
        capturedAt = context.now
        let device = context.snapshot.primaryAirPods
        paired = device != nil
        connected = device?.isConnected ?? false
        let contact = context.lastRadioContact(for: component)
        lastRadioContact = contact
        latestReading = context.readings(for: component).last
        aacpState = context.aacpReports(for: component).last?.rawState
        if let contact, contact > (since ?? .distantPast) {
            radio = .heard
        } else {
            radio = latestReading == nil ? .noData : .notHeard
        }
    }

    public var summary: String {
        var parts = ["radio \(radio.rawValue)"]
        if let aacpState { parts.append("primary earbud reports it as \(aacpState)") }
        if let latestReading { parts.append("latest \(Fmt.reading(latestReading))") }
        return parts.joined(separator: ", ")
    }
}

/// State of one guided clean-slate run: every software layer between the AirPods and the user's
/// devices is reset once, and the earbud is measured before and after.
///
/// The steps that change something (forget, Bluetooth restart, reset, re-pair) are performed by the
/// user or, for the Bluetooth restart, by macOS after an administrator prompt. This type only
/// records what happened and derives the verdict.
public struct CleanSlateSession: Codable, Sendable {
    public enum StepState: String, Codable, Sendable {
        case pending, done, skipped, failed
    }

    public enum Step: Int, Codable, Sendable, CaseIterable, Identifiable {
        case before, forgetOnMac, restartBluetooth, phone, resetAirPods, pairAgain, after
        public var id: Int { rawValue }
    }

    public let component: Component
    public let startedAt: Date
    public private(set) var states: [Step: StepState] = [:]
    public private(set) var notes: [String: String] = [:]
    public private(set) var before: EarbudStatus?
    public private(set) var after: EarbudStatus?
    /// Moment the user confirmed re-pairing; only radio contact after it counts as recovery.
    public private(set) var pairedAgainAt: Date?
    public var resetCompleted: Bool?

    public init(component: Component, startedAt: Date) {
        self.component = component
        self.startedAt = startedAt
    }

    public func state(_ step: Step) -> StepState { states[step] ?? .pending }
    public func note(_ step: Step) -> String? { notes[String(step.rawValue)] }

    public mutating func mark(_ step: Step, _ state: StepState, note: String? = nil, at time: Date = Date()) {
        states[step] = state
        if let note { notes[String(step.rawValue)] = note }
        if step == .pairAgain && state == .done { pairedAgainAt = time }
    }

    public mutating func recordBefore(_ status: EarbudStatus) {
        before = status
        mark(.before, .done, note: status.summary)
    }

    public mutating func recordAfter(_ status: EarbudStatus) {
        after = status
        mark(.after, .done, note: status.summary)
    }

    /// The steps that change the software state. If any was skipped or failed, the clean slate is incomplete.
    static let resettingSteps: [Step] = [.forgetOnMac, .restartBluetooth, .phone, .resetAirPods, .pairAgain]

    public var incompleteSteps: [Step] {
        Self.resettingSteps.filter { state($0) != .done }
    }

    public enum Verdict: String, Codable, Sendable {
        case recovered, hardwareIndicated, cleanSlateIncomplete, notPaired, notMeasured
    }

    public var verdict: Verdict {
        guard let after else { return .notMeasured }
        if after.radio == .heard { return .recovered }
        if !after.paired { return .notPaired }
        if !incompleteSteps.isEmpty { return .cleanSlateIncomplete }
        return .hardwareIndicated
    }

    public var verdictTitle: String {
        switch verdict {
        case .recovered: "The \(component.lowercaseName) communicates again"
        case .hardwareIndicated: "Still silent after a full clean slate: hardware fault indicated"
        case .cleanSlateIncomplete: "Still silent, but the clean slate was incomplete"
        case .notPaired: "AirPods are not paired with this Mac"
        case .notMeasured: "Not measured yet"
        }
    }

    public var verdictExplanation: String {
        switch verdict {
        case .recovered:
            return "After the clean slate the earbud was heard over Bluetooth. The fault was a software or pairing state, or the earbud recovered while charging. Use the AirPods normally and watch for a recurrence."
        case .hardwareIndicated:
            let reset = resetCompleted == true ? "completed" : "did not complete (the case could not finish it with both earbuds)"
            return "The Mac pairing, the Mac's Bluetooth service, the iPhone pairing and the AirPods themselves were reset (AirPods reset \(reset)), and the earbud is still not heard over Bluetooth. Software and pairing causes are ruled out as far as a user can rule them out. A fault inside the earbud is strongly indicated: a battery that does not accept charge, or earbud electronics that do not start. Next: a 12–24 h charge with the Overnight Watch; if nothing changes, Apple service with the exported report."
        case .cleanSlateIncomplete:
            let names = incompleteSteps.map(Self.title).joined(separator: ", ")
            return "These steps were skipped or failed: \(names). A software cause is therefore not fully ruled out. Complete them and measure again."
        case .notPaired:
            return "Pair the AirPods with this Mac again (System Settings › Bluetooth), then measure again."
        case .notMeasured:
            return "Run the final measurement."
        }
    }

    public static func title(_ step: Step) -> String {
        switch step {
        case .before: "Measure before"
        case .forgetOnMac: "Forget the AirPods on this Mac"
        case .restartBluetooth: "Restart the Mac's Bluetooth service"
        case .phone: "Forget on iPhone/iPad and restart the iPhone"
        case .resetAirPods: "Reset the AirPods"
        case .pairAgain: "Pair the AirPods again"
        case .after: "Measure after"
        }
    }
}
