import Foundation

/// One step of the guided recovery. Every step is performed by the user on the hardware;
/// the app only records a baseline and verifies afterwards. It never resets, pairs, or
/// reconfigures anything.
public struct RecoveryStep: Sendable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let instructions: [String]
    /// Suggested time to wait before checking the result.
    public let suggestedWait: TimeInterval?
    /// Official Apple reference for this step, if one exists.
    public let reference: URL?
    /// Where the advice comes from.
    public let basis: String
}

public enum RecoveryPlan {
    /// Steps for a non-responding earbud. Reset steps are model specific; the AirPods 4
    /// wording is quoted from support.apple.com/en-us/118531 (read 2026-12-01).
    public static func steps(for component: Component, productName: String?) -> [RecoveryStep] {
        let budName = component.lowercaseName
        let isAirPods4Family = productName?.localizedCaseInsensitiveContains("AirPods 4") ?? false

        var resetInstructions: [String]
        if isAirPods4Family {
            resetInstructions = [
                "Put your AirPods in their charging case, close the lid, and wait 30 seconds.",
                "On your iPhone or iPad: Settings › Bluetooth › tap ⓘ next to your AirPods › Forget This Device. (Skip if they are not listed.)",
                "Open the lid of your charging case.",
                "Double-tap the front of the case while the status light is on.",
                "Double-tap again when the status light flashes white.",
                "Double-tap a third time when the status light flashes faster.",
                "When the status light flashes amber, then flashes white, follow the steps on your device's screen to reconnect.",
                "Note what the light actually did. If it never reaches amber → white, the case could not complete the reset with both earbuds. That is useful evidence for Apple Support.",
            ]
        } else {
            resetInstructions = [
                "Follow Apple's reset steps for your exact AirPods model (link below). Reset steps differ between models.",
                "Note what the status light actually did.",
            ]
        }

        return [
            RecoveryStep(
                id: "power",
                title: "Charge on direct power",
                instructions: [
                    "Put the \(budName) in the case and close the lid.",
                    "Connect the case to a wall adapter or directly to a USB-C port on the Mac, not through a hub.",
                    "Charge for at least 15 minutes.",
                ],
                suggestedWait: 15 * 60,
                reference: URL(string: "https://support.apple.com/en-us/102593"),
                basis: "Apple: \"If your AirPods won't charge\""),
            RecoveryStep(
                id: "clean",
                title: "Check and clean the charging contacts",
                instructions: [
                    "Inspect the metal contacts at the bottom of the earbud stem and inside the case.",
                    "Clean them as described in Apple's cleaning guide (dry, lint-free cloth; no liquids inside the case).",
                    "Seat the earbud again and close the lid.",
                ],
                suggestedWait: 5 * 60,
                reference: URL(string: "https://support.apple.com/en-us/102672"),
                basis: "Apple: cleaning guide"),
            RecoveryStep(
                id: "extendedCharge",
                title: "Extended charge (12–24 hours)",
                instructions: [
                    "Leave the \(budName) in the closed case on direct power for 12–24 hours.",
                    "Then open the lid next to the Mac, wait 10 seconds, and press Check.",
                ],
                suggestedWait: 12 * 3600,
                reference: nil,
                basis: "This tool's recommendation, not an Apple instruction: a deeply discharged battery may need a long charge before the earbud starts up again."),
            RecoveryStep(
                id: "reset",
                title: "Reset the AirPods",
                instructions: resetInstructions,
                suggestedWait: 5 * 60,
                reference: URL(string: "https://support.apple.com/en-us/118531"),
                basis: "Apple: \"How to reset your AirPods\""),
            RecoveryStep(
                id: "escalate",
                title: "Contact Apple Support",
                instructions: [
                    "If no step changed anything, export the report (JSON + HTML/PDF) with identifiers redacted or not, as you prefer.",
                    "Contact Apple Support. Apple can run hardware diagnostics that macOS cannot, and replaces single earbuds.",
                ],
                suggestedWait: nil,
                reference: URL(string: "https://getsupport.apple.com"),
                basis: "Escalation"),
        ]
    }
}

