import XCTest
@testable import DiagnosticsCore

/// Parsing tests. All inputs are synthetic MOCK fixtures (see Fixtures/README.md).
final class UnifiedLogParserTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func parsedFixture(address: String? = "AA:BB:CC:DD:EE:01") throws -> (LogObservations, Int) {
        let result = UnifiedLogParser(deviceAddress: address).parse(ndjson: try fixture("mock_unified_log.ndjson"))
        return (result.observations, result.skippedLines)
    }

    func testBatteryReadingsCarryValueChargingFlagAndTransportPath() throws {
        let (obs, _) = try parsedFixture()
        let left = try XCTUnwrap(obs.batteryReadings.first { $0.component == .left })
        XCTAssertEqual(left.percent, 1)
        XCTAssertEqual(left.isCharging, true)
        XCTAssertEqual(left.sources, .caseAdvertisement)
        XCTAssertTrue(left.sources?.isCaseRelayOnly ?? false)
        XCTAssertFalse(left.provesBudRadioPath)

        let right = try XCTUnwrap(obs.batteryReadings.first { $0.component == .right })
        XCTAssertEqual(right.percent, 87)
        XCTAssertEqual(right.isCharging, false)
        XCTAssertEqual(right.sources, [.headsetAdvertisement, .aacp])
        XCTAssertTrue(right.provesBudRadioPath)
    }

    func testRepeatedMessagesAreDeduplicatedByDeviceTimestamp() throws {
        let (obs, _) = try parsedFixture()
        // The same three values appear in two messages; the second copy must be dropped.
        XCTAssertEqual(obs.batteryReadings.count, 3)
    }

    func testEventsForOtherDevicesAreIgnoredWhenAddressIsKnown() throws {
        let (filtered, _) = try parsedFixture()
        XCTAssertFalse(filtered.batteryReadings.contains { $0.percent == 55 })
        XCTAssertEqual(filtered.connectionEvents.filter { $0.kind == .aclDisconnect }.count, 1)

        let (unfiltered, _) = try parsedFixture(address: nil)
        XCTAssertTrue(unfiltered.batteryReadings.contains { $0.percent == 55 })
        XCTAssertEqual(unfiltered.connectionEvents.filter { $0.kind == .aclDisconnect }.count, 2)
    }

    func testSecondAirPodsSetIsNotMixedIn() throws {
        // Regression: another AirPods set near the Mac reported "Left: Charging" over AACP and was
        // counted as the inspected set's left earbud. Messages that carry only a UUID must be
        // attributed via the UUID→address mapping learned from battery lines.
        let (obs, _) = try parsedFixture()
        XCTAssertFalse(obs.aacpReports.contains { $0.level == 100 }, "AACP report of the other set leaked in")
        XCTAssertFalse(obs.budStates.contains { $0.secondaryState == "in case" }, "Bud state of the other set leaked in")
        XCTAssertFalse(obs.batteryReadings.contains { $0.component == .left && $0.percent == 100 })
        XCTAssertFalse(obs.batteryReadings.contains { $0.percent == 77 }, "Unattributable line must not count")
        XCTAssertEqual(obs.deviceIdentifiers, ["00000000-0000-0000-0000-000000000001"])
    }

    func testKnownIdentifiersFilterShortWindowsWithoutBatteryLines() {
        // A 1-minute window may contain an AACP report but no battery line to learn the mapping from.
        let parser = UnifiedLogParser(deviceAddress: "AA:BB:CC:DD:EE:01",
                                      knownDeviceIdentifiers: ["00000000-0000-0000-0000-000000000001"])
        let other = parser.parse(message: "Update with AACP battery info[00000000-0000-0000-0000-000000000099]: id-4(Left) level-100 state-1(Charging) status-1(Good)", at: Date())
        XCTAssertTrue(other.aacpReports.isEmpty)
        let ours = parser.parse(message: "Update with AACP battery info[00000000-0000-0000-0000-000000000001]: id-4(Left) level-0 state-4(Disconnected) status-1(Good)", at: Date())
        XCTAssertEqual(ours.aacpReports.count, 1)
    }

    func testDeviceLastSeenTimestampIsParsedAsUTC() throws {
        let (obs, _) = try parsedFixture()
        let left = try XCTUnwrap(obs.batteryReadings.first { $0.component == .left })
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let parts = utc.dateComponents([.hour, .minute, .second], from: try XCTUnwrap(left.deviceLastSeen))
        XCTAssertEqual(parts.hour, 9)
        XCTAssertEqual(parts.minute, 59)
        XCTAssertEqual(parts.second, 58)
    }

    func testAACPReportsAndBudStates() throws {
        let (obs, _) = try parsedFixture()
        XCTAssertEqual(obs.aacpReports.count, 2)
        let left = try XCTUnwrap(obs.aacpReports.first { $0.component == .left })
        XCTAssertEqual(left.state, .disconnected)
        XCTAssertEqual(left.level, 0)
        XCTAssertEqual(left.rawStatus, "Good")
        XCTAssertEqual(obs.aacpReports.first { $0.component == .right }?.state, .discharging)

        let bud = try XCTUnwrap(obs.budStates.first)
        XCTAssertEqual(bud.primaryState, "in case")
        XCTAssertEqual(bud.secondaryState, "unknown")
    }

    func testPairingDisconnectFirmwareAndUnpublishEvents() throws {
        let (obs, _) = try parsedFixture()
        let pairing = try XCTUnwrap(obs.connectionEvents.first { $0.kind == .magicPairing })
        XCTAssertEqual(pairing.code, 2)
        XCTAssertEqual(pairing.detail, "KEY_NOT_FOUND")
        XCTAssertTrue(pairing.isError)

        XCTAssertEqual(obs.connectionEvents.first { $0.kind == .aclDisconnect }?.code, 10719)
        // Two identical firmware lines collapse into one observation.
        XCTAssertEqual(obs.firmware.map(\.version), ["9B47"])
        XCTAssertEqual(obs.productName, "AirPods 4 (ANC)")
        XCTAssertEqual(obs.unpublishEvents.map(\.component), [.left])
    }

    func testMalformedLinesAreSkippedNotGuessed() throws {
        let (_, skipped) = try parsedFixture()
        XCTAssertEqual(skipped, 2) // one non-JSON line, one line without eventMessage
    }

    func testUnknownMessageFormatProducesNoObservations() {
        let obs = UnifiedLogParser().parse(message: "Batt L 'eighty percent' (format changed)", at: Date())
        XCTAssertTrue(obs.isEmpty)
    }

    func testMergeDeduplicatesAndKeepsOrder() throws {
        let (first, _) = try parsedFixture()
        var merged = first
        merged.merge(first)
        XCTAssertEqual(merged.batteryReadings.count, first.batteryReadings.count)
        XCTAssertEqual(merged.batteryReadings.map(\.observedAt), merged.batteryReadings.map(\.observedAt).sorted())
    }
}

