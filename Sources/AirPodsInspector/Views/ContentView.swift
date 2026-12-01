import DiagnosticsCore
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case timeline = "Battery Timeline"
    case diagnostics = "Diagnostics"
    case recovery = "Recovery Assistant"
    case watch = "Overnight Watch"
    case contactTest = "Contact Test"
    case cleanSlate = "Clean Slate"
    case sources = "Data Sources"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: "airpods"
        case .timeline: "chart.xyaxis.line"
        case .diagnostics: "stethoscope"
        case .recovery: "list.bullet.clipboard"
        case .watch: "moon.stars"
        case .contactTest: "bolt.horizontal.circle"
        case .cleanSlate: "arrow.counterclockwise.circle"
        case .sources: "externaldrive.connected.to.line.below"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var section: SidebarSection? = .overview
    @State private var redactExport = true

    var body: some View {
        NavigationSplitView {
            List(SidebarSection.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.symbol).tag(item)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                Label("Read-only, except the confirmed steps in Clean Slate", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
            }
        } detail: {
            Group {
                switch section ?? .overview {
                case .overview: OverviewView(section: $section)
                case .timeline: TimelineView()
                case .diagnostics: DiagnosticsView()
                case .recovery: RecoveryView()
                case .watch: OvernightWatchView()
                case .contactTest: ContactTestView()
                case .cleanSlate: CleanSlateView()
                case .sources: DataSourcesView()
                }
            }
            .navigationTitle(section?.rawValue ?? "")
            .navigationSubtitle(model.statusMessage)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                DevicePicker()
            }
            ToolbarItem {
                if model.isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Button { Task { await model.refresh() } } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .help("Re-read device info and log history (⌘R)")
                }
            }
            ToolbarItem {
                Menu {
                    Toggle("Redact names, addresses and serials", isOn: $redactExport)
                    Divider()
                    ForEach(AppModel.ExportFormat.allCases) { format in
                        Button("Export \(format.rawValue)…") {
                            Task { await model.export(format, redact: redactExport) }
                        }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(model.result == nil)
                .help("Export the diagnostic report")
            }
        }
    }
}

// MARK: - Shared styling

extension Classification {
    var color: Color {
        switch self {
        case .healthy: .green
        case .warning: .orange
        case .suspectedHardwareFailure: .red
        case .suspectedSoftwareOrPairingIssue: .purple
        case .insufficientData: .gray
        }
    }

    var symbol: String {
        switch self {
        case .healthy: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .suspectedHardwareFailure: "xmark.octagon.fill"
        case .suspectedSoftwareOrPairingIssue: "arrow.triangle.2.circlepath.circle.fill"
        case .insufficientData: "questionmark.circle.fill"
        }
    }
}

extension Component {
    var chartColor: Color {
        switch self {
        case .left: .blue
        case .right: .orange
        case .chargingCase: .gray
        }
    }
}

struct ClassificationBadge: View {
    let classification: Classification

    var body: some View {
        Label(classification.displayName, systemImage: classification.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(classification.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(classification.color.opacity(0.12), in: Capsule())
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        Label {
            Text(message).font(.callout).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.bubble").foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Placeholder while the first inspection runs.
struct LoadingPlaceholder: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            if model.isLoading {
                ProgressView()
                Text(model.statusMessage).foregroundStyle(.secondary)
                Text("Scanning several days of logs can take up to a minute.")
                    .font(.caption).foregroundStyle(.tertiary)
            } else {
                Text("No data yet.").foregroundStyle(.secondary)
                Button("Inspect now") { Task { await model.refresh() } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Date {
    var shortStamp: String { formatted(date: .abbreviated, time: .shortened) }
    var relative: String { formatted(.relative(presentation: .named)) }
}

/// Chooses which AirPods set is diagnosed when the Mac knows more than one.
struct DevicePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let devices = model.knownAirPods
        if devices.count > 1 {
            Menu {
                ForEach(devices, id: \.address) { device in
                    Button {
                        if let address = device.address { Task { await model.selectDevice(address: address) } }
                    } label: {
                        Text("\(device.name)\(device.isConnected ? " (connected)" : "")")
                    }
                }
            } label: {
                Label("Inspecting: \(model.snapshot?.primaryAirPods?.name ?? "not paired")", systemImage: "airpods")
            }
            .help("\(devices.count) AirPods sets are known to this Mac. Choose which one to diagnose.")
            .disabled(model.isLoading)
        } else if let device = devices.first {
            Label(device.name, systemImage: "airpods")
                .foregroundStyle(.secondary)
        }
    }
}
