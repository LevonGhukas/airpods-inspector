import Foundation

/// The five verdict classes required by the specification.
public enum Classification: String, Codable, Sendable, CaseIterable {
    case healthy
    case warning
    case suspectedHardwareFailure
    case suspectedSoftwareOrPairingIssue
    case insufficientData

    public var displayName: String {
        switch self {
        case .healthy: "HEALTHY"
        case .warning: "WARNING"
        case .suspectedHardwareFailure: "SUSPECTED HARDWARE FAILURE"
        case .suspectedSoftwareOrPairingIssue: "SUSPECTED SOFTWARE/PAIRING ISSUE"
        case .insufficientData: "INSUFFICIENT DATA"
        }
    }

    /// Used to pick the overall assessment. "Insufficient data" must never outrank a real finding.
    public var severityRank: Int {
        switch self {
        case .healthy: 0
        case .insufficientData: 1
        case .warning: 2
        case .suspectedSoftwareOrPairingIssue: 3
        case .suspectedHardwareFailure: 4
        }
    }
}

public enum Confidence: String, Codable, Sendable, CaseIterable {
    case low, medium, high

    public var displayName: String { rawValue.capitalized }
}

/// One concrete observation backing a finding. Always points to its source.
public struct Evidence: Codable, Sendable, Hashable {
    public var observedAt: Date?
    public var source: SourceKind
    public var statement: String

    public init(observedAt: Date?, source: SourceKind, statement: String) {
        self.observedAt = observedAt
        self.source = source
        self.statement = statement
    }
}

/// An explainable result produced by one diagnostic rule.
public struct Finding: Codable, Sendable, Hashable, Identifiable {
    /// Stable identifier: `<ruleID>` or `<ruleID>.<component>`.
    public var id: String
    public var ruleID: String
    public var title: String
    public var component: Component?
    public var classification: Classification
    public var confidence: Confidence
    /// 1. The observed evidence.
    public var evidence: [Evidence]
    /// 2. Why it is suspicious or normal.
    public var rationale: String
    /// 3. Potential explanations.
    public var possibleExplanations: [String]
    /// 5. What additional test would help confirm the diagnosis.
    public var nextSteps: [String]

    public init(
        ruleID: String, title: String, component: Component? = nil, classification: Classification,
        confidence: Confidence, evidence: [Evidence], rationale: String,
        possibleExplanations: [String] = [], nextSteps: [String] = []
    ) {
        self.id = component.map { "\(ruleID).\($0.rawValue)" } ?? ruleID
        self.ruleID = ruleID
        self.title = title
        self.component = component
        self.classification = classification
        self.confidence = confidence
        self.evidence = evidence
        self.rationale = rationale
        self.possibleExplanations = possibleExplanations
        self.nextSteps = nextSteps
    }
}

/// Output of a full engine run.
public struct DiagnosticResult: Codable, Sendable {
    public var generatedAt: Date
    public var findings: [Finding]

    public init(generatedAt: Date, findings: [Finding]) {
        self.generatedAt = generatedAt
        self.findings = findings
    }

    /// The most severe classification among all findings, or insufficient data when there are none.
    public var overall: Classification {
        findings.map(\.classification).max { $0.severityRank < $1.severityRank } ?? .insufficientData
    }

    public func findings(for component: Component) -> [Finding] {
        findings.filter { $0.component == component }
    }

    /// Worst classification for one component (used on the device cards).
    public func status(for component: Component) -> Classification? {
        findings(for: component).map(\.classification).max { $0.severityRank < $1.severityRank }
    }

    /// Findings other than "healthy", most severe first.
    public var anomalies: [Finding] {
        findings.filter { $0.classification != .healthy }
    }
}