final class SystemProfilerParserTests: XCTestCase {
    private func devices() throws -> [ProfiledDevice] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "mock_system_profiler.json", withExtension: nil, subdirectory: "Fixtures"))
        return try SystemProfilerParser.parse(Data(contentsOf: url))
    }

    func testIdentifiesAirPodsWithPerBudSerials() throws {
        let all = try devices()
        XCTAssertEqual(all.count, 3)
        let airPods = try XCTUnwrap(all.first(where: \.looksLikeAirPods))
        XCTAssertEqual(airPods.name, "Test AirPods")
        XCTAssertTrue(airPods.isConnected)
        XCTAssertEqual(airPods.productIDValue, 0x201B)
        XCTAssertEqual(airPods.serialNumberLeft, "MOCKSERIALLEFT00")
        XCTAssertEqual(airPods.serialNumberRight, "MOCKSERIALRIGHT0")
        XCTAssertEqual(airPods.firmwareVersion, "9B47")
        XCTAssertEqual(airPods.rssi, -44)
    }

    func testMissingLeftBatteryStaysNil() throws {
        let airPods = try XCTUnwrap(try devices().first(where: \.looksLikeAirPods))
        XCTAssertNil(airPods.batteryLeft, "A missing value must stay missing, never be invented")
        XCTAssertEqual(airPods.batteryRight, 87)
        XCTAssertEqual(airPods.batteryCase, 100)
    }

    func testNonAirPodsDevicesAreNotMistakenForAirPods() throws {
        let others = try devices().filter { !$0.looksLikeAirPods }
        XCTAssertEqual(Set(others.map(\.name)), ["Test Phone", "Test Keyboard"])
        XCTAssertTrue(others.allSatisfy { !$0.isConnected })
    }

    func testPercentParsing() {
        XCTAssertEqual(SystemProfilerParser.percent("100%"), 100)
        XCTAssertEqual(SystemProfilerParser.percent(" 1% "), 1)
        XCTAssertNil(SystemProfilerParser.percent("101%"))
        XCTAssertNil(SystemProfilerParser.percent("abc"))
        XCTAssertNil(SystemProfilerParser.percent("50"))
        XCTAssertNil(SystemProfilerParser.percent(nil))
    }

    func testInvalidJSONThrows() {
        XCTAssertThrowsError(try SystemProfilerParser.parse(Data("not json".utf8)))
        XCTAssertThrowsError(try SystemProfilerParser.parse(Data("{\"other\": 1}".utf8)))
    }
}

