import DiagnosticsCore
import SwiftUI

/// Lists every AirPods set this Mac knows, with how each one is connected right now,
/// so the user can pick the set to diagnose.
struct DeviceChooserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var onlyConnected = true
    @State private var selection: String?

    private var snapshot: InspectionSnapshot? { model.snapshot }

    private func isConnectedAnyWay(_ device: ProfiledDevice) -> Bool {
        device.isConnected || (snapshot?.isConnectedByCable(device) ?? false)
    }

    private var devices: [ProfiledDevice] {
        let all = model.knownAirPods
        let connected = all.filter(isConnectedAnyWay)
        // If nothing is connected, the filter would hide everything: show all instead.
        return onlyConnected && !connected.isEmpty ? connected : all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Which AirPods do you want to inspect?").font(.title2.weight(.semibold))
            Text("This Mac knows \(model.knownAirPods.count) AirPods sets. A case plugged into the Mac by cable is recognised by its serial number.")
                .foregroundStyle(.secondary)
            Toggle("Show only connected sets (Bluetooth or cable)", isOn: $onlyConnected)

            List(devices, id: \.address, selection: $selection) { device in
                DeviceRow(device: device, byCable: snapshot?.isConnectedByCable(device) ?? false)
                    .tag(device.address)
            }
            .frame(minHeight: 220)

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Inspect this set") {
                    if let address = selection {
                        dismiss()
                        Task { await model.selectDevice(address: address) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding(24)
        .frame(width: 620)
        .onAppear { selection = model.selectedDeviceAddress ?? devices.first?.address }
    }
}

private struct DeviceRow: View {
    let device: ProfiledDevice
    let byCable: Bool

    private var model: String {
        device.productIDValue.flatMap { ModelCatalog.knownProductIDs[$0] } ?? "Product ID \(device.productID ?? "?")"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "airpods").font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(device.name).font(.headline)
                Text("\(model) · \(device.address ?? "no address")").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    badge(device.isConnected ? "Bluetooth connected" : "Paired, not connected",
                          device.isConnected ? .green : .gray)
                    if byCable { badge("Case on cable", .blue) }
                }
                Text("Battery L / R / case: \(pct(device.batteryLeft)) / \(pct(device.batteryRight)) / \(pct(device.batteryCase))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func pct(_ value: Int?) -> String { value.map { "\($0)%" } ?? "—" }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}
