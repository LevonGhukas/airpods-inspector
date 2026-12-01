import XCTest
@testable import DiagnosticsCore

/// Clean-slate verdicts and earbud status, on synthetic MOCK data.
final class CleanSlateTests: XCTestCase {
    private func completedSession(after status: EarbudStatus, skipping: [CleanSlateSession.Step] = []) -> CleanSlateSession {
        var session = CleanSlateSession(component: .left, startedAt: MockScenario().time(100))
        for step in CleanSlateSession.resettingSteps {
            session.mark(step, skipping.contains(step) ? .skipped : .done, at: MockScenario().time(100.5))
        }
        session.recordAfter(status)
        return session
    }

    func testStatusOfSilentEarbud() {
        let context = MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90)
        let status = EarbudStatus(component: .left, context: context, since: MockScenario().time(80))
        XCTAssertTrue(status.paired)
        XCTAssertEqual(status.radio, .notHeard)
        XCTAssertEqual(status.aacpState, "Disconnected")
    }

    func testOldRadioContactDoesNotCountAfterSince() {
        // The left earbud was heard at hour ~2; with `since` after that it must not count as heard.
        let context = MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90)
        XCTAssertEqual(EarbudStatus(component: .left, context: context).radio, .heard)
        XCTAssertEqual(EarbudStatus(component: .left, context: context, since: MockScenario().time(50)).radio, .notHeard)
    }

    func testFullCleanSlateWithSilentEarbudIndicatesHardware() {
        let context = MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90)
        let session = completedSession(after: EarbudStatus(component: .left, context: context, since: MockScenario().time(80)))
        XCTAssertEqual(session.verdict, .hardwareIndicated)
        XCTAssertTrue(session.verdictExplanation.contains("ruled out as far as a user can"))
    }

    func testSkippedStepMakesVerdictIncompleteNotHardware() {
        let context = MockScenario.leftStuckAfterDeepDischarge().context(windowHours: 90)
        let session = completedSession(
            after: EarbudStatus(component: .left, context: context, since: MockScenario().time(80)),
            skipping: [.restartBluetooth])
        XCTAssertEqual(session.verdict, .cleanSlateIncomplete)
        XCTAssertTrue(session.verdictExplanation.contains("Restart the Mac's Bluetooth service"))
    }

    func testRadioAfterRepairingMeansRecovered() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        s.battery(.left, 5, charging: true, [.headsetAdvertisement, .aacp], at: 101)
        let status = EarbudStatus(component: .left, context: s.context(windowHours: 101), since: s.time(100.5))
        XCTAssertEqual(completedSession(after: status).verdict, .recovered)
    }

    func testUnpairedAfterIsReportedAsNotPaired() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        s.device = nil
        let status = EarbudStatus(component: .left, context: s.context(windowHours: 90), since: s.time(80))
        XCTAssertEqual(completedSession(after: status).verdict, .notPaired)
    }

    func testNoAfterMeasurementMeansNotMeasured() {
        XCTAssertEqual(CleanSlateSession(component: .left, startedAt: Date()).verdict, .notMeasured)
    }
}