final class PowerSourceParserTests: XCTestCase {
    func testMapsAccessoryPartsAndIgnoresOtherSources() {
        let now = Date()
        let descriptions: [[String: Any]] = [
            ["Type": "Accessory Source", "Vendor ID": 76, "Part Identifier": "Right", "Current Capacity": 100, "Is Charging": true],
            ["Type": "Accessory Source", "Vendor ID": 76, "Part Identifier": "Case", "Current Capacity": 99, "Is Charging": 0],
            ["Type": "InternalBattery", "Current Capacity": 80],                                                    // Mac battery
            ["Type": "Accessory Source", "Vendor ID": 1234, "Part Identifier": "Left", "Current Capacity": 50],    // not Apple
            ["Type": "Accessory Source", "Vendor ID": 76, "Part Identifier": "Left", "Current Capacity": 140],     // invalid value
        ]
        let readings = PowerSourceParser.readings(from: descriptions, observedAt: now)
        XCTAssertEqual(readings.map(\.component), [.right, .chargingCase])
        XCTAssertEqual(readings.first?.isCharging, true)
        XCTAssertEqual(readings.last?.isCharging, false)
        XCTAssertTrue(readings.allSatisfy { $0.origin == .accessoryPowerSources && $0.sources == nil })
    }
}

/// Two AirPods sets publish power sources at the same time (observed in practice).
final class PowerSourceSelectionTests: XCTestCase {
    private func part(_ part: String, _ capacity: Int, id: String, group: String, name: String) -> [String: Any] {
        ["Type": "Accessory Source", "Vendor ID": 76, "Part Identifier": part, "Current Capacity": capacity,
         "Is Charging": true, "Accessory Identifier": id, "Group Identifier": group, "Name": name]
    }

    private var twoSets: [PowerSourceEntry] {
        PowerSourceParser.entries(from: [
            part("Left", 1, id: "00000000-0000-0000-0000-000000000001", group: "G1", name: "Test AirPods"),
            part("Right", 100, id: "00000000-0000-0000-0000-000000000001", group: "G1", name: "Test AirPods"),
            part("Case", 100, id: "00000000-0000-0000-0000-000000000001", group: "G1", name: "Test AirPods Case"),
            part("Left", 80, id: "00000000-0000-0000-0000-000000000099", group: "G2", name: "Other AirPods Pro"),
            part("Right", 81, id: "00000000-0000-0000-0000-000000000099", group: "G2", name: "Other AirPods Pro"),
        ], observedAt: Date())
    }

