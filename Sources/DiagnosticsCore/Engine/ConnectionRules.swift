import Foundation

// MARK: - Identification

public struct DeviceIdentificationRule: DiagnosticRule {
    public let id = "device.identification"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        guard let device = context.snapshot.primaryAirPods else {
            let hasLogData = !context.snapshot.log.batteryReadings.isEmpty
            return [Finding(
                ruleID: id,
                title: "No AirPods found in system_profiler",
                classification: .insufficientData,
                confidence: .high,
                evidence: [Evidence(observedAt: nil, source: .systemProfiler,
                                    statement: hasLogData ? "No AirPods-family device is listed, but the log contains AirPods battery events." : "No AirPods-family device is listed and no AirPods log events were found.")],
                rationale: "Device-level checks need the AirPods to be paired with this Mac.",
                nextSteps: ["Pair the AirPods with this Mac (normal setup, outside this tool), open the case lid nearby, and refresh."])]
        }

        let pid = device.productIDValue
        let productName = context.snapshot.log.productName ?? pid.flatMap { ModelCatalog.knownProductIDs[$0] }
        var evidence = [
            Evidence(observedAt: nil, source: .systemProfiler,
                     statement: "\"\(device.name)\": \(device.isConnected ? "connected" : "paired, not connected"), vendor \(device.vendorID ?? "?"), product \(device.productID ?? "?")\(productName.map { " (\($0))" } ?? "")."),
            Evidence(observedAt: nil, source: .systemProfiler,
                     statement: "Serial numbers: set \(device.serialNumber != nil ? "present" : "missing"), left \(device.serialNumberLeft != nil ? "present" : "missing"), right \(device.serialNumberRight != nil ? "present" : "missing")."),
        ]
        let audioPaired = context.snapshot.pairedDevices.filter(\.isAudio)
        if !audioPaired.isEmpty {
            evidence.append(Evidence(
                observedAt: nil, source: .ioBluetooth,
                statement: "IOBluetooth lists \(audioPaired.count) paired audio device(s); the AirPods appear as a single device with one Bluetooth address."))
        }

        let missingSerial = device.serialNumberLeft == nil || device.serialNumberRight == nil
        return [Finding(
            ruleID: id,
            title: "AirPods identified: \(productName ?? device.name)",
            classification: missingSerial ? .warning : .healthy,
            confidence: .high,
            evidence: evidence,
            rationale: "AirPods present one Bluetooth identity for the whole set. The two earbuds are distinguished only by per-earbud serial numbers and per-earbud fields inside Apple's protocols, not as separate Bluetooth devices. That is normal and not a pairing fault."
                + (missingSerial ? " One earbud serial number is missing, so macOS currently knows only part of the set." : ""),
            nextSteps: missingSerial ? ["Open the case lid with both earbuds inside, near the Mac, and refresh."] : [])]
    }
}

// MARK: - AACP says "Disconnected"

public struct AACPDisconnectedRule: DiagnosticRule {
    public let id = "bluetooth.aacpDisconnected"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        [Component.left, .right].compactMap { bud in
            let reports = context.aacpReports(for: bud)
            guard let latest = reports.last, latest.state == .disconnected else { return nil }
            let disconnected = reports.filter { $0.state == .disconnected }
            guard disconnected.count >= 3 else { return nil }
            let firstOfStreak = reports.reversed().prefix { $0.state == .disconnected }.last ?? latest
            let lastGood = reports.last { $0.state != .disconnected }

            var evidence = [
                Evidence(observedAt: firstOfStreak.observedAt, source: .unifiedLog,
                         statement: "The primary earbud reported this earbud as \"Disconnected\" (level \(latest.level)) in every AACP report since \(Fmt.date(firstOfStreak.observedAt)): \(disconnected.count) reports."),
            ]
            if let lastGood {
                evidence.append(Evidence(
                    observedAt: lastGood.observedAt, source: .unifiedLog,
                    statement: "Last AACP report with a live state: \(lastGood.rawState) at level \(lastGood.level) on \(Fmt.date(lastGood.observedAt))."))
            }
            return Finding(
                ruleID: id,
                title: "Primary earbud reports the \(bud.lowercaseName) as disconnected",
                component: bud,
                classification: .warning,
                confidence: .high,
                evidence: evidence,
                rationale: "AACP is Apple's control channel between the Mac and the primary earbud. The primary relays the other earbud's state. \"Disconnected\" means the primary earbud has no link to its partner. Note: the AACP \"status\" field stayed \"Good\" during these reports, so it is not a battery-health indicator.",
                possibleExplanations: [
                    "The partner earbud is powered down or not booting (see the battery findings).",
                    "The bud-to-bud link is broken (a synchronization problem between the earbuds).",
                ],
                nextSteps: ["After any recovery step, check whether this state changes to Charging or Discharging."])
        }
    }
}

