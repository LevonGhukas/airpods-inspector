import Foundation

/// Colour of the case's status light, as observed and entered by the user.
/// macOS cannot read the light; these values are user observations (`SourceKind.userInput`).
public enum CaseLight: String, Codable, Sendable, CaseIterable, Identifiable {
    case notNoted, green, amber, white, off, other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .notNoted: "Not noted"
        case .green: "Green"
        case .amber: "Amber"
        case .white: "White"
        case .off: "Off"
        case .other: "Other / flashing"
        }
    }
}

public struct ContactTestStep: Sendable, Identifiable, Hashable {
    public let id: Int
    public let title: String
    public let instruction: String
}

/// Guided test that separates "the case does not detect the earbud" (contacts / case slot)
/// from "the case detects the earbud but the earbud does not start" (inside the earbud).
///
/// Idea: the case reads each earbud through its charging contacts and broadcasts the value
/// (CaseAdv). If a value for the tested earbud appears within seconds of putting it in, the
/// contact path works. Whether the earbud's own radio starts is checked separately
/// (HeadsetAdv/AACP, or the primary earbud's AACP report).
///
/// The test only observes. The user moves the earbuds; the app records when each step began.
public struct ContactTest: Codable, Sendable {
    /// Index of the step in which only the tested earbud is in the case.
    static let insertionStep = 2
    /// Index of the step in which both earbuds are out.
    static let removalStep = 1
    /// Readings this soon after a step starts may still describe the previous step.
    static let settleTime: TimeInterval = 5

    public let component: Component
    public private(set) var stepStarts: [Date]
    public private(set) var finishedAt: Date?
    public var lights: [Int: CaseLight] = [:]

    public init(component: Component, startedAt: Date) {
        self.component = component
        stepStarts = [startedAt]
    }

    public static func steps(for component: Component) -> [ContactTestStep] {
        let other = component.otherBud?.lowercaseName ?? "other earbud"
        return [
            ContactTestStep(id: 0, title: "Both earbuds in, lid open",
                            instruction: "Put both earbuds in the case, open the lid, and keep the case right next to the Mac. Wait about 20 seconds."),
            ContactTestStep(id: 1, title: "Both earbuds out",
                            instruction: "Take both earbuds out of the case. Keep the lid open. Wait about 20 seconds."),
            ContactTestStep(id: 2, title: "Only the \(component.lowercaseName) in",
                            instruction: "Put only the \(component.lowercaseName) back into its slot. Keep the lid open. Wait about 20 seconds."),
            ContactTestStep(id: 3, title: "Finish",
                            instruction: "Put the \(other) back too and close the lid. Then press Finish."),
        ]
    }

    public var steps: [ContactTestStep] { Self.steps(for: component) }
    public var currentStep: Int { stepStarts.count - 1 }
    public var isFinished: Bool { finishedAt != nil }
    public var isLastStep: Bool { currentStep == steps.count - 1 }

    /// Moves to the next step, or finishes after the last one.
    public mutating func advance(at time: Date) {
        guard !isFinished else { return }
        if isLastStep {
            finishedAt = time
        } else {
            stepStarts.append(time)
        }
    }

    /// Time window of a step: from its start (plus settle time) to the start of the next step.
    func window(_ step: Int, now: Date) -> ClosedRange<Date>? {
        guard step < stepStarts.count else { return nil }
        let start = stepStarts[step].addingTimeInterval(Self.settleTime)
        let end = step + 1 < stepStarts.count ? stepStarts[step + 1] : (finishedAt ?? now)
        return start <= end ? start...end : nil
    }

    // MARK: - Analysis

