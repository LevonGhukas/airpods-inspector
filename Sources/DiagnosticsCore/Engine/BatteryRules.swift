import Foundation

/// The phrase every battery verdict must carry: macOS cannot see inside the earbud.
let cannotDistinguishNote =
    "macOS cannot distinguish a defective battery cell from a fault in the earbud's charging circuitry, a dirty or damaged contact, or earbud firmware that has stopped responding. All of these look identical from the Mac."

// MARK: - Radio silence

/// A bud reported only through the case while the other bud is heard over the radio.
public struct BudRadioSilenceRule: DiagnosticRule {
    public let id = "bluetooth.budRadioSilence"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        [Component.left, .right].compactMap { bud in
            guard let silence = context.radioSilence(for: bud), let other = bud.otherBud else { return nil }
            var evidence = [
                Evidence(
                    observedAt: silence.lastContact, source: .unifiedLog,
                    statement: silence.lastContact.map { "Last time the \(bud.lowercaseName) was heard over its radio path (HeadsetAdv/AACP): \(Fmt.date($0))." }
                        ?? "The \(bud.lowercaseName) was never heard over its radio path in the log window."),
                Evidence(
                    observedAt: silence.firstRelayOnly.observedAt, source: .unifiedLog,
                    statement: "Since \(Fmt.date(silence.firstRelayOnly.observedAt)), \(silence.relayOnlyCount) readings for this earbud arrived only via the case advertisement (CaseAdv). Latest: \(Fmt.reading(silence.latestRelayOnly)) at \(Fmt.date(silence.latestRelayOnly.observedAt))."),
                Evidence(
                    observedAt: nil, source: .unifiedLog,
                    statement: "In the same period the \(other.lowercaseName) was heard over its radio path \(silence.otherBudRadioCount) times, so the set was active."),
            ]
            if let lastAACP = context.aacpReports(for: bud).last {
                evidence.append(Evidence(
                    observedAt: lastAACP.observedAt, source: .unifiedLog,
                    statement: "Latest AACP report from the primary earbud about this earbud: level \(lastAACP.level), state \(lastAACP.rawState)."))
            }
            return Finding(
                ruleID: id,
                title: "\(bud.displayName) is not communicating over Bluetooth",
                component: bud,
                classification: .warning,
                confidence: .high,
                evidence: evidence,
                rationale: "A working earbud is normally heard directly (its own advertisement or the AACP control channel) whenever the set is in use. Here only the case passes along a value for it, while the other earbud communicates normally. The case can still detect the earbud electrically, but the earbud's radio is not taking part.",
                possibleExplanations: [
                    "The earbud is too deeply discharged to boot its Bluetooth radio.",
                    "The earbud's firmware or power management is stuck and not starting the radio.",
                    "A hardware fault inside the earbud (battery, power circuitry, or radio).",
                    "The earbud lost its link with the other earbud (bud-to-bud pairing), so the primary earbud cannot relay it.",
                ],
                nextSteps: [
                    "Leave the earbud in the closed case on direct power (wall adapter or a port on the Mac, not a hub) for 12–24 hours, then open the lid near the Mac and refresh. The appearance of HeadsetAdv or AACPInfo for this earbud means its radio is back.",
                    "Use the Recovery Assistant to record a baseline before each step and verify the effect afterwards.",
                ])
        }
    }
}

// MARK: - Stuck near empty