// MARK: - Magic Pairing errors

public struct PairingErrorRule: DiagnosticRule {
    public let id = "pairing.magicPairingErrors"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        let events = context.snapshot.log.connectionEvents.filter { $0.kind == .magicPairing }
        let errors = events.filter(\.isError)

        guard let firstError = errors.first, let lastError = errors.last else {
            guard !events.isEmpty else { return [] }
            return [Finding(
                ruleID: id,
                title: "Magic Pairing succeeded (\(events.count) handshakes, no errors)",
                classification: .healthy,
                confidence: .medium,
                evidence: [Evidence(observedAt: events.last?.observedAt, source: .unifiedLog,
                                    statement: "\(events.count) Magic Pairing results, all status 0.")],
                rationale: "The iCloud-synced key exchange between this Mac and the AirPods works.")]
        }

        let resolved = events.contains { !$0.isError && $0.observedAt > lastError.observedAt }
        let onset = context.earliestRadioSilenceOnset
        let afterOnset = onset.map { firstError.observedAt > $0 } ?? false
        let names = Set(errors.map { "\($0.detail) (\($0.code))" }).sorted().joined(separator: ", ")

        var evidence = [Evidence(
            observedAt: firstError.observedAt, source: .unifiedLog,
            statement: "\(errors.count) Magic Pairing errors between \(Fmt.date(firstError.observedAt)) and \(Fmt.date(lastError.observedAt)): \(names).")]
        if resolved {
            evidence.append(Evidence(observedAt: nil, source: .unifiedLog,
                                     statement: "A later Magic Pairing attempt succeeded (status 0)."))
        }
        if let onset, afterOnset {
            evidence.append(Evidence(
                observedAt: onset, source: .unifiedLog,
                statement: "The errors began \(Fmt.duration(firstError.observedAt.timeIntervalSince(onset))) after an earbud stopped communicating (\(Fmt.date(onset)))."))
        }

        let classification: Classification
        let confidence: Confidence
        let rationale: String
        if afterOnset || resolved {
            classification = .warning
            confidence = .low
            rationale = "KEY_NOT_FOUND means the AirPods did not recognise the pairing key the Mac offered. That is expected right after an AirPods reset or re-pair. "
                + (afterOnset ? "Because the errors began after the earbud problem, they are more likely a consequence of reset/re-pair attempts than its cause. " : "")
                + (resolved ? "Pairing later succeeded, so the error is not ongoing." : "")
        } else {
            classification = .suspectedSoftwareOrPairingIssue
            confidence = .medium
            rationale = "Pairing errors are ongoing and did not follow a known earbud problem. The pairing keys stored on the Mac, in iCloud, and on the AirPods may disagree."
        }

        return [Finding(
            ruleID: id,
            title: "Magic Pairing errors" + (resolved ? " (since resolved)" : ""),
            classification: classification,
            confidence: confidence,
            evidence: evidence,
            rationale: rationale,
            possibleExplanations: [
                "AirPods were reset, so their keys changed while the Mac still held old keys.",
                "iCloud key sync between your Apple devices is delayed.",
            ],
            nextSteps: resolved ? [] : ["Re-pair the AirPods through your iPhone or System Settings (a manual user step; this tool never changes pairing)."])]
    }
}

// MARK: - Disconnections

