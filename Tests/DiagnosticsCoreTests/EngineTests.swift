import XCTest
@testable import DiagnosticsCore

/// Diagnostic engine tests on synthetic MOCK scenarios.
final class EngineTests: XCTestCase {
    private func run(_ context: DiagnosticContext) -> DiagnosticResult {
        DiagnosticEngine().run(context)
    }

    private func finding(_ result: DiagnosticResult, _ ruleID: String, _ component: Component? = nil) -> Finding? {
        result.findings.first { $0.ruleID == ruleID && $0.component == component }
    }

    // MARK: Failure pattern

    func testStuckLeftEarbudIsSuspectedHardwareButNotDefinitive() throws {
        let result = run(MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90))
        XCTAssertEqual(result.overall, .suspectedHardwareFailure)

        let stuck = try XCTUnwrap(finding(result, "battery.stuckLow", .left))
        XCTAssertEqual(stuck.classification, .suspectedHardwareFailure)
        XCTAssertNotEqual(stuck.confidence, .high, "Indirect evidence must never yield a high-confidence hardware verdict")
        XCTAssertTrue(stuck.rationale.contains("cannot distinguish"), "Must state that macOS cannot tell battery from circuitry")
        XCTAssertTrue(stuck.possibleExplanations.contains { $0.localizedCaseInsensitiveContains("firmware") })
        XCTAssertNil(finding(result, "battery.stuckLow", .right))
    }

    func testRadioSilenceAndAACPDisconnectAreDetected() throws {
        let result = run(MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90))
        let silence = try XCTUnwrap(finding(result, "bluetooth.budRadioSilence", .left))
        XCTAssertEqual(silence.classification, .warning)
        XCTAssertNil(finding(result, "bluetooth.budRadioSilence", .right))
        XCTAssertNotNil(finding(result, "bluetooth.aacpDisconnected", .left))
    }

    func testPriorSuccessfulChargeIsReportedAsPositiveEvidence() throws {
        let result = run(MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90))
        let history = try XCTUnwrap(finding(result, "battery.chargingHistory", .left))
        XCTAssertEqual(history.classification, .healthy)
        XCTAssertTrue(history.title.contains("charged normally"))
        XCTAssertNotNil(finding(result, "battery.suddenDrop", .left))
    }

    func testPairingErrorsAfterOnsetAreTreatedAsConsequence() throws {
        let result = run(MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90))
        let pairing = try XCTUnwrap(finding(result, "pairing.magicPairingErrors"))
        XCTAssertEqual(pairing.classification, .warning, "Errors after the onset and later resolved are not the root cause")
        XCTAssertEqual(pairing.confidence, .low)
        XCTAssertTrue(pairing.title.contains("resolved"))
    }

    func testOngoingPairingErrorsWithoutEarbudProblemAreSoftwareIssue() throws {
        var scenario = MockScenario.healthySet()
        scenario.pairing(code: 2, "KEY_NOT_FOUND", at: 3.5)
        scenario.pairing(code: 2, "KEY_NOT_FOUND", at: 3.6)
        let result = run(scenario.context(windowHours: 4))
        XCTAssertEqual(finding(result, "pairing.magicPairingErrors")?.classification, .suspectedSoftwareOrPairingIssue)
        XCTAssertEqual(result.overall, .suspectedSoftwareOrPairingIssue)
    }

    func testEarbudThatWorkedInThisSetIsNotBlamedOnReplacement() throws {
        let result = run(MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90))
        XCTAssertEqual(finding(result, "pairing.replacementBud", .left)?.classification, .healthy)
    }

    // MARK: Healthy and false-positive guards

    func testHealthySetHasNoAnomaliesBeyondKnownLimitations() {
        let result = run(MockScenario.healthySet().context(windowHours: 4, models: DeclaredModels(left: "A3056", right: "A3055", chargingCase: "A3059")))
        let real = result.anomalies.filter { $0.classification != .insufficientData }
        XCTAssertTrue(real.isEmpty, "Unexpected anomalies: \(real.map(\.title))")
        XCTAssertEqual(result.overall, .insufficientData, "Only the documented limitations should remain")
    }

    func testOneEarbudInUseWhileOtherChargesIsNotRadioSilence() {
        // Left stays in the case (case relay only) while the right is used.
        // The primary earbud still reports the left as charging over AACP, so it is not silent.
        var s = MockScenario()
        for hour in stride(from: 0.0, through: 4.0, by: 0.25) {
            s.battery(.left, 100, charging: true, .caseAdvertisement, at: hour)
            s.battery(.right, 90, charging: false, [.headsetAdvertisement, .aacp], at: hour + 0.01)
            s.aacp(.left, level: 100, .charging, at: hour + 0.02)
        }
        let result = run(s.context(windowHours: 4))
        XCTAssertNil(finding(result, "bluetooth.budRadioSilence", .left))
    }

    func testSetLyingInClosedCaseIsNotRadioSilence() {
        // Both earbuds only relayed by the case: nothing proves the set was active, so no verdict.
        var s = MockScenario()
        for hour in stride(from: 0.0, through: 10.0, by: 1.0) {
            s.battery(.left, 100, charging: true, .caseAdvertisement, at: hour)
            s.battery(.right, 100, charging: true, .caseAdvertisement, at: hour)
        }
        let result = run(s.context(windowHours: 10))
        XCTAssertNil(finding(result, "bluetooth.budRadioSilence", .left))
        XCTAssertNil(finding(result, "bluetooth.budRadioSilence", .right))
    }

    func testNothingPublishedGivesOneNeutralNoteInsteadOfThreeWarnings() {
        var s = MockScenario.healthySet()
        s.powerSources = []
        let result = run(s.context(windowHours: 4))
        let missing = result.findings.filter { $0.ruleID == "telemetry.missing" }
        XCTAssertEqual(missing.count, 1)
        XCTAssertEqual(missing.first?.classification, .insufficientData)
    }

    func testOnlyLeftMissingWhileOthersPublishedIsAWarning() {
        var s = MockScenario.healthySet()
        s.powerSources.removeAll { $0.component == .left }
        s.device?.batteryLeft = nil
        let result = run(s.context(windowHours: 4))
        XCTAssertEqual(finding(result, "telemetry.missing", .left)?.classification, .warning)
        XCTAssertNil(finding(result, "telemetry.missing", .right))
    }

    // MARK: Missing / unavailable telemetry

    func testEmptySnapshotReportsInsufficientData() {
        var s = MockScenario()
        s.device = nil
        let result = run(s.context(windowHours: 1))
        XCTAssertEqual(result.overall, .insufficientData)
        XCTAssertEqual(finding(result, "device.identification")?.classification, .insufficientData)
        XCTAssertTrue(result.findings.allSatisfy { $0.classification == .insufficientData || $0.classification == .healthy })
    }

    func testBatteryHealthIsAlwaysReportedAsUnavailable() {
        for context in [MockScenario.healthySet().context(windowHours: 4),
                        MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90)] {
            XCTAssertEqual(finding(run(context), "battery.healthNotExposed")?.classification, .insufficientData)
        }
    }

    func testPerEarbudFirmwareIsReportedAsUnavailable() {
        let result = run(MockScenario.healthySet().context(windowHours: 4))
        XCTAssertEqual(finding(result, "firmware.visibility")?.classification, .insufficientData)
    }

    func testStuckLowWithoutChargingFlagIsOnlyAWarning() throws {
        var s = MockScenario()
        for hour in stride(from: 0.0, through: 2.0, by: 0.25) {
            s.battery(.left, 1, charging: false, .caseAdvertisement, at: hour)
        }
        let stuck = try XCTUnwrap(finding(run(s.context(windowHours: 2)), "battery.stuckLow", .left))
        XCTAssertEqual(stuck.classification, .warning)
        XCTAssertEqual(stuck.confidence, .low)
    }

    func testFrequentDisconnectsAreFlagged() {
        var s = MockScenario.healthySet()
        for i in 0..<30 { s.disconnect(at: Double(i) * 0.1) }
        XCTAssertEqual(finding(run(s.context(windowHours: 4)), "bluetooth.disconnects")?.classification, .warning)
    }

    // MARK: Classification ordering

    func testOverallPicksMostSevereAndIgnoresInsufficientData() {
        func f(_ c: Classification) -> Finding {
            Finding(ruleID: "t.\(c.rawValue)", title: "", classification: c, confidence: .low, evidence: [], rationale: "")
        }
        XCTAssertEqual(DiagnosticResult(generatedAt: Date(), findings: [f(.insufficientData), f(.warning)]).overall, .warning)
        XCTAssertEqual(DiagnosticResult(generatedAt: Date(), findings: [f(.healthy), f(.insufficientData)]).overall, .insufficientData)
        XCTAssertEqual(DiagnosticResult(generatedAt: Date(), findings: [f(.suspectedSoftwareOrPairingIssue), f(.suspectedHardwareFailure)]).overall, .suspectedHardwareFailure)
        XCTAssertEqual(DiagnosticResult(generatedAt: Date(), findings: []).overall, .insufficientData)
    }

    func testFindingsAreSortedMostSevereFirst() {
        let result = run(MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90))
        let ranks = result.findings.map(\.classification.severityRank)
        XCTAssertEqual(ranks, ranks.sorted(by: >))
    }
}