/// A bud that has stayed at ~0–2 % for a long time, especially while reported as charging.
public struct BatteryStuckLowRule: DiagnosticRule {
    public let id = "battery.stuckLow"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        let limit = context.thresholds.stuckLowMaxPercent
        return [Component.left, .right].compactMap { bud in
            guard let run = context.trailingRun(for: bud, where: { $0.percent <= limit }),
                  run.count >= 3, run.duration >= context.thresholds.stuckLowMinDuration
            else { return nil }

            let silent = context.radioSilence(for: bud) != nil
            let chargingClaimed = run.chargingCount > 0
            let previousCharge = context.lastSuccessfulCharge(for: bud)

            var evidence = [
                Evidence(
                    observedAt: run.first.observedAt, source: run.first.origin,
                    statement: "\(run.count) consecutive readings at or below \(limit)% from \(Fmt.date(run.first.observedAt)) to \(Fmt.date(run.last.observedAt)) (\(Fmt.duration(run.duration)))."),
                Evidence(
                    observedAt: run.last.observedAt, source: run.last.origin,
                    statement: "Latest value: \(Fmt.reading(run.last))."),
            ]
            if chargingClaimed {
                evidence.append(Evidence(
                    observedAt: nil, source: .unifiedLog,
                    statement: "\(run.chargingCount) of these readings carry the charging flag, but the value never increased."))
            }
            if let episode = previousCharge, episode.end.observedAt < run.first.observedAt {
                evidence.append(Evidence(
                    observedAt: episode.end.observedAt, source: episode.end.origin,
                    statement: "Before this, the earbud charged normally from \(episode.start.percent)% to \(episode.end.percent)% (\(Fmt.date(episode.start.observedAt)) – \(Fmt.date(episode.end.observedAt)))."))
            }
            if silent {
                evidence.append(Evidence(
                    observedAt: nil, source: .unifiedLog,
                    statement: "During this period the earbud is not heard over its radio path (see the radio-silence finding)."))
            }

            var explanations = [
                "Deep discharge: the battery fell so low that its protection circuit disconnected the cell. Some cells recover after long charging, others do not.",
                "The battery cell has failed and no longer accepts charge.",
                "A fault in the earbud's charging circuitry or its charging contacts (or the matching case contacts).",
                "The earbud's firmware or power management is stuck. This is a software state, but it can only be cleared on the earbud itself (by charging or reset), not from the Mac.",
            ]
            if silent {
                explanations.append("The near-empty value may not be a real measurement: it reaches the Mac only through the case, and the meaning of the case's value for an unresponsive earbud is not documented.")
            }

            return Finding(
                ruleID: id,
                title: "\(bud.displayName) battery stuck near empty" + (chargingClaimed ? " while charging" : ""),
                component: bud,
                classification: chargingClaimed ? .suspectedHardwareFailure : .warning,
                confidence: chargingClaimed && run.duration >= 6 * 3600 ? .medium : .low,
                evidence: evidence,
                rationale: "A healthy earbud in a charged case climbs from empty to a usable level within roughly 15–30 minutes. A value that stays near empty for \(Fmt.duration(run.duration))\(chargingClaimed ? " while marked as charging" : "") means charge is not reaching the battery, or the earbud is not reporting its true state. " + cannotDistinguishNote,
                possibleExplanations: explanations,
                nextSteps: [
                    "Charge in the closed case on direct power for 12–24 hours, then check whether the value or the data source changes.",
                    "If another case of the same model is available, try the earbud in it. A change would point to the original case or its contacts.",
                    "If nothing changes, export the report and contact Apple Support. Apple can run hardware diagnostics that macOS cannot, and replaces single earbuds.",
                ])
        }
    }
}

// MARK: - Stalled charging above empty

public struct ChargeStallRule: DiagnosticRule {
    public let id = "battery.chargeStall"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        let low = context.thresholds.stuckLowMaxPercent
        return Component.allCases.compactMap { component in
            guard let last = context.readings(for: component).last,
                  last.isCharging == true, last.percent > low, last.percent < 95,
                  let run = context.trailingRun(for: component, where: { $0.percent == last.percent && $0.isCharging == true }),
                  run.duration >= context.thresholds.chargeStallMinDuration
            else { return nil }
            return Finding(
                ruleID: id,
                title: "\(component.displayName) not gaining charge",
                component: component,
                classification: .warning,
                confidence: .low,
                evidence: [Evidence(
                    observedAt: run.first.observedAt, source: run.last.origin,
                    statement: "Value fixed at \(last.percent)% with the charging flag set for \(Fmt.duration(run.duration)) (\(run.count) readings).")],
                rationale: "Charging normally raises the value steadily. A flat value can also come from stale cached data, Optimized Battery Charging holding at ~80%, or a source that stopped updating.",
                possibleExplanations: [
                    "Stale value: the source stopped updating.",
                    "Charging paused by the device (temperature or charge optimisation).",
                    "Charging fault (battery or circuitry). " + cannotDistinguishNote,
                ],
                nextSteps: ["Keep monitoring with the lid opened near the Mac every so often, so new readings are produced."])
        }
    }
}

// MARK: - Sudden drop

public struct SuddenDropRule: DiagnosticRule {
    public let id = "battery.suddenDrop"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        [Component.left, .right].compactMap { bud in
            guard let drop = context.lastSuddenDrop(for: bud) else { return nil }
            let gap = drop.after.observedAt.timeIntervalSince(drop.before.observedAt)
            return Finding(
                ruleID: id,
                title: "\(bud.displayName) dropped from \(drop.before.percent)% to \(drop.after.percent)%",
                component: bud,
                classification: .warning,
                confidence: .medium,
                evidence: [
                    Evidence(observedAt: drop.before.observedAt, source: drop.before.origin,
                             statement: "Last reading before the drop: \(Fmt.reading(drop.before)) at \(Fmt.date(drop.before.observedAt))."),
                    Evidence(observedAt: drop.after.observedAt, source: drop.after.origin,
                             statement: "Next reading: \(Fmt.reading(drop.after)) at \(Fmt.date(drop.after.observedAt)), \(Fmt.duration(gap)) later. The Mac received no readings in between."),
                ],
                rationale: "This marks when the problem became visible. The Mac only sees AirPods readings when the set is nearby and active, so it cannot tell how the earbud was used or stored during the gap.",
                possibleExplanations: [
                    "The earbud was used or left outside the case and ran completely flat (a full discharge, which can trigger battery protection).",
                    "A sudden fault that made the earbud stop reporting a real value.",
                ],
                nextSteps: ["Compare the drop time with what happened to the earbud then, for example whether it was left out of the case."])
        }
    }
}

