import XCTest
@testable import DiagnosticsCore

/// Overnight watch state machine, on synthetic MOCK data.
final class OvernightWatchTests: XCTestCase {
    func testNoDataProducesNoEvents() {
        let s = MockScenario.leftStuckAfterDeepDischarge()
        var watch = OvernightWatch(component: .left, context: s.context(windowHours: 90))
        XCTAssertNil(watch.update(with: s.context(windowHours: 95)))
        XCTAssertEqual(watch.events.map(\.kind), [.started])
        XCTAssertNil(watch.lastDataAt)
    }

    func testUnchangedDataIsReportedOnceAsDataResumed() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        var watch = OvernightWatch(component: .left, context: s.context(windowHours: 90))
        s.battery(.left, 1, charging: true, .caseAdvertisement, at: 92)
        XCTAssertEqual(watch.update(with: s.context(windowHours: 92))?.kind, .dataResumed)
        s.battery(.left, 1, charging: true, .caseAdvertisement, at: 93)
        XCTAssertNil(watch.update(with: s.context(windowHours: 93)), "Same kind of event must not be reported twice")
        XCTAssertNotNil(watch.lastDataAt)
    }

    func testRecoveryIsReportedOnceAndMarksWatch() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        var watch = OvernightWatch(component: .left, context: s.context(windowHours: 90))
        s.battery(.left, 4, charging: true, [.headsetAdvertisement, .caseAdvertisement], at: 96)
        XCTAssertEqual(watch.update(with: s.context(windowHours: 96))?.kind, .recovered)
        XCTAssertTrue(watch.isRecovered)
        XCTAssertNil(watch.update(with: s.context(windowHours: 97)))
        watch.stop(at: s.time(98))
        XCTAssertEqual(watch.events.last?.kind, .stopped)
        XCTAssertTrue(watch.events.last?.text.contains("recovered") ?? false)
    }

    func testChangeWithoutRadioIsReportedThenRecoveryStillReported() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        var watch = OvernightWatch(component: .left, context: s.context(windowHours: 90))
        s.battery(.left, 8, charging: true, .caseAdvertisement, at: 94)
        XCTAssertEqual(watch.update(with: s.context(windowHours: 94))?.kind, .changed)
        s.aacp(.left, level: 10, .charging, at: 95)
        XCTAssertEqual(watch.update(with: s.context(windowHours: 95))?.kind, .recovered)
    }

    func testStopWithoutDataExplainsLikelyCause() {
        let s = MockScenario.leftStuckAfterDeepDischarge()
        var watch = OvernightWatch(component: .left, context: s.context(windowHours: 90))
        watch.stop(at: s.time(100))
        XCTAssertTrue(watch.events.last?.text.contains("lid open") ?? false)
    }
}
