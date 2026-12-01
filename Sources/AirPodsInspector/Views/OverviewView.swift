import DiagnosticsCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @Binding var section: SidebarSection?

    var body: some View {
        if let result = model.result, let context = model.context {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let error = model.lastError { ErrorBanner(message: error) }
                    overallBanner(result)
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Component.allCases) { component in
                            ComponentCard(component: component, context: context, result: result,
                                          declaredModels: model.declaredModels)
                        }
                    }
                    keyFindings(result)
                }
                .padding(24)
            }
        } else {
            LoadingPlaceholder()
        }
    }

    private func overallBanner(_ result: DiagnosticResult) -> some View {
        let overall = result.overall
        let realAnomalies = result.anomalies.filter { $0.classification != .insufficientData }
        return HStack(spacing: 16) {
            Image(systemName: overall.symbol)
                .font(.system(size: 34))
                .foregroundStyle(overall.color)
            VStack(alignment: .leading, spacing: 4) {
                Text("Overall assessment").font(.caption).foregroundStyle(.secondary)
                Text(overall.displayName).font(.title2.weight(.semibold))
                Text(subtitle(realAnomalies: realAnomalies.count))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let name = model.productName {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(name).font(.headline)
                    Text(model.snapshot?.primaryAirPods?.isConnected == true ? "Connected" : "Not connected")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .background(overall.color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(overall.color.opacity(0.25)))
    }

    private func subtitle(realAnomalies: Int) -> String {
        let window = model.snapshot?.log.queriedFrom.map { "since \($0.shortStamp)" } ?? ""
        let base = realAnomalies == 0 ? "No anomalies detected" : "\(realAnomalies) anomal\(realAnomalies == 1 ? "y" : "ies") detected"
        return "\(base) · based on log history \(window). Suspected ≠ confirmed: see the evidence."
    }

    private func keyFindings(_ result: DiagnosticResult) -> some View {
        let top = result.anomalies.filter { $0.classification != .insufficientData }.prefix(5)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Key findings").font(.headline)
                Spacer()
                Button("All findings") { section = .diagnostics }
                    .buttonStyle(.link)
            }
            if top.isEmpty {
                Text("Nothing suspicious in the available data.").foregroundStyle(.secondary)
            }
            ForEach(Array(top)) { finding in
                FindingRow(finding: finding, startExpanded: false)
            }
        }
    }
}

/// One of the three device cards (left, right, case).
struct ComponentCard: View {
    let component: Component
    let context: DiagnosticContext
    let result: DiagnosticResult
    let declaredModels: DeclaredModels

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(component.displayName, systemImage: symbol).font(.headline)
                Spacer()
            }
            if let status = result.status(for: component) {
                ClassificationBadge(classification: status)
            }
            batteryBlock
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                row("Charging", chargingText)
                row("Connection", connectionText)
                row("Model", modelText)
                row("Serial", serialText)
                row("Firmware", firmwareText)
            }
            .font(.callout)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }

    private var symbol: String {
        switch component {
        case .left: "airpod.left"
        case .right: "airpod.right"
        case .chargingCase: "airpods.chargingcase"
        }
    }

    private var latest: BatteryReading? { context.readings(for: component).last }

    @ViewBuilder private var batteryBlock: some View {
        if let current = context.currentBattery(for: component) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(current.percent)%").font(.system(size: 34, weight: .semibold, design: .rounded))
                Text("Current · \(current.source.displayName)").font(.caption).foregroundStyle(.secondary)
            }
        } else if let latest {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(latest.percent)%")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                Text("Last seen \(latest.observedAt.relative) · \(latest.sources?.summary ?? latest.origin.displayName)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("—").font(.system(size: 34, weight: .semibold, design: .rounded)).foregroundStyle(.tertiary)
                Text("No battery data").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var chargingText: String {
        guard let charging = latest?.isCharging else { return "Unknown" }
        return charging ? "Reported charging" : "Not charging"
    }

    private var connectionText: String {
        if component == .chargingCase {
            guard let device = context.snapshot.primaryAirPods else { return "Unknown" }
            return device.isConnected ? "Set connected" : "Set not connected"
        }
        if context.radioSilence(for: component) != nil {
            return "Case relay only (no radio)"
        }
        guard let contact = context.lastRadioContact(for: component) else { return "Never heard over radio" }
        return "Radio heard \(contact.relative)"
    }

    private var modelText: String {
        let declared: String = switch component {
        case .left: declaredModels.left
        case .right: declaredModels.right
        case .chargingCase: declaredModels.chargingCase
        }
        return declared.isEmpty ? "Not exposed by macOS" : "\(declared) (entered)"
    }

    private var serialText: String {
        if component == .chargingCase {
            return context.snapshot.primaryAirPods?.serialNumber.map { "\($0) (set)" } ?? "Not reported"
        }
        return context.snapshot.primaryAirPods?.serial(for: component) ?? "Not reported"
    }

    private var firmwareText: String {
        guard let device = context.snapshot.primaryAirPods else { return "Unknown" }
        if component == .chargingCase { return device.caseFirmwareVersion ?? "Not reported" }
        return "\(device.firmwareVersion ?? "?") (set; per-earbud not exposed)"
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
            Text(value).textSelection(.enabled)
        }
    }
}
