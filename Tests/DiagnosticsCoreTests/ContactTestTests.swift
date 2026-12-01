import XCTest
@testable import DiagnosticsCore

/// Contact test analysis, on synthetic MOCK data. Times are hours from `MockScenario.start`.
final class ContactTestTests: XCTestCase {
    /// Runs the four steps one minute apart, starting at hour 100.
    private func completedTest(_ s: MockScenario, lights: [Int: CaseLight] = [:]) -> ContactTest {
        var test = ContactTest(component: .left, startedAt: s.time(100))
        for minute in 1...3 { test.advance(at: s.time(100 + Double(minute) / 60)) }
        test.advance(at: s.time(100 + 4.0 / 60))
        test.lights = lights
        return test
    }

    private func minute(_ m: Double) -> Double { 100 + m / 60 }

    func testDetectedOnInsertionWithoutRadioMeansCauseInsideEarbud() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        s.battery(.right, 100, charging: true, [.headsetAdvertisement, .caseAdvertisement], at: minute(0.5))
        s.aacp(.left, level: 0, .disconnected, at: minute(0.6))
        s.battery(.left, 1, charging: true, .caseAdvertisement, at: minute(2.2))   // only-left step
        let test = completedTest(s, lights: [2: .amber])
        let result = test.analyze(s.context(windowHours: 101))
        XCTAssertEqual(result.verdict, .detectedButSilent)
        XCTAssertTrue(result.evidence.contains { $0.contains("reported it after") })
        XCTAssertTrue(result.evidence.contains { $0.contains("Consistent with the case detecting") })
        XCTAssertTrue(result.explanation.contains("cannot tell these apart"))
    }

    func testCaseHeardButEarbudNeverReportedMeansNotDetected() {
        var s = MockScenario()
        s.battery(.chargingCase, 100, charging: true, .caseAdvertisement, at: minute(0.5))
        s.battery(.chargingCase, 100, charging: true, .caseAdvertisement, at: minute(2.5))
        let result = completedTest(s).analyze(s.context(windowHours: 101))
        XCTAssertEqual(result.verdict, .notDetected)
    }

    func testNoCaseBroadcastIsInconclusive() {
        let s = MockScenario()
        XCTAssertEqual(completedTest(s).analyze(s.context(windowHours: 101)).verdict, .inconclusive)
    }

    func testRadioContactMeansResponding() {
        var s = MockScenario()
        s.battery(.left, 3, charging: true, [.headsetAdvertisement, .caseAdvertisement], at: minute(2.3))
        XCTAssertEqual(completedTest(s).analyze(s.context(windowHours: 101)).verdict, .budResponding)
    }

    func testReadingsFromBeforeTheTestAreIgnored() {
        var s = MockScenario()
        s.battery(.left, 1, charging: true, .caseAdvertisement, at: 99)   // before the test
        XCTAssertEqual(completedTest(s).analyze(s.context(windowHours: 101)).verdict, .inconclusive)
    }

    func testValueStillReportedAfterRemovalIsFlaggedAsPossiblyCached() {
        var s = MockScenario()
        s.battery(.left, 1, charging: true, .caseAdvertisement, at: minute(1.5))   // both-out step
        s.battery(.left, 1, charging: true, .caseAdvertisement, at: minute(2.2))
        let result = completedTest(s).analyze(s.context(windowHours: 101))
        XCTAssertTrue(result.evidence.contains { $0.contains("may be cached") })
    }

    func testStepsAdvanceAndFinish() {
        let s = MockScenario()
        var test = ContactTest(component: .left, startedAt: s.time(0))
        XCTAssertEqual(test.currentStep, 0)
        for i in 1...3 { test.advance(at: s.time(Double(i))) }
        XCTAssertTrue(test.isLastStep)
        XCTAssertFalse(test.isFinished)
        test.advance(at: s.time(4))
        XCTAssertTrue(test.isFinished)
        test.advance(at: s.time(5))
        XCTAssertEqual(test.stepStarts.count, 4, "Advancing after finish must not add steps")
    }
}