public struct DisconnectFrequencyRule: DiagnosticRule {
    public let id = "bluetooth.disconnects"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        let log = context.snapshot.log
        guard let from = log.queriedFrom, let to = log.queriedTo, to > from else { return [] }
        let disconnects = log.connectionEvents.filter { $0.kind == .aclDisconnect }
        let days = max(to.timeIntervalSince(from) / 86_400, 1.0 / 24)
        let rate = Double(disconnects.count) / days
        let reasons = Dictionary(grouping: disconnects, by: \.code)
            .map { "reason \($0.key) ×\($0.value.count)" }.sorted().joined(separator: ", ")

        let frequent = rate > context.thresholds.frequentDisconnectsPer24h
        return [Finding(
            ruleID: id,
            title: frequent ? "Frequent Bluetooth disconnections" : "Bluetooth link disconnections within normal range",
            classification: frequent ? .warning : .healthy,
            confidence: .low,
            evidence: [Evidence(
                observedAt: disconnects.last?.observedAt, source: .unifiedLog,
                statement: "\(disconnects.count) link disconnections in \(Fmt.duration(to.timeIntervalSince(from))) (≈\(String(format: "%.1f", rate)) per 24 h)" + (reasons.isEmpty ? "." : ": \(reasons)."))],
            rationale: "AirPods disconnect normally whenever they go back into the case or switch to another device. Only an unusually high rate suggests an unstable link. Reason codes are internal values and are not documented by Apple.",
            possibleExplanations: frequent ? ["Radio interference or range problems.", "Automatic switching between your Apple devices.", "Repeated reset or re-pair attempts."] : [],
            nextSteps: frequent ? ["Check whether the disconnections cluster around reset attempts or normal case use."] : [])]
    }
}

// MARK: - Replacement / mismatched earbud

public struct ReplacementBudRule: DiagnosticRule {
    public let id = "pairing.replacementBud"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        guard context.snapshot.primaryAirPods != nil || !context.snapshot.log.batteryReadings.isEmpty else { return [] }
        return [Component.left, .right].compactMap { bud in
            if let contact = context.lastRadioContact(for: bud) {
                // Only worth reporting when this earbud currently has a problem.
                guard context.radioSilence(for: bud) != nil
                        || context.aacpReports(for: bud).last?.state == .disconnected else { return nil }
                return Finding(
                    ruleID: id,
                    title: "\(bud.displayName) previously worked as part of this set",
                    component: bud,
                    classification: .healthy,
                    confidence: .medium,
                    evidence: [Evidence(
                        observedAt: contact, source: .unifiedLog,
                        statement: "On \(Fmt.date(contact)) this earbud was reported over the set's own radio/AACP path, in sync with the other earbud.")],
                    rationale: "An earbud that was never synchronized with this set would not appear on the set's radio/AACP path. This one did, so an incompatible or never-paired replacement earbud is unlikely to be the cause. A mixed-origin earbud is not a problem in itself.",
                    nextSteps: [])
            }
            return Finding(
                ruleID: id,
                title: "Cannot tell whether the \(bud.lowercaseName) was ever synchronized with this set",
                component: bud,
                classification: .insufficientData,
                confidence: .medium,
                evidence: [Evidence(observedAt: nil, source: .unifiedLog,
                                    statement: "This earbud was never heard over the radio/AACP path in the inspected log window.")],
                rationale: "A replacement earbud that was never synchronized would look like this, but so would an earbud that was simply unused or silent during the whole window.",
                nextSteps: ["Increase the log history window (logs are kept for several days)."])
        }
    }
}

// MARK: - Model numbers

public struct ModelCompatibilityRule: DiagnosticRule {
    public let id = "device.modelCompatibility"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        let declared = context.declaredModels
        let verdict = ModelCatalog.check(declared)
        let declaredText = "Declared by the user (not readable by macOS): left \(declared.left.isEmpty ? "—" : declared.left), right \(declared.right.isEmpty ? "—" : declared.right), case \(declared.chargingCase.isEmpty ? "—" : declared.chargingCase)."
        let evidence = [Evidence(observedAt: nil, source: .userInput, statement: declaredText)]

