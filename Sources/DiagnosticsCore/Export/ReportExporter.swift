import Foundation

/// Produces JSON and self-contained HTML from a `DiagnosticReport`.
/// PDF is produced by the app from this HTML (WebKit), so all formats show identical content.
public enum ReportExporter {
    public static func json(_ report: DiagnosticReport, redactor: Redactor? = nil) throws -> Data {
        var report = report
        report.redacted = redactor != nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(report)
        guard let redactor else { return data }
        return Data(redactor.redact(String(decoding: data, as: UTF8.self)).utf8)
    }

    public static func html(_ report: DiagnosticReport, redactor: Redactor? = nil) -> String {
        var report = report
        report.redacted = redactor != nil
        let page = HTMLReportRenderer(report: report).render()
        return redactor?.redact(page) ?? page
    }
}

/// Renders the report as one HTML document with inline CSS and an inline SVG timeline.
struct HTMLReportRenderer {
    let report: DiagnosticReport

    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        return formatter
    }()

    func render() -> String {
        """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(e(AppInfo.name)) report — \(e(date(report.generatedAt)))</title>
        <style>\(Self.css)</style></head>
        <body><main>
        <header>
          <p class="eyebrow">\(e(AppInfo.name)) \(e(report.toolVersion)) · \(e(date(report.generatedAt))) · \(e(report.macOSVersion))\(report.redacted ? " · identifiers redacted" : "")</p>
          <h1>AirPods diagnostic report</h1>
          <p class="notice">\(e(report.notice))</p>
          <div class="overall \(cls(report.overall))"><span>Overall assessment</span><strong>\(e(report.overall.displayName))</strong></div>
        </header>
        \(deviceSection())
        \(findingsSection())
        \(timelineSection())
        \(eventsSection())
        \(sourcesSection())
        <section><h2>Limitations</h2><ul>\(report.limitations.map { "<li>\(e($0))</li>" }.joined())</ul></section>
        <footer>Generated read-only. No pairing, reset, firmware or configuration change was performed.</footer>
        </main></body></html>
        """
    }

    // MARK: Sections

    private func deviceSection() -> String {
        guard let device = report.device else {
            return "<section><h2>Device</h2><p>No AirPods device was found in system_profiler.</p></section>"
        }
        let rows: [(String, String?)] = [
            ("Name", device.name),
            ("Product", report.productName.map { "\($0) (\(device.productID ?? "?"))" } ?? device.productID),
            ("Connected", device.isConnected ? "Yes" : "No"),
            ("Bluetooth address", device.address),
            ("Firmware (set / case)", "\(device.firmwareVersion ?? "n/a") / \(device.caseFirmwareVersion ?? "n/a")"),
            ("Serial (set / left / right)", "\(device.serialNumber ?? "n/a") / \(device.serialNumberLeft ?? "n/a") / \(device.serialNumberRight ?? "n/a")"),
            ("Battery now (L / R / case)", "\(pct(device.batteryLeft)) / \(pct(device.batteryRight)) / \(pct(device.batteryCase))"),
            ("Declared models (L / R / case)", report.declaredModels.isEmpty ? "not entered" : "\(report.declaredModels.left) / \(report.declaredModels.right) / \(report.declaredModels.chargingCase)"),
            ("Log window", "\(report.logWindowFrom.map(date) ?? "?") → \(report.logWindowTo.map(date) ?? "?")"),
        ]
        let body = rows.map { "<tr><th>\(e($0.0))</th><td>\(e($0.1 ?? "n/a"))</td></tr>" }.joined()
        return "<section><h2>Device</h2><table class=\"kv\">\(body)</table></section>"
    }

    private func findingsSection() -> String {
        let items = report.findings.map { finding -> String in
            let evidence = finding.evidence.map { item in
                "<tr><td class=\"mono\">\(e(item.observedAt.map(date) ?? "—"))</td><td>\(e(item.source.displayName))<br><small>\(e(item.source.reliability.displayName))</small></td><td>\(e(item.statement))</td></tr>"
            }.joined()
            let explanations = finding.possibleExplanations.isEmpty ? "" :
                "<h4>Possible explanations</h4><ul>\(finding.possibleExplanations.map { "<li>\(e($0))</li>" }.joined())</ul>"
            let next = finding.nextSteps.isEmpty ? "" :
                "<h4>Next test / step</h4><ul>\(finding.nextSteps.map { "<li>\(e($0))</li>" }.joined())</ul>"
            return """
            <article class="finding \(cls(finding.classification))">
              <div class="finding-head"><span class="badge">\(e(finding.classification.displayName))</span>
              <span class="conf">Confidence: \(e(finding.confidence.displayName))</span>
              \(finding.component.map { "<span class=\"comp\">\(e($0.displayName))</span>" } ?? "")</div>
              <h3>\(e(finding.title))</h3>
              <p>\(e(finding.rationale))</p>
              <h4>Evidence</h4>
              <table class="evidence"><thead><tr><th>Observed</th><th>Source</th><th>Observation</th></tr></thead><tbody>\(evidence)</tbody></table>
              \(explanations)\(next)
              <p class="rule">Rule: <code>\(e(finding.ruleID))</code></p>
            </article>
            """
        }.joined()
        return "<section><h2>Findings (\(report.findings.count))</h2>\(items)</section>"
    }

    private func timelineSection() -> String {
        let rows = report.batteryTimeline.map { r in
            "<tr><td class=\"mono\">\(e(date(r.observedAt)))</td><td>\(e(r.component.displayName))</td><td class=\"num\">\(r.percent)%</td><td>\(r.isCharging.map { $0 ? "charging" : "not charging" } ?? "—")</td><td>\(e(r.sources?.summary ?? "—"))</td><td>\(e(r.origin.displayName))</td></tr>"
        }.joined()
        return """
        <section><h2>Battery timeline</h2>
        <p class="muted">Filled points: value carried over the earbuds' own radio path (HeadsetAdv/AACP). Hollow points: value relayed only by the case (CaseAdv). Gaps mean the Mac received no data.</p>
        \(TimelineSVG(readings: report.batteryTimeline).render())
        <details><summary>All \(report.batteryTimeline.count) readings (runs of identical values collapsed to first/last)</summary>
        <table class="data"><thead><tr><th>Observed</th><th>Component</th><th>Value</th><th>Charging</th><th>Path</th><th>Source</th></tr></thead><tbody>\(rows)</tbody></table></details>
        </section>
        """
    }

    private func eventsSection() -> String {
        let connection = report.connectionEvents.map {
            "<tr><td class=\"mono\">\(e(date($0.observedAt)))</td><td>\(e($0.kind.rawValue))</td><td class=\"num\">\($0.code)</td><td>\(e($0.detail))</td></tr>"
        }.joined()
        let aacp = report.aacpReports.map {
            "<tr><td class=\"mono\">\(e(date($0.observedAt)))</td><td>\(e($0.component.displayName))</td><td class=\"num\">\($0.level)</td><td>\(e($0.rawState))</td><td>\(e($0.rawStatus))</td></tr>"
        }.joined()
        let firmware = report.firmware.map { "<tr><td class=\"mono\">\(e(date($0.observedAt)))</td><td>\(e($0.version))</td></tr>" }.joined()
        return """
        <section><h2>Events</h2>
        <details><summary>AACP reports from the primary earbud (\(report.aacpReports.count) changes)</summary>
        <table class="data"><thead><tr><th>Observed</th><th>Component</th><th>Level</th><th>State</th><th>Status field</th></tr></thead><tbody>\(aacp)</tbody></table></details>
        <details><summary>Pairing and link events (\(report.connectionEvents.count))</summary>
        <table class="data"><thead><tr><th>Observed</th><th>Kind</th><th>Code</th><th>Detail</th></tr></thead><tbody>\(connection)</tbody></table></details>
        <details><summary>Firmware strings (\(report.firmware.count) changes)</summary>
        <table class="data"><thead><tr><th>Observed</th><th>Version</th></tr></thead><tbody>\(firmware)</tbody></table></details>
        </section>
        """
    }

    private func sourcesSection() -> String {
        let rows = report.sources.map {
            "<tr><td>\(e($0.kind.displayName))</td><td>\(e($0.kind.reliability.displayName))</td><td>\($0.available ? "available" : "unavailable")</td><td>\(e($0.detail))</td></tr>"
        }.joined()
        return "<section><h2>Data sources</h2><table class=\"data\"><thead><tr><th>Source</th><th>Reliability</th><th>Status</th><th>Detail</th></tr></thead><tbody>\(rows)</tbody></table></section>"
    }

    // MARK: Helpers

    private func e(_ text: String) -> String { HTML.escape(text) }
    private func date(_ value: Date) -> String { dateFormatter.string(from: value) }
    private func pct(_ value: Int?) -> String { value.map { "\($0)%" } ?? "not reported" }
    private func cls(_ c: Classification) -> String { "c-\(c.rawValue)" }

    static let css = """
    :root{--bg:#fbfbfa;--fg:#1d1d1f;--muted:#6e6e73;--line:#e3e3e0;--card:#fff;
    --ok:#1f7a3d;--warn:#a15c00;--hw:#b3261e;--sw:#6b3fa0;--na:#55606e;color-scheme:light dark}
    @media (prefers-color-scheme:dark){:root{--bg:#161617;--fg:#ececec;--muted:#9a9aa0;--line:#2e2e31;--card:#1e1e20;
    --ok:#5cc47e;--warn:#e6a23c;--hw:#f2786c;--sw:#b394e0;--na:#9aa5b3}}
    *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:15px/1.5 -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif}
    main{max-width:1000px;margin:0 auto;padding:40px 24px}h1{font-size:28px;margin:4px 0 8px}h2{font-size:19px;margin:40px 0 12px;border-bottom:1px solid var(--line);padding-bottom:6px}
    h3{font-size:16px;margin:8px 0}h4{font-size:13px;margin:14px 0 4px;color:var(--muted);text-transform:uppercase;letter-spacing:.04em}
    .eyebrow,.muted,small,.rule{color:var(--muted)}.eyebrow{font-size:13px;margin:0}.notice{max-width:70ch}
    .overall{display:inline-flex;gap:12px;align-items:baseline;border:1px solid var(--line);border-left:4px solid currentColor;padding:10px 16px;border-radius:8px;background:var(--card)}
    .overall span{color:var(--muted);font-size:13px}
    .c-healthy{color:var(--ok)}.c-warning{color:var(--warn)}.c-suspectedHardwareFailure{color:var(--hw)}.c-suspectedSoftwareOrPairingIssue{color:var(--sw)}.c-insufficientData{color:var(--na)}
    .finding{background:var(--card);border:1px solid var(--line);border-left:4px solid currentColor;border-radius:8px;padding:14px 18px;margin:12px 0}
    .finding>*:not(.finding-head){color:var(--fg)}.finding-head{display:flex;gap:12px;align-items:center;font-size:12px}
    .badge{font-weight:600;letter-spacing:.03em}.conf,.comp{color:var(--muted)}
    table{border-collapse:collapse;width:100%;font-size:13px}th,td{text-align:left;padding:5px 8px;border-bottom:1px solid var(--line);vertical-align:top}
    th{color:var(--muted);font-weight:500}.kv th{width:240px}.mono{font-family:ui-monospace,Menlo,monospace;white-space:nowrap}.num{text-align:right;font-variant-numeric:tabular-nums}
    details{margin:10px 0}summary{cursor:pointer;color:var(--muted)}svg{width:100%;height:auto;background:var(--card);border:1px solid var(--line);border-radius:8px}
    footer{margin-top:48px;color:var(--muted);font-size:13px}
    @media print{details{display:block}details>summary{display:none}.finding{break-inside:avoid}}
    """
}

