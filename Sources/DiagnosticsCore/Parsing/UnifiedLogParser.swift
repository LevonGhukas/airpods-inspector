import Foundation

/// Parses `log show --style ndjson` output into structured observations.
///
/// RELIABILITY: the *message texts* matched here are undocumented internal log strings of
/// `bluetoothd` and `audioaccessoryd`. They were observed on macOS 26.5 and may change in any
/// macOS update. When a pattern stops matching, the parser returns fewer observations — it never
/// guesses values. See docs/API_LIMITATIONS.md.
public struct UnifiedLogParser {
    /// If set, events that belong to a *different* device are ignored.
    ///
    /// Some messages carry the Bluetooth address, others only a device identifier (UUID), e.g. AACP
    /// reports `AACP battery info[UUID]`. Battery lines contain both, so the parser learns which
    /// identifier belongs to which address and filters every message type. Without this, a second
    /// AirPods set near the Mac would be mixed into the diagnosis (observed in practice).
    public var deviceAddress: String?
    /// Identifiers already known to belong to `deviceAddress` (from earlier windows).
    public var knownDeviceIdentifiers: Set<String>

    private let eventTimestampFormatter: DateFormatter
    private let lastSeenFormatter: DateFormatter
    private let decoder = JSONDecoder()

    private let batteryRegex: NSRegularExpression
    private let addressInBatteryRegex: NSRegularExpression
    private let aacpRegex: NSRegularExpression
    private let budStateRegex: NSRegularExpression
    private let magicPairingRegex: NSRegularExpression
    private let aclRegex: NSRegularExpression
    private let firmwareRegex: NSRegularExpression
    private let productNameRegex: NSRegularExpression
    private let unpublishRegex: NSRegularExpression
    private let identifierRegex: NSRegularExpression