    func testSelectsSetByLearnedIdentifier() {
        let readings = PowerSourceParser.select(twoSets, deviceName: nil, deviceIdentifiers: ["00000000-0000-0000-0000-000000000001"])
        XCTAssertEqual(readings.map(\.percent), [1, 100, 100])
    }

    func testSelectsSetByNameWhenIdentifierUnknown() {
        let readings = PowerSourceParser.select(twoSets, deviceName: "Other AirPods Pro", deviceIdentifiers: [])
        XCTAssertEqual(readings.map(\.percent), [80, 81])
    }

    func testAmbiguousSetsReturnNothingRatherThanGuessing() {
        XCTAssertTrue(PowerSourceParser.select(twoSets, deviceName: nil, deviceIdentifiers: []).isEmpty)
        XCTAssertTrue(PowerSourceParser.select(twoSets, deviceName: "Unknown name", deviceIdentifiers: []).isEmpty)
    }

    func testSingleSetWithoutAnyHintIsUsed() {
        let one = twoSets.filter { $0.groupIdentifier == "G1" }
        XCTAssertEqual(PowerSourceParser.select(one, deviceName: nil, deviceIdentifiers: []).count, 3)
    }
}

/// Choosing which AirPods set is diagnosed.
final class TargetSelectionTests: XCTestCase {
    private let ours = ProfiledDevice(name: "Test AirPods", address: "AA:BB:CC:DD:EE:01", isConnected: false,
                                      vendorID: "0x004C", serialNumberLeft: "L1", serialNumberRight: "R1")
    private let other = ProfiledDevice(name: "Other AirPods Pro", address: "AA:BB:CC:DD:EE:99", isConnected: true,
                                       vendorID: "0x004C", serialNumberLeft: "L2", serialNumberRight: "R2")

    func testChosenSetStaysEvenWhenAnotherSetConnects() {
        let snapshot = InspectionSnapshot(capturedAt: Date(), profiledDevices: [ours, other], targetAddress: "aa:bb:cc:dd:ee:01")
        XCTAssertEqual(snapshot.primaryAirPods?.name, "Test AirPods")
    }

    func testDefaultPrefersConnectedSet() {
        let snapshot = InspectionSnapshot(capturedAt: Date(), profiledDevices: [ours, other])
        XCTAssertEqual(snapshot.primaryAirPods?.name, "Other AirPods Pro")
    }

    func testForgottenTargetMeansNotPairedInsteadOfSwitchingSets() {
        let snapshot = InspectionSnapshot(capturedAt: Date(), profiledDevices: [other], targetAddress: "AA:BB:CC:DD:EE:01")
        XCTAssertNil(snapshot.primaryAirPods, "Must not silently fall back to another set")
    }
}