        switch verdict {
        case .notDeclared:
            return [Finding(
                ruleID: id,
                title: "Model numbers not available",
                classification: .insufficientData,
                confidence: .high,
                evidence: [Evidence(observedAt: nil, source: .systemProfiler,
                                    statement: "macOS reports a product ID for the set but not the A-numbers printed on each part.")],
                rationale: "Model compatibility can only be checked if you enter the model numbers printed on the earbuds and the case.",
                nextSteps: ["Enter the model numbers (A30xx) in the Data Sources view."])]
        case .sameFamily(let family):
            let pidName = context.snapshot.primaryAirPods?.productIDValue.flatMap { ModelCatalog.knownProductIDs[$0] }
            let consistent = pidName == nil || pidName == family
            return [Finding(
                ruleID: id,
                title: "Declared models are all \(family)",
                classification: consistent ? .healthy : .warning,
                confidence: .medium,
                evidence: evidence + (pidName.map { [Evidence(observedAt: nil, source: .systemProfiler, statement: "The product ID reported by macOS corresponds to \($0).")] } ?? []),
                rationale: "According to Apple's model list (support.apple.com/en-us/109525), these parts belong to the same product family. Earbuds from different original sets of the same model are normally compatible."
                    + (consistent ? "" : " However, the product ID macOS reports belongs to a different family."),
                nextSteps: [])]
        case .mixedFamilies(let families):
            return [Finding(
                ruleID: id,
                title: "Declared models belong to different products",
                classification: .warning,
                confidence: .medium,
                evidence: evidence,
                rationale: "The parts belong to: \(families.joined(separator: ", ")). Apple earbuds work only with earbuds and cases of the same product.",
                nextSteps: ["Double-check the numbers printed on each part."])]
        case .unknownModel(let unknown):
            return [Finding(
                ruleID: id,
                title: "Unknown model number(s)",
                classification: .insufficientData,
                confidence: .high,
                evidence: evidence,
                rationale: "\(unknown.joined(separator: ", ")) is not in this tool's catalog, which covers AirPods 4, AirPods 4 (ANC), AirPods Pro 2 (USB-C) and AirPods Pro 3.",
                nextSteps: ["Check the number on Apple's page support.apple.com/en-us/109525."])]
        }
    }
}

// MARK: - Firmware

public struct FirmwareVisibilityRule: DiagnosticRule {
    public let id = "firmware.visibility"
    public init() {}

    public func evaluate(_ context: DiagnosticContext) -> [Finding] {
        guard context.snapshot.primaryAirPods != nil || !context.snapshot.log.firmware.isEmpty else { return [] }
        var evidence: [Evidence] = []
        if let device = context.snapshot.primaryAirPods {
            evidence.append(Evidence(
                observedAt: nil, source: .systemProfiler,
                statement: "Set firmware \(device.firmwareVersion ?? "not reported"), case firmware \(device.caseFirmwareVersion ?? "not reported")."))
        }
        let versions = Set(context.snapshot.log.firmware.map(\.version)).sorted()
        if !versions.isEmpty {
            evidence.append(Evidence(
                observedAt: context.snapshot.log.firmware.last?.observedAt, source: .unifiedLog,
                statement: "Firmware strings logged for the set: \(versions.joined(separator: ", "))."))
        }
        return [Finding(
            ruleID: id,
            title: "Per-earbud firmware is not exposed",
            classification: .insufficientData,
            confidence: .high,
            evidence: evidence,
            rationale: "macOS reports one firmware version for the whole set and never a separate version per earbud. A left/right firmware mismatch can therefore not be detected from the Mac."
                + (versions.count > 1 ? " Several version strings appear in the log, but macOS does not label which component (left, right, case, or another chip) each one belongs to, so they cannot be compared per earbud and are not evidence of a mismatch." : ""),
            nextSteps: ["On an iPhone: Settings › [your AirPods] shows the firmware version. Apple installs AirPods firmware updates automatically while the AirPods charge near a connected iPhone, iPad, or Mac; there is no manual update."])]
    }
}
