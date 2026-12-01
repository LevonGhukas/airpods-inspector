import Foundation

/// Parses `log show --style ndjson` output into structured observations.
///
/// RELIABILITY: the *message texts* matched here are undocumented internal log strings of
/// `bluetoothd` and `audioaccessoryd`. They were observed on macOS 26.5 and may change in any
/// macOS update. When a pattern stops matching, the parser returns fewer observations — it never
/// guesses values. See docs/API_LIMITATIONS.md.
public struct UnifiedLogParser {
    /// If set, events that mention a *different* Bluetooth address are ignored.
    /// Events that mention no address at all are kept.
    public var deviceAddress: String?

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

    public init(deviceAddress: String? = nil) {
        self.deviceAddress = deviceAddress?.uppercased()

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
        budStateRegex = regex(#"primary bud state = ([^,]+), secondary bud state = ([A-Za-z ]+)"#)
        magicPairingRegex = regex(#"Magic pairing completed with device ([0-9A-Fa-f:]{17}) status:(\d+), (\w+)"#)
        aclRegex = regex(#"ACL disconnected: ([0-9A-Fa-f:]{17}), result (-?\d+), reason (\d+)"#)
        firmwareRegex = regex(#"Airpods fw version is ([^,\s]+)"#)
        productNameRegex = regex(#"PrNm ([^,]+), VID"#)
        unpublishRegex = regex(#"Power source unpublish for battery: (\w+)"#)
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

        for lineSlice in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            guard let event = try? decoder.decode(RawEvent.self, from: Data(lineSlice)),
                  let message = event.eventMessage,
                  let timestamp = eventTimestampFormatter.date(from: event.timestamp)
            else {
                skipped += 1
                continue
            }
            parse(message: message, at: timestamp, into: &observations, seenBatteryKeys: &seenBatteryKeys)
        }
        return (observations, skipped)
    }

    /// Parses one log message. Exposed for unit tests.
    public func parse(message: String, at timestamp: Date) -> LogObservations {
        var observations = LogObservations()
        var seen = Set<String>()
        parse(message: message, at: timestamp, into: &observations, seenBatteryKeys: &seen)
        return observations
    }

    private func parse(
        message: String, at timestamp: Date, into obs: inout LogObservations, seenBatteryKeys: inout Set<String>
    ) {
        let ns = message as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String {
            ns.substring(with: match.range(at: index))
        }

        // Battery lines (several per message).
        if message.contains("Batt ") {
            let messageAddress = addressInBatteryRegex.firstMatch(in: message, range: fullRange).map { group($0, 1) }
            if isForTargetDevice(messageAddress) {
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

        if message.contains("AACP battery info") {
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

        if let match = budStateRegex.firstMatch(in: message, range: fullRange) {
            obs.budStates.append(BudStateObservation(
                primaryState: group(match, 1).trimmingCharacters(in: .whitespaces),
                secondaryState: group(match, 2).trimmingCharacters(in: .whitespaces),
                observedAt: timestamp
            ))
        }

        if let match = magicPairingRegex.firstMatch(in: message, range: fullRange),
           isForTargetDevice(group(match, 1)), let code = Int(group(match, 2)) {
            obs.connectionEvents.append(ConnectionEvent(
                kind: .magicPairing, code: code, detail: group(match, 3), observedAt: timestamp))
        }

        if let match = aclRegex.firstMatch(in: message, range: fullRange),
           isForTargetDevice(group(match, 1)), let reason = Int(group(match, 3)) {
            obs.connectionEvents.append(ConnectionEvent(
                kind: .aclDisconnect, code: reason, detail: "result \(group(match, 2))", observedAt: timestamp))
        }

        if let match = firmwareRegex.firstMatch(in: message, range: fullRange) {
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

    private func isForTargetDevice(_ address: String?) -> Bool {
        guard let deviceAddress, let address else { return true }
        return address.uppercased() == deviceAddress
    }
}