    public func analyze(_ context: DiagnosticContext) -> ContactTestResult {
        let now = context.now
        let testRange = stepStarts[0]...(finishedAt ?? now)
        let target = context.readings(for: component).filter { testRange.contains($0.observedAt) && $0.sources != nil }
        let caseBroadcastHeard = Component.allCases.contains { part in
            context.readings(for: part).contains {
                testRange.contains($0.observedAt) && ($0.sources?.contains(.caseAdvertisement) ?? false)
            }
        }
        let aacp = context.aacpReports(for: component).filter { testRange.contains($0.observedAt) }
        let radio = target.first(where: \.provesBudRadioPath)
        let liveAACP = aacp.first { $0.state != .disconnected }
        let disconnectedReports = aacp.filter { $0.state == .disconnected }.count

        var evidence: [String] = []
        let insertion = window(Self.insertionStep, now: now).map { range in target.filter { range.contains($0.observedAt) } } ?? []
        if let first = insertion.first {
            let delay = first.observedAt.timeIntervalSince(stepStarts[Self.insertionStep])
            evidence.append("With only the \(component.lowercaseName) in the case, the case reported it after \(Int(delay)) s: \(Fmt.reading(first)).")
        } else if window(Self.insertionStep, now: now) != nil {
            evidence.append("With only the \(component.lowercaseName) in the case, no value for it was received.")
        }
        if let removal = window(Self.removalStep, now: now) {
            let stale = target.filter { removal.contains($0.observedAt) && ($0.sources?.contains(.caseAdvertisement) ?? false) }
            if !stale.isEmpty {
                evidence.append("The case still reported the \(component.lowercaseName) after it was taken out (\(stale.count) readings). Its values may be cached.")
            }
        }
        if disconnectedReports > 0 {
            evidence.append("The primary earbud reported the \(component.lowercaseName) as Disconnected \(disconnectedReports) time(s) during the test.")
        }
        if !caseBroadcastHeard {
            evidence.append("No case broadcast (CaseAdv) was received during the test.")
        }
        evidence += lightEvidence()

        let verdict: ContactTestResult.Verdict
        if let radio {
            verdict = .budResponding
            evidence.insert("The \(component.lowercaseName) was heard over its own radio path: \(Fmt.reading(radio)).", at: 0)
        } else if let liveAACP {
            verdict = .budResponding
            evidence.insert("The primary earbud reported the \(component.lowercaseName) as \(liveAACP.rawState) (level \(liveAACP.level)).", at: 0)
        } else if !insertion.isEmpty {
            verdict = .detectedButSilent
        } else if caseBroadcastHeard && window(Self.insertionStep, now: now) != nil {
            verdict = .notDetected
        } else {
            verdict = .inconclusive
        }
        return ContactTestResult(verdict: verdict, component: component, evidence: evidence, completedAt: finishedAt ?? now)
    }

    /// Only Apple's documented meanings are used: with earbuds in the case and the lid open,
    /// green = fully charged, amber = less than a full charge.
    private func lightEvidence() -> [String] {
        let steps = steps
        var lines: [String] = []
        for (index, light) in lights.sorted(by: { $0.key < $1.key }) where light != .notNoted && index < steps.count {
            var line = "Light during \"\(steps[index].title)\" (entered by you): \(light.displayName.lowercased())."
            if index == Self.insertionStep {
                switch light {
                case .amber: line += " Consistent with the case detecting an earbud that is not fully charged."
                case .green: line += " Green means fully charged, which contradicts a near-empty reading. Worth repeating."
                case .off: line += " No light with an earbud inside can mean the case does not detect it."
                default: break
                }
            }
            lines.append(line)
        }
        return lines
    }
}

public struct ContactTestResult: Codable, Sendable, Hashable {
    public enum Verdict: String, Codable, Sendable {
        /// The earbud's radio was heard: it is alive.
        case budResponding
        /// The case detects the earbud through its contacts, but the earbud's radio does not start.
        case detectedButSilent
        /// The case was heard, but it never reported the earbud: contact path or slot suspect.
        case notDetected
        /// The case broadcast was not received, so nothing can be concluded.
        case inconclusive
    }

    public let verdict: Verdict
    public let component: Component
    public let evidence: [String]
    public let completedAt: Date

    public var title: String {
        switch verdict {
        case .budResponding: "The \(component.lowercaseName) is responding"
        case .detectedButSilent: "Contacts work, but the \(component.lowercaseName) does not start"
        case .notDetected: "The case did not detect the \(component.lowercaseName)"
        case .inconclusive: "Inconclusive: no data from the case"
        }
    }

    public var explanation: String {
        switch verdict {
        case .budResponding:
            "The earbud communicated over Bluetooth during the test, so it has power and a working radio. If it still misbehaves, reset the AirPods (Recovery Assistant)."
        case .detectedButSilent:
            "The case read a value from the earbud within seconds of it being inserted, so the charging contacts and the case slot conduct. The earbud's Bluetooth radio still did not start. The cause is most likely inside the earbud: a battery that does not accept charge (for example after a deep discharge) or earbud electronics/firmware that do not boot. macOS cannot tell these apart. Next: a 12–24 h charge with the Overnight Watch; if nothing changes, Apple service."
        case .notDetected:
            "The case was broadcasting, but it never reported this earbud, even with only this earbud inside. That points to the contact path: dirty or damaged contacts on the earbud or in the case slot, or a case fault. Next: inspect and clean the contacts, and if possible try the earbud in another case of the same model."
        case .inconclusive:
            "The Mac did not receive the case's broadcast, so the test cannot be judged. Keep the open case right next to the Mac and repeat the test."
        }
    }
}