// MARK: - Charging history (positive evidence)

public struct ChargingHistoryRule: DiagnosticRule {
    public let id = "battery.chargingHistory"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        [Component.left, .right].compactMap { bud in
            guard let episode = context.lastSuccessfulCharge(for: bud) else { return nil }
            let minutes = episode.end.observedAt.timeIntervalSince(episode.start.observedAt)
            return Finding(
                ruleID: id,
                title: "\(bud.displayName) last charged normally on \(Fmt.date(episode.end.observedAt))",
                component: bud,
                classification: .healthy,
                confidence: .medium,
                evidence: [Evidence(
                    observedAt: episode.start.observedAt, source: episode.end.origin,
                    statement: "Rose from \(episode.start.percent)% to \(episode.end.percent)% while charging, in \(Fmt.duration(minutes)) (\(Fmt.date(episode.start.observedAt)) – \(Fmt.date(episode.end.observedAt))).")],
                rationale: "This shows that the case contacts, the case's charging output, and the earbud's charging circuit all worked at that time. It does not prove they still work now.",
                possibleExplanations: [],
                nextSteps: [])
        }
    }
}

// MARK: - Missing / stale current value

public struct MissingTelemetryRule: DiagnosticRule {
    public let id = "telemetry.missing"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        guard context.snapshot.primaryAirPods != nil || !context.snapshot.log.batteryReadings.isEmpty else { return [] }

        // When nothing is published at all, the set is simply inactive (lid closed, out of range).
        // That is normal and gets one neutral note instead of three warnings.
        let reported = Component.allCases.filter { context.currentBattery(for: $0) != nil }
        if reported.isEmpty {
            let lastSeen = context.snapshot.log.batteryReadings.last?.observedAt
            return [Finding(
                ruleID: id,
                title: "AirPods are not active right now",
                classification: .insufficientData,
                confidence: .high,
                evidence: [Evidence(
                    observedAt: lastSeen, source: .accessoryPowerSources,
                    statement: "No component currently has a published battery value." + (lastSeen.map { " Last log reading: \(Fmt.date($0))." } ?? ""))],
                rationale: "macOS only publishes AirPods batteries while the set is active nearby. Current values are unavailable; findings are based on log history.",
                nextSteps: ["Open the case lid next to the Mac, wait 10 seconds, and refresh to get current values."])]
        }

        return Component.allCases.compactMap { component in
            guard context.currentBattery(for: component) == nil else { return nil }

            if let last = context.readings(for: component).last {
                var evidence = [Evidence(
                    observedAt: last.observedAt, source: last.origin,
                    statement: "No current value from power sources or system_profiler. Last value seen: \(Fmt.reading(last)) at \(Fmt.date(last.observedAt)).")]
                if let unpublish = context.snapshot.log.unpublishEvents.last(where: { $0.component == component }) {
                    evidence.append(Evidence(
                        observedAt: unpublish.observedAt, source: .unifiedLog,
                        statement: "macOS removed this battery from its power-source registry at \(Fmt.date(unpublish.observedAt)) (\"Power source unpublish\")."))
                }
                return Finding(
                    ruleID: id,
                    title: "\(component.displayName) battery not currently reported",
                    component: component,
                    classification: .warning,
                    confidence: .high,
                    evidence: evidence,
                    rationale: "Other parts of the set (\(reported.map(\.lowercaseName).joined(separator: ", "))) are reported right now, but this one is not. macOS stops publishing a value when it is no longer refreshed, so the last known value is shown instead and may be stale.",
                    possibleExplanations: [
                        "The component is not being heard right now (lid closed, out of range, or not communicating).",
                        "Only a stale value was available, and macOS removed it.",
                    ],
                    nextSteps: ["Open the case lid next to the Mac and refresh."])
            }
            return Finding(
                ruleID: id,
                title: "No battery data for \(component.displayName)",
                component: component,
                classification: .insufficientData,
                confidence: .high,
                evidence: [Evidence(observedAt: nil, source: .unifiedLog, statement: "No battery value from any source in the inspected window.")],
                rationale: "Without any reading, nothing can be concluded about this component's battery.",
                nextSteps: ["Open the case lid next to the Mac, wait 10 seconds, and refresh. Increase the log history window."])
        }
    }
}

// MARK: - Battery health limitation

public struct BatteryHealthVisibilityRule: DiagnosticRule {
    public let id = "battery.healthNotExposed"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        [Finding(
            ruleID: id,
            title: "Battery health is not exposed by macOS",
            classification: .insufficientData,
            confidence: .high,
            evidence: [Evidence(
                observedAt: nil, source: .accessoryPowerSources,
                statement: "No AirPods source reports capacity, cycle count, voltage, temperature, or charge current. Only charge percentage and a charging flag are available.")],
            rationale: "Battery percentage is not battery health. A worn-out cell can still show 100%. This tool therefore never reports battery health for AirPods.",
            nextSteps: ["Apple Support can run diagnostics that read battery health directly from the earbuds."])]
    }
}