    public init(deviceAddress: String? = nil, knownDeviceIdentifiers: Set<String> = []) {
        self.deviceAddress = deviceAddress?.uppercased()
        self.knownDeviceIdentifiers = Set(knownDeviceIdentifiers.map { $0.uppercased() })

        // ndjson timestamps look like "2026-12-01 16:23:23.523414+0400".
        eventTimestampFormatter = DateFormatter()
        eventTimestampFormatter.locale = Locale(identifier: "en_US_POSIX")
        eventTimestampFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"

        // `ls:` timestamps look like "2026-12-01-12:03:32.465" and carry no zone.
        // Comparing them with event timestamps on a machine outside UTC shows they are UTC.
        lastSeenFormatter = DateFormatter()
        lastSeenFormatter.locale = Locale(identifier: "en_US_POSIX")
        lastSeenFormatter.timeZone = TimeZone(identifier: "UTC")
        lastSeenFormatter.dateFormat = "yyyy-MM-dd-HH:mm:ss.SSS"

        func regex(_ pattern: String) -> NSRegularExpression {
            // Patterns are compile-time constants; a failure here is a programming error.
            // swiftlint:disable:next force_try
            try! NSRegularExpression(pattern: pattern)
        }
        batteryRegex = regex(#"Batt ([LRC]) '([+-])([0-9]+(?:\.[0-9]+)?)%'\[ls: ([0-9:.\-]+), sFL: 0x([0-9A-Fa-f]+)"#)
        addressInBatteryRegex = regex(#"Bt Addr '([0-9A-Fa-f:]{17})'"#)
        aacpRegex = regex(#"id-\d+\((Left|Right|Case)\) level-(\d+) state-\d+\((\w+)\) status-\d+\((\w+)\)"#)
        budStateRegex = regex(#"(?:from device ([0-9A-Fa-f:]{17}) )?primary bud state = ([^,]+), secondary bud state = ([A-Za-z ]+)"#)
        magicPairingRegex = regex(#"Magic pairing completed with device ([0-9A-Fa-f:]{17}) status:(\d+), (\w+)"#)
        aclRegex = regex(#"ACL disconnected: ([0-9A-Fa-f:]{17}), result (-?\d+), reason (\d+)"#)
        firmwareRegex = regex(#"Airpods fw version is ([^,\s]+)"#)
        productNameRegex = regex(#"PrNm ([^,]+), VID"#)
        unpublishRegex = regex(#"Power source unpublish for battery: (\w+)"#)
        identifierRegex = regex(#"(?:identifier: |AADevice id: |info\[|pairing record CBDevice )([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})"#)
    }

    /// Which device identifiers belong to the target, learned from the current window.
    struct DeviceFilter {
        var targetAddress: String?
        var identifierToAddress: [String: String] = [:]
        var targetIdentifiers: Set<String> = []

        func accepts(address: String?) -> Bool {
            guard let targetAddress, let address else { return true }
            return address.uppercased() == targetAddress
        }

        func accepts(identifier: String?) -> Bool {
            guard targetAddress != nil, let identifier = identifier?.uppercased() else { return true }
            if targetIdentifiers.contains(identifier) { return true }
            // Known to belong to another device, or unknown while ours is known: not ours.
            if identifierToAddress[identifier] != nil || !targetIdentifiers.isEmpty { return false }
            return true   // cannot tell yet; keep rather than lose data
        }
    }

    /// The subset of ndjson fields we need.
    private struct RawEvent: Decodable {
        let timestamp: String
        let eventMessage: String?
    }

    /// Parses a whole ndjson document (one JSON object per line). Malformed lines are skipped and counted.
    public func parse(ndjson data: Data) -> (observations: LogObservations, skippedLines: Int) {
        var observations = LogObservations()
        var skipped = 0
        var seenBatteryKeys = Set<String>()
        var events: [(Date, String)] = []

        for lineSlice in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            guard let event = try? decoder.decode(RawEvent.self, from: Data(lineSlice)),
                  let message = event.eventMessage,
                  let timestamp = eventTimestampFormatter.date(from: event.timestamp)
            else {
                skipped += 1
                continue
            }
            events.append((timestamp, message))
        }

        // Pass 1: learn identifier → address from battery lines, which contain both.
        var filter = DeviceFilter(targetAddress: deviceAddress, targetIdentifiers: knownDeviceIdentifiers)
        for (_, message) in events where message.contains("Bt Addr") {
            let range = NSRange(location: 0, length: (message as NSString).length)
            guard let idMatch = identifierRegex.firstMatch(in: message, range: range),
                  let addressMatch = addressInBatteryRegex.firstMatch(in: message, range: range) else { continue }
            let identifier = (message as NSString).substring(with: idMatch.range(at: 1)).uppercased()
            let address = (message as NSString).substring(with: addressMatch.range(at: 1)).uppercased()
            filter.identifierToAddress[identifier] = address
            if address == deviceAddress { filter.targetIdentifiers.insert(identifier) }
        }

        // Pass 2: parse with the filter.
        for (timestamp, message) in events {
            parse(message: message, at: timestamp, filter: filter, into: &observations, seenBatteryKeys: &seenBatteryKeys)
        }
        observations.deviceIdentifiers = filter.targetIdentifiers.sorted()
        return (observations, skipped)
    }

    /// Parses one log message. Exposed for unit tests.
    public func parse(message: String, at timestamp: Date) -> LogObservations {
        var observations = LogObservations()
        var seen = Set<String>()
        let filter = DeviceFilter(targetAddress: deviceAddress, targetIdentifiers: knownDeviceIdentifiers)
        parse(message: message, at: timestamp, filter: filter, into: &observations, seenBatteryKeys: &seen)
        return observations
    }

    private func parse(
        message: String, at timestamp: Date, filter: DeviceFilter,
        into obs: inout LogObservations, seenBatteryKeys: inout Set<String>
    ) {
        let ns = message as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String {
            ns.substring(with: match.range(at: index))
        }
        func optionalGroup(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
        let identifier = identifierRegex.firstMatch(in: message, range: fullRange).map { group($0, 1) }
        let identifierAccepted = filter.accepts(identifier: identifier)

        // Battery lines (several per message).
        if message.contains("Batt ") {
            let messageAddress = addressInBatteryRegex.firstMatch(in: message, range: fullRange).map { group($0, 1) }
            // With a target device, a line must be attributable (address or identifier) to count.
            let attributable = messageAddress != nil || identifier != nil || deviceAddress == nil
            if attributable && filter.accepts(address: messageAddress) && (messageAddress != nil || identifierAccepted) {
                for match in batteryRegex.matches(in: message, range: fullRange) {
                    guard let component = Component(logLetter: group(match, 1)),
                          let value = Double(group(match, 3)),
                          let flags = Int(group(match, 5), radix: 16)
                    else { continue }
                    let lastSeenText = group(match, 4)
                    // The same value is repeated in many messages; the device-side `ls` timestamp identifies it.
                    let key = "\(group(match, 1))|\(group(match, 2))\(group(match, 3))|\(lastSeenText)|\(flags)"
                    guard seenBatteryKeys.insert(key).inserted else { continue }
                    obs.batteryReadings.append(BatteryReading(
                        component: component,
                        percent: Int(value.rounded()),
                        isCharging: group(match, 2) == "+",
                        sources: ReadingSources(rawValue: flags),
                        observedAt: timestamp,
                        deviceLastSeen: lastSeenFormatter.date(from: lastSeenText),
                        origin: .unifiedLog
                    ))
                }
            }
        }

        if message.contains("AACP battery info"), identifierAccepted {
            for match in aacpRegex.matches(in: message, range: fullRange) {
                guard let component = Component(partIdentifier: group(match, 1)),
                      let level = Int(group(match, 2)) else { continue }
                let rawState = group(match, 3)
                obs.aacpReports.append(AACPComponentReport(
                    component: component,
                    level: level,
                    state: AACPComponentReport.State(rawValue: rawState.lowercased()) ?? .other,
                    rawState: rawState,
                    rawStatus: group(match, 4),
                    observedAt: timestamp
                ))
            }
        }

        if let match = budStateRegex.firstMatch(in: message, range: fullRange),
           filter.accepts(address: optionalGroup(match, 1)) {
            obs.budStates.append(BudStateObservation(
                primaryState: group(match, 2).trimmingCharacters(in: .whitespaces),
                secondaryState: group(match, 3).trimmingCharacters(in: .whitespaces),
                observedAt: timestamp
            ))
        }

        if let match = magicPairingRegex.firstMatch(in: message, range: fullRange),
           filter.accepts(address: group(match, 1)), let code = Int(group(match, 2)) {
            obs.connectionEvents.append(ConnectionEvent(
                kind: .magicPairing, code: code, detail: group(match, 3), observedAt: timestamp))
        }

        if let match = aclRegex.firstMatch(in: message, range: fullRange),
           filter.accepts(address: group(match, 1)), let reason = Int(group(match, 3)) {
            obs.connectionEvents.append(ConnectionEvent(
                kind: .aclDisconnect, code: reason, detail: "result \(group(match, 2))", observedAt: timestamp))
        }

        if let match = firmwareRegex.firstMatch(in: message, range: fullRange), identifierAccepted {
            let version = group(match, 1)
            // Only keep a new entry when the value changes, to avoid thousands of identical rows.
            if obs.firmware.last?.version != version {
                obs.firmware.append(FirmwareObservation(version: version, observedAt: timestamp, origin: .unifiedLog))
            }
            if let nameMatch = productNameRegex.firstMatch(in: message, range: fullRange) {
                obs.productName = group(nameMatch, 1)
            }
        }

        if let match = unpublishRegex.firstMatch(in: message, range: fullRange),
           let component = Component(partIdentifier: group(match, 1)) {
            obs.unpublishEvents.append(UnpublishEvent(component: component, observedAt: timestamp))
        }
    }

}
