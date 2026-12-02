import DiagnosticsCore
import Foundation

// airpods-inspector-cli — read-only AirPods diagnostics from the terminal.

let usage = """
Usage: airpods-inspector-cli [options]

  --hours N          Hours of unified-log history to analyse (default 72)
  --device ADDRESS   Bluetooth address of the AirPods set to diagnose, if the Mac knows several
                     (default: the set whose case is on a cable, then a Bluetooth-connected set,
                     then the first one)
  --json PATH        Write the JSON report to PATH
  --html PATH        Write the HTML report to PATH
  --redact           Replace device names, Bluetooth addresses and serial numbers in exported files
  --models L,R,C     Model numbers printed on the left earbud, right earbud and case (e.g. A3056,A3055,A3059)
  --verbose          Print every evidence line for every finding
  --earbud-status S  Print only a machine-readable status for S (left or right) and exit:
                       exit 0 = earbud heard over Bluetooth in the window,
                       exit 3 = paired but not heard, exit 4 = AirPods not paired with this Mac
  -h, --help         Show this help

This tool is read-only: it never pairs, resets, disconnects or reconfigures anything.
(The separate scripts/clean-slate.sh guides you through resetting pairings, with confirmations.)
"""

struct Options {
    var hours = 72.0
    var jsonPath: String?
    var htmlPath: String?
    var redact = false
    var verbose = false
    var models = DeclaredModels()
    var earbudStatus: Component?
    var deviceAddress: String?
}

func parseOptions() -> Options {
    var options = Options()
    var arguments = Array(CommandLine.arguments.dropFirst())
    func value(for flag: String) -> String {
        guard !arguments.isEmpty else {
            FileHandle.standardError.write(Data("Missing value for \(flag)\n".utf8))
            exit(2)
        }
        return arguments.removeFirst()
    }
    while !arguments.isEmpty {
        let flag = arguments.removeFirst()
        switch flag {
        case "--hours":
            guard let hours = Double(value(for: flag)), hours > 0 else {
                FileHandle.standardError.write(Data("--hours needs a positive number\n".utf8))
                exit(2)
            }
            options.hours = hours
        case "--device": options.deviceAddress = value(for: flag).uppercased()
        case "--json": options.jsonPath = value(for: flag)
        case "--html": options.htmlPath = value(for: flag)
        case "--redact": options.redact = true
        case "--verbose": options.verbose = true
        case "--models":
            let parts = value(for: flag).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else {
                FileHandle.standardError.write(Data("--models expects three comma-separated values: LEFT,RIGHT,CASE\n".utf8))
                exit(2)
            }
            options.models = DeclaredModels(left: parts[0], right: parts[1], chargingCase: parts[2])
        case "--earbud-status":
            let name = value(for: flag)
            guard let component = Component(partIdentifier: name), component.isBud else {
                FileHandle.standardError.write(Data("--earbud-status expects left or right\n".utf8))
                exit(2)
            }
            options.earbudStatus = component
        case "-h", "--help":
            print(usage)
            exit(0)
        default:
            FileHandle.standardError.write(Data("Unknown option \(flag)\n\n\(usage)\n".utf8))
            exit(2)
        }
    }
    return options
}

let options = parseOptions()
// In status mode stdout carries only key=value lines, so progress goes to stderr.
let progress = "Collecting data (\(String(format: "%g", options.hours)) h of log history; this can take a minute)…\n"
if options.earbudStatus == nil { print(progress, terminator: "") } else { FileHandle.standardError.write(Data(progress.utf8)) }

let snapshot = await Inspector().inspect(logHistory: options.hours * 3600, preferredAddress: options.deviceAddress)
if snapshot.airPodsDevices.count > 1 {
    let list = snapshot.airPodsDevices.map { device -> String in
        var line = "\(device.address ?? "?")  \(device.name)"
        if device.isConnected { line += "  [Bluetooth connected]" }
        if snapshot.isConnectedByCable(device) { line += "  [case on cable]" }
        if device.address?.uppercased() == snapshot.targetAddress { line += "  ← inspected" }
        return line
    }
    FileHandle.standardError.write(Data("This Mac knows \(snapshot.airPodsDevices.count) AirPods sets (choose with --device):\n  \(list.joined(separator: "\n  "))\n".utf8))
}
let context = DiagnosticContext(snapshot: snapshot, declaredModels: options.models)

// MARK: Machine-readable earbud status (used by scripts/clean-slate.sh)

if let bud = options.earbudStatus {
    let iso = ISO8601DateFormatter()
    let status = EarbudStatus(component: bud, context: context)
    print("paired=\(status.paired ? "yes" : "no")")
    print("connected=\(status.connected ? "yes" : "no")")
    print("radio=\(status.radio.rawValue)")
    print("last_radio_contact=\(status.lastRadioContact.map { iso.string(from: $0) } ?? "none")")
    print("latest_reading=\(status.latestReading.map { "\($0.percent)%\($0.isCharging == true ? " charging" : "") via \($0.sources?.summary ?? $0.origin.displayName) at \(iso.string(from: $0.observedAt))" } ?? "none")")
    print("aacp_state=\(status.aacpState ?? "none")")
    exit(!status.paired ? 4 : (status.radio == .heard ? 0 : 3))
}

let result = DiagnosticEngine().run(context)

// MARK: Console summary

print("\nDATA SOURCES")
for status in snapshot.sourceStatuses {
    print("  [\(status.available ? "ok" : "--")] \(status.kind.displayName) (\(status.kind.reliability.displayName)): \(status.detail)")
}

if let device = snapshot.primaryAirPods {
    print("\nDEVICE")
    print("  \(options.redact ? "[redacted]" : device.name) · \(snapshot.log.productName ?? device.productID ?? "?") · \(device.isConnected ? "connected" : "not connected") · firmware \(device.firmwareVersion ?? "n/a")")
}

print("\nCURRENT BATTERY (percentage only, not battery health)")
for component in Component.allCases {
    let current = context.currentBattery(for: component).map { "\($0.percent)% (\($0.source.displayName))" } ?? "not reported"
    let last = context.readings(for: component).last.map { " · last log reading \($0.percent)% via \($0.sources?.summary ?? "-")" } ?? ""
    print("  \(component.displayName.padding(toLength: 14, withPad: " ", startingAt: 0)) \(current)\(last)")
}

print("\nOVERALL: \(result.overall.displayName)\n")
for finding in result.findings {
    print("■ [\(finding.classification.displayName)] \(finding.title)  (confidence: \(finding.confidence.displayName))")
    let evidence = options.verbose ? finding.evidence : Array(finding.evidence.prefix(2))
    for item in evidence {
        print("    · \(item.statement)")
    }
    if options.verbose {
        print("    why: \(finding.rationale)")
        for step in finding.nextSteps { print("    next: \(step)") }
    }
}

// MARK: Export

let report = ReportBuilder.build(snapshot: snapshot, result: result, declaredModels: options.models, monitoringSamples: [])
let redactor = options.redact ? Redactor(snapshot: snapshot) : nil
do {
    if let path = options.jsonPath {
        try ReportExporter.json(report, redactor: redactor).write(to: URL(fileURLWithPath: path))
        print("\nJSON report written to \(path)")
    }
    if let path = options.htmlPath {
        try ReportExporter.html(report, redactor: redactor).write(toFile: path, atomically: true, encoding: .utf8)
        print("HTML report written to \(path)")
    }
} catch {
    FileHandle.standardError.write(Data("Export failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}
