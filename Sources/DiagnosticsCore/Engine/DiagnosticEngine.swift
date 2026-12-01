import Foundation

/// One independent check. Rules never perform I/O; they only read the context.
public protocol DiagnosticRule: Sendable {
    var id: String { get }
    func evaluate(_ context: DiagnosticContext) -> [Finding]
}

/// Runs a list of rules and orders their findings (most severe first).
public struct DiagnosticEngine: Sendable {
    public let rules: [any DiagnosticRule]

    public init(rules: [any DiagnosticRule] = DiagnosticEngine.standardRules) {
        self.rules = rules
    }

    public static let standardRules: [any DiagnosticRule] = [
        DeviceIdentificationRule(),
        BudRadioSilenceRule(),
        BatteryStuckLowRule(),
        ChargeStallRule(),
        SuddenDropRule(),
        ChargingHistoryRule(),
        AACPDisconnectedRule(),
        MissingTelemetryRule(),
        PairingErrorRule(),
        DisconnectFrequencyRule(),
        ReplacementBudRule(),
        ModelCompatibilityRule(),
        FirmwareVisibilityRule(),
        BatteryHealthVisibilityRule(),
    ]

    public func run(_ context: DiagnosticContext) -> DiagnosticResult {
        let findings = rules.flatMap { $0.evaluate(context) }.sorted { a, b in
            if a.classification.severityRank != b.classification.severityRank {
                return a.classification.severityRank > b.classification.severityRank
            }
            if a.component != b.component {
                // Component-specific findings first (left, right, case), then set-wide ones.
                guard let left = a.component else { return false }
                guard let right = b.component else { return true }
                return left < right
            }
            return a.id < b.id
        }
        return DiagnosticResult(generatedAt: context.now, findings: findings)
    }
}