/// Minimal inline SVG line chart (no JavaScript, prints well).
struct TimelineSVG {
    let readings: [BatteryReading]

    func render() -> String {
        let width = 940.0, height = 260.0
        let left = 44.0, right = 16.0, top = 16.0, bottom = 32.0
        guard let start = readings.map(\.observedAt).min(), let end = readings.map(\.observedAt).max(), end > start else {
            return "<p class=\"muted\">Not enough readings to draw a timeline.</p>"
        }
        let span = end.timeIntervalSince(start)
        func x(_ d: Date) -> Double { left + (d.timeIntervalSince(start) / span) * (width - left - right) }
        func y(_ p: Int) -> Double { top + (1 - Double(p) / 100) * (height - top - bottom) }

        let colors: [Component: String] = [.left: "#2f6fde", .right: "#d9822b", .chargingCase: "#8a8f98"]
        var svg = "<svg viewBox=\"0 0 \(Int(width)) \(Int(height))\" role=\"img\" aria-label=\"Battery percentage over time\">"
        for p in stride(from: 0, through: 100, by: 25) {
            svg += "<line x1=\"\(left)\" x2=\"\(width - right)\" y1=\"\(y(p))\" y2=\"\(y(p))\" stroke=\"currentColor\" stroke-opacity=\"0.12\"/>"
            svg += "<text x=\"\(left - 6)\" y=\"\(y(p) + 4)\" font-size=\"11\" text-anchor=\"end\" fill=\"currentColor\" fill-opacity=\"0.6\">\(p)%</text>"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = span > 2 * 86_400 ? "MMM d" : "HH:mm"
        for i in 0...4 {
            let date = start.addingTimeInterval(span * Double(i) / 4)
            svg += "<text x=\"\(x(date))\" y=\"\(height - 10)\" font-size=\"11\" text-anchor=\"middle\" fill=\"currentColor\" fill-opacity=\"0.6\">\(formatter.string(from: date))</text>"
        }
        for component in Component.allCases {
            let points = readings.filter { $0.component == component }.sorted { $0.observedAt < $1.observedAt }
            guard !points.isEmpty, let color = colors[component] else { continue }
            let path = points.map { "\(String(format: "%.1f", x($0.observedAt))),\(String(format: "%.1f", y($0.percent)))" }.joined(separator: " ")
            svg += "<polyline points=\"\(path)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"1.5\" stroke-opacity=\"0.8\"/>"
            for point in points {
                let filled = point.provesBudRadioPath || point.sources == nil
                svg += "<circle cx=\"\(String(format: "%.1f", x(point.observedAt)))\" cy=\"\(String(format: "%.1f", y(point.percent)))\" r=\"2.6\" fill=\"\(filled ? color : "none")\" stroke=\"\(color)\" stroke-width=\"1.2\"/>"
            }
        }
        var legendX = left
        for component in Component.allCases {
            svg += "<circle cx=\"\(legendX + 6)\" cy=\"\(top + 2)\" r=\"4\" fill=\"\(colors[component]!)\"/>"
            svg += "<text x=\"\(legendX + 14)\" y=\"\(top + 6)\" font-size=\"12\" fill=\"currentColor\">\(component.displayName)</text>"
            legendX += 130
        }
        return svg + "</svg>"
    }
}

enum HTML {
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.append(character)
            }
        }
        return result
    }
}