/// The state recorded right before the user performs a step.
public struct RecoveryBaseline: Codable, Sendable, Hashable {
    public var stepID: String
    public var component: Component
    public var startedAt: Date
    public var lastReading: BatteryReading?
    public var lastAACPState: String?
    public var lastRadioContact: Date?

    public init(stepID: String, component: Component, context: DiagnosticContext) {
        self.stepID = stepID
        self.component = component
        startedAt = context.now
        lastReading = context.readings(for: component).last
        lastAACPState = context.aacpReports(for: component).last?.rawState
        lastRadioContact = context.lastRadioContact(for: component)
    }
}

public struct RecoveryCheckResult: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable {
        /// The earbud was heard over its radio path again.
        case recovered
        /// Something changed (value, charging flag, AACP state, or published again), but no radio contact.
        case changed
        /// New readings arrived and were identical to before.
        case noChange
        /// Nothing new was observed for this earbud, so the step cannot be judged yet.
        case noNewData

        public var displayName: String {
            switch self {
            case .recovered: "Earbud is communicating again"
            case .changed: "Something changed"
            case .noChange: "No change"
            case .noNewData: "No new data yet"
            }
        }
    }

    public var outcome: Outcome
    public var evidence: [String]
    public var checkedAt: Date
}

public enum RecoveryVerifier {
    public static func check(_ baseline: RecoveryBaseline, against context: DiagnosticContext) -> RecoveryCheckResult {
        let component = baseline.component
        let since = baseline.startedAt
        let newReadings = context.readings(for: component).filter { $0.observedAt > since }
        let newAACP = context.aacpReports(for: component).filter { $0.observedAt > since }
        var evidence: [String] = []

        if let radio = newReadings.first(where: \.provesBudRadioPath) {
            evidence.append("At \(Fmt.date(radio.observedAt)) the earbud was heard over its radio path: \(Fmt.reading(radio)).")
            return RecoveryCheckResult(outcome: .recovered, evidence: evidence, checkedAt: context.now)
        }
        if let live = newAACP.first(where: { $0.state != .disconnected }) {
            evidence.append("At \(Fmt.date(live.observedAt)) the primary earbud reported this earbud as \(live.rawState) (level \(live.level)).")
            return RecoveryCheckResult(outcome: .recovered, evidence: evidence, checkedAt: context.now)
        }

        guard let latest = newReadings.last else {
            if let aacp = newAACP.last {
                evidence.append("Only AACP reports arrived since the baseline; latest state \(aacp.rawState).")
                return RecoveryCheckResult(outcome: .noChange, evidence: evidence, checkedAt: context.now)
            }
            evidence.append("No new readings for the \(component.lowercaseName) since \(Fmt.date(since)). Open the case lid next to the Mac and check again.")
            return RecoveryCheckResult(outcome: .noNewData, evidence: evidence, checkedAt: context.now)
        }

        evidence.append("\(newReadings.count) new reading(s) since \(Fmt.date(since)); latest \(Fmt.reading(latest)).")
        let distinctValues = Set(newReadings.map(\.percent))
        if let before = baseline.lastReading {
            let valueChanged = distinctValues != [before.percent]
            let chargingChanged = newReadings.contains { $0.isCharging != nil && $0.isCharging != before.isCharging }
            if valueChanged || chargingChanged {
                evidence.append("Before the step: \(Fmt.reading(before)). Values seen since: \(distinctValues.sorted().map { "\($0)%" }.joined(separator: ", ")).")
                return RecoveryCheckResult(outcome: .changed, evidence: evidence, checkedAt: context.now)
            }
            evidence.append("Identical to before the step: \(Fmt.reading(before)).")
        }
        if newReadings.contains(where: { $0.origin == .accessoryPowerSources }) {
            evidence.append("macOS published this earbud's battery again.")
            return RecoveryCheckResult(outcome: .changed, evidence: evidence, checkedAt: context.now)
        }
        return RecoveryCheckResult(outcome: .noChange, evidence: evidence, checkedAt: context.now)
    }
}
