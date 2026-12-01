import XCTest
@testable import DiagnosticsCore

/// Recovery verification and report export, on synthetic MOCK data.
final class RecoveryVerifierTests: XCTestCase {
    private func baseline(_ scenario: MockScenario, at hours: Double) -> RecoveryBaseline {
        RecoveryBaseline(stepID: "test", component: .left, context: scenario.context(windowHours: hours))
    }

    func testRadioContactAfterBaselineMeansRecovered() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        let base = baseline(s, at: 90)
        s.battery(.left, 3, charging: true, [.headsetAdvertisement, .caseAdvertisement], at: 92)
        XCTAssertEqual(RecoveryVerifier.check(base, against: s.context(windowHours: 92)).outcome, .recovered)
    }

    func testLiveAACPStateAfterBaselineMeansRecovered() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        let base = baseline(s, at: 90)
        s.aacp(.left, level: 4, .charging, at: 91)
        XCTAssertEqual(RecoveryVerifier.check(base, against: s.context(windowHours: 91)).outcome, .recovered)
    }

    func testChangedValueWithoutRadioMeansChanged() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        let base = baseline(s, at: 90)
        s.battery(.left, 6, charging: true, .caseAdvertisement, at: 93)
        XCTAssertEqual(RecoveryVerifier.check(base, against: s.context(windowHours: 93)).outcome, .changed)
    }

    func testIdenticalValuesMeanNoChange() {
        var s = MockScenario.leftStuckAfterDeepDischarge()
        let base = baseline(s, at: 90)
        s.battery(.left, 1, charging: true, .caseAdvertisement, at: 95)
        let result = RecoveryVerifier.check(base, against: s.context(windowHours: 95))
        XCTAssertEqual(result.outcome, .noChange)
    }

    func testNoNewReadingsMeansNoNewData() {
        let s = MockScenario.leftStuckAfterDeepDischarge()
        let base = baseline(s, at: 90)
        XCTAssertEqual(RecoveryVerifier.check(base, against: s.context(windowHours: 100)).outcome, .noNewData)
    }

    func testAirPods4GetsQuotedResetStepsOtherModelsGetLink() {
        let a4 = RecoveryPlan.steps(for: .left, productName: "AirPods 4 (ANC)").first { $0.id == "reset" }
        XCTAssertTrue(a4?.instructions.contains { $0.contains("Double-tap the front of the case") } ?? false)
        let other = RecoveryPlan.steps(for: .left, productName: "AirPods Pro").first { $0.id == "reset" }
        XCTAssertFalse(other?.instructions.contains { $0.contains("Double-tap") } ?? true)
        XCTAssertEqual(other?.reference?.absoluteString, "https://support.apple.com/en-us/118531")
    }
}

final class ExportTests: XCTestCase {
    private func report(_ scenario: MockScenario = .leftStuckAfterDeepDischarge()) -> (DiagnosticReport, InspectionSnapshot) {
        let context = scenario.context(windowHours: 90)
        let result = DiagnosticEngine().run(context)
        let report = ReportBuilder.build(
            snapshot: context.snapshot, result: result, declaredModels: DeclaredModels(), monitoringSamples: [], now: context.now)
        return (report, context.snapshot)
    }

    func testJSONRoundTripKeepsFindingsAndTimeline() throws {
        let (report, _) = report()
        let data = try ReportExporter.json(report)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DiagnosticReport.self, from: data)
        XCTAssertEqual(decoded.findings.map(\.id), report.findings.map(\.id))
        XCTAssertEqual(decoded.batteryTimeline.count, report.batteryTimeline.count)
        XCTAssertEqual(decoded.overall, .suspectedHardwareFailure)
    }

    func testMockDataIsLabelledInReports() throws {
        let (report, _) = report()
        XCTAssertTrue(report.notice.contains("MOCK"))
        XCTAssertTrue(ReportExporter.html(report).contains("MOCK DATA"))
    }

    func testRedactionRemovesNamesSerialsAndAddresses() throws {
        let (report, snapshot) = report()
        let redactor = Redactor(snapshot: snapshot)
        for text in [String(decoding: try ReportExporter.json(report, redactor: redactor), as: UTF8.self),
                     ReportExporter.html(report, redactor: redactor)] {
            XCTAssertFalse(text.contains("Test AirPods"))
            XCTAssertFalse(text.contains("MOCKLEFT"))
            XCTAssertFalse(text.contains("MOCKRIGHT"))
            XCTAssertFalse(text.contains("AA:BB:CC:DD:EE:01"))
            XCTAssertTrue(text.contains("[serial-left]"))
        }
    }

    func testRedactorHandlesUnknownAddressesAndLongestNameFirst() {
        let redactor = Redactor(replacements: [("Alex's AirPods", "[device-1]"), ("Alex's AirPods Case", "[device-2]")])
        XCTAssertEqual(redactor.redact("Alex's AirPods Case near 12:34:56:78:9a:bc"), "[device-2] near XX:XX:XX:XX:XX:XX")
    }

    func testHTMLEscapesDeviceProvidedText() {
        var scenario = MockScenario.healthySet()
        scenario.device?.name = "<script>alert(1)</script>"
        let context = scenario.context(windowHours: 4)
        let report = ReportBuilder.build(snapshot: context.snapshot, result: DiagnosticEngine().run(context),
                                         declaredModels: DeclaredModels(), monitoringSamples: [])
        let html = ReportExporter.html(report)
        XCTAssertFalse(html.contains("<script>alert"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
    }

    func testTimelineCompactionKeepsEveryChangeAndRunEdges() {
        let t0 = Date(timeIntervalSince1970: 0)
        let values = [5, 5, 5, 6, 6, 1, 1, 1, 1]
        let readings = values.enumerated().map { index, value in
            BatteryReading(component: .left, percent: value, isCharging: true, sources: .caseAdvertisement,
                           observedAt: t0.addingTimeInterval(Double(index) * 60), origin: .mock)
        }
        let compact = TimelineCompactor.collapse(readings)
        XCTAssertEqual(compact.map(\.percent), [5, 5, 6, 6, 1, 1])
        XCTAssertEqual(compact.first?.observedAt, readings.first?.observedAt)
        XCTAssertEqual(compact.last?.observedAt, readings.last?.observedAt)
    }
}