/// Charging cases connected by cable (synthetic MOCK system_profiler output).
final class USBCaseTests: XCTestCase {
    // macOS 15+ (SPUSBHostDataType) key names, nested like the real output.
    private let hostJSON = #"""
    {"SPUSBHostDataType":[{"_name":"USB 3.1 Bus","_items":[{"_name":"USB2.1 Hub","_items":[
      {"_name":"MagSafe Charging Case (USB-C)","USBDeviceKeyVendorID":"0x05ac","USBDeviceKeyProductID":"0x139e","USBDeviceKeySerialNumber":"MOCKSETPRO"},
      {"_name":"Keyboard","USBDeviceKeyVendorID":"0x05ac","USBDeviceKeySerialNumber":"MOCKKEYBOARD"},
      {"_name":"Charging Case Clone","USBDeviceKeyVendorID":"0x1234","USBDeviceKeySerialNumber":"MOCKCLONE"}]}]}]}
    """#
    // Older macOS (SPUSBDataType) key names.
    private let legacyJSON = #"""
    {"SPUSBDataType":[{"_name":"USB31Bus","_items":[{"_name":"Wireless Charging Case","vendor_id":"apple_vendor_id (0x05ac)","product_id":"0x13a0","serial_num":"MOCKSET4"}]}]}
    """#

    func testFindsOnlyAppleChargingCases() throws {
        let cases = try USBParser.chargingCases(from: Data(hostJSON.utf8))
        XCTAssertEqual(cases.map(\.serialNumber), ["MOCKSETPRO"])
        XCTAssertEqual(cases.first?.productID, "0x139e")
    }

    func testLegacyKeyNamesAreSupported() throws {
        XCTAssertEqual(try USBParser.chargingCases(from: Data(legacyJSON.utf8)).map(\.serialNumber), ["MOCKSET4"])
    }

    func testCableConnectedSetIsMatchedBySerialAndPreferred() {
        let set4 = ProfiledDevice(name: "Test AirPods", address: "AA:BB:CC:DD:EE:01", isConnected: true,
                                  vendorID: "0x004C", serialNumber: "MOCKSET4", serialNumberLeft: "L1")
        let pro = ProfiledDevice(name: "Other AirPods Pro", address: "AA:BB:CC:DD:EE:99", isConnected: false,
                                 vendorID: "0x004C", serialNumber: "MOCKSETPRO", serialNumberLeft: "L2")
        let usb = [USBChargingCase(name: "MagSafe Charging Case (USB-C)", productID: "0x139e", serialNumber: "mocksetpro")]
        let snapshot = InspectionSnapshot(capturedAt: Date(), profiledDevices: [set4, pro], usbCases: usb)
        XCTAssertTrue(snapshot.isConnectedByCable(pro))
        XCTAssertFalse(snapshot.isConnectedByCable(set4))
        // Cable beats Bluetooth when nothing was chosen.
        XCTAssertEqual(snapshot.primaryAirPods?.name, "Other AirPods Pro")
        // An explicit choice beats both.
        var chosen = snapshot
        chosen.targetAddress = "AA:BB:CC:DD:EE:01"
        XCTAssertEqual(chosen.primaryAirPods?.name, "Test AirPods")
    }

    func testDeviceWithoutSerialIsNeverMatched() {
        let noSerial = ProfiledDevice(name: "X", address: "AA:BB:CC:DD:EE:02", isConnected: false, vendorID: "0x004C", serialNumberLeft: "L")
        let snapshot = InspectionSnapshot(capturedAt: Date(), profiledDevices: [noSerial],
                                          usbCases: [USBChargingCase(name: "Case", productID: nil, serialNumber: "")])
        XCTAssertFalse(snapshot.isConnectedByCable(noSerial))
    }
}

final class ModelCatalogTests: XCTestCase {
    func testAirPods4ANCPartsAreOneFamily() {
        let verdict = ModelCatalog.check(DeclaredModels(left: "A3056", right: "a3055 ", chargingCase: "A3059"))
        XCTAssertEqual(verdict, .sameFamily("AirPods 4 (Active Noise Cancellation)"))
    }

    func testMixingAirPods4AndANCIsDetected() {
        guard case .mixedFamilies(let families) = ModelCatalog.check(DeclaredModels(left: "A3053", right: "A3055", chargingCase: "A3059")) else {
            return XCTFail("expected mixed families")
        }
        XCTAssertEqual(families.count, 2)
    }

    func testUnknownAndMissingModels() {
        XCTAssertEqual(ModelCatalog.check(DeclaredModels(left: "A9999")), .unknownModel(["A9999"]))
        XCTAssertEqual(ModelCatalog.check(DeclaredModels()), .notDeclared)
        // A case number entered as an earbud is not silently accepted.
        XCTAssertEqual(ModelCatalog.check(DeclaredModels(left: "A3059")), .unknownModel(["A3059"]))
    }

    func testReadingSourcesCodableRoundTrip() throws {
        let sources: ReadingSources = [.headsetAdvertisement, .aacp]
        let data = try JSONEncoder().encode(sources)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["HeadsetAdv","AACPInfo"]"#)
        XCTAssertEqual(try JSONDecoder().decode(ReadingSources.self, from: data), sources)
    }
}
