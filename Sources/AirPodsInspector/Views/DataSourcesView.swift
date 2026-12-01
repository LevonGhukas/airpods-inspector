import DiagnosticsCore
import SwiftUI

struct DataSourcesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Sources used in the last refresh") {
                if let statuses = model.snapshot?.sourceStatuses, !statuses.isEmpty {
                    ForEach(statuses) { status in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: status.available ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(status.available ? .green : .red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(status.kind.displayName)
                                Text(status.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            Text(status.kind.reliability.displayName)
                                .font(.caption)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(reliabilityColor(status.kind.reliability).opacity(0.15), in: Capsule())
                        }
                    }
                } else {
                    Text("Not inspected yet.").foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("Log history to analyse", selection: $model.historyHours) {
                    Text("6 hours").tag(6.0)
                    Text("24 hours").tag(24.0)
                    Text("3 days").tag(72.0)
                    Text("7 days").tag(168.0)
                }
                Text("Longer windows find older events (for example the last time an earbud worked) but take longer to scan. macOS keeps these logs for a limited number of days. Changes apply on the next refresh.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Analysis window")
            }

            Section {
                TextField("Left earbud (e.g. A3056)", text: $model.declaredModels.left)
                TextField("Right earbud (e.g. A3055)", text: $model.declaredModels.right)
                TextField("Charging case (e.g. A3059)", text: $model.declaredModels.chargingCase)
                Text("macOS does not expose these numbers. They are printed on each earbud stem and inside the case lid. Used only for the compatibility check, against Apple's model list.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Model numbers (optional)")
            }

            if let device = model.snapshot?.primaryAirPods {
                Section("Raw device record (system_profiler)") {
                    LabeledContent("Name", value: device.name)
                    LabeledContent("Address", value: device.address ?? "—")
                    LabeledContent("Vendor / product ID", value: "\(device.vendorID ?? "—") / \(device.productID ?? "—")")
                    LabeledContent("Firmware / case firmware", value: "\(device.firmwareVersion ?? "—") / \(device.caseFirmwareVersion ?? "—")")
                    LabeledContent("Services", value: device.services ?? "—")
                    LabeledContent("RSSI", value: device.rssi.map { "\($0) dBm" } ?? "—")
                }
            }

            Section("What macOS does not expose") {
                ForEach(DiagnosticReport.standardLimitations, id: \.self) { line in
                    Text(line).font(.callout)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func reliabilityColor(_ reliability: Reliability) -> Color {
        switch reliability {
        case .publicAPI: .green
        case .publicToolUndocumentedFormat: .yellow
        case .undocumentedAPI: .orange
        case .userDeclared: .blue
        case .mockData: .red
        }
    }
}
