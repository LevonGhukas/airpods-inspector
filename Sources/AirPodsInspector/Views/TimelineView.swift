import Charts
import DiagnosticsCore
import SwiftUI

struct TimelineView: View {
    @Environment(AppModel.self) private var model
    @State private var range: TimeRange = .threeDays
    @State private var visible: Set<Component> = Set(Component.allCases)

    enum TimeRange: String, CaseIterable, Identifiable {
        case hour = "1 h", sixHours = "6 h", day = "24 h", threeDays = "3 days", all = "All"
        var id: String { rawValue }
        var seconds: TimeInterval? {
            switch self {
            case .hour: 3600
            case .sixHours: 6 * 3600
            case .day: 86_400
            case .threeDays: 3 * 86_400
            case .all: nil
            }
        }
    }

    var body: some View {
        if let context = model.context {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    monitoringPanel(context)
                    controls
                    chart(context)
                    legendNote
                }
                .padding(24)
            }
        } else {
            LoadingPlaceholder()
        }
    }

    // MARK: Monitoring

    private func monitoringPanel(_ context: DiagnosticContext) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Live monitoring", systemImage: model.isMonitoring ? "dot.radiowaves.left.and.right" : "pause.circle")
                    .font(.headline)
                    .foregroundStyle(model.isMonitoring ? .green : .primary)
                Spacer()
                Picker("Every", selection: $model.monitoringInterval) {
                    Text("15 s").tag(15.0)
                    Text("30 s").tag(30.0)
                    Text("60 s").tag(60.0)
                }
                .frame(width: 130)
                .disabled(model.isMonitoring)
                Button(model.isMonitoring ? "Stop" : "Start") {
                    model.isMonitoring ? model.stopMonitoring() : model.startMonitoring()
                }
                .buttonStyle(.borderedProminent)
                .tint(model.isMonitoring ? .red : .accentColor)
            }
            Text("Samples current batteries and new log events periodically. Keep the case lid open near the Mac: AirPods only report while active. Watch whether a value changes, and whether the left/right earbud is heard over its radio again.")
                .font(.callout).foregroundStyle(.secondary)

            if let started = model.monitoringStartedAt {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("Component").foregroundStyle(.secondary)
                        Text("At start").foregroundStyle(.secondary)
                        Text("Now").foregroundStyle(.secondary)
                        Text("Since start").foregroundStyle(.secondary)
                    }
                    ForEach(Component.allCases) { component in
                        let since = context.readings(for: component).filter { $0.observedAt >= started }
                        let before = context.readings(for: component).last { $0.observedAt < started }
                        GridRow {
                            Text(component.displayName)
                            Text(before.map { "\($0.percent)%" } ?? "—")
                            Text(since.last.map { "\($0.percent)%\($0.isCharging == true ? " ⚡︎" : "")" } ?? "—")
                            Text(changeText(since: since, before: before))
                                .foregroundStyle(since.contains(where: \.provesBudRadioPath) ? .green : .secondary)
                        }
                    }
                }
                .font(.callout.monospacedDigit())
                Text("Started \(started.shortStamp) · \(model.monitoringSamples.count) power-source samples")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }

    private func changeText(since: [BatteryReading], before: BatteryReading?) -> String {
        guard let last = since.last else { return "no new data" }
        let values = Set(since.map(\.percent))
        let radio = since.contains(where: \.provesBudRadioPath) ? " · radio heard" : ""
        if let before, values == [before.percent] {
            return "unchanged (\(since.count) readings)\(radio)"
        }
        return "\(values.count) distinct value(s), latest \(last.percent)%\(radio)"
    }

    // MARK: Chart

    private var controls: some View {
        HStack {
            Picker("Range", selection: $range) {
                ForEach(TimeRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            Spacer()
            ForEach(Component.allCases) { component in
                Toggle(component.displayName, isOn: Binding(
                    get: { visible.contains(component) },
                    set: { if $0 { visible.insert(component) } else { visible.remove(component) } }))
                .toggleStyle(.checkbox)
            }
        }
    }

    private func chart(_ context: DiagnosticContext) -> some View {
        let cutoff = range.seconds.map { Date().addingTimeInterval(-$0) } ?? .distantPast
        let all = Component.allCases.filter(visible.contains).flatMap { context.readings(for: $0) }
        let points = TimelineCompactor.collapse(all.filter { $0.observedAt >= cutoff })

        return VStack(alignment: .leading) {
            if points.isEmpty {
                Text("No readings in this range.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 300)
            } else {
                batteryChart(points)
                    .frame(minHeight: 340)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }

    // Split into small functions with explicit types: one long chained Chart expression
    // is too slow for the Swift type checker.
    private func batteryChart(_ points: [BatteryReading]) -> some View {
        let colors: KeyValuePairs<String, Color> = [
            Component.left.displayName: Component.left.chartColor,
            Component.right.displayName: Component.right.chartColor,
            Component.chargingCase.displayName: Component.chargingCase.chartColor,
        ]
        let ticks: [Int] = [0, 25, 50, 75, 100]
        return Chart(points) { reading in
            line(for: reading)
            point(for: reading)
        }
        .chartForegroundStyleScale(colors)
        .chartYScale(domain: 0...100)
        .chartYAxis { AxisMarks(values: ticks) }
    }

    private func line(for reading: BatteryReading) -> some ChartContent {
        let name: String = reading.component.displayName
        return LineMark(
            x: .value("Time", reading.observedAt),
            y: .value("Battery %", reading.percent),
            series: .value("Component", name))
        .foregroundStyle(by: .value("Component", name))
        .interpolationMethod(.stepEnd)
        .opacity(0.6)
    }

    private func point(for reading: BatteryReading) -> some ChartContent {
        let name: String = reading.component.displayName
        let path: String = pathLabel(reading)
        return PointMark(
            x: .value("Time", reading.observedAt),
            y: .value("Battery %", reading.percent))
        .foregroundStyle(by: .value("Component", name))
        .symbol(by: .value("Path", path))
        .symbolSize(28)
    }

    private func pathLabel(_ reading: BatteryReading) -> String {
        guard let sources = reading.sources else { return "Power source (current)" }
        return sources.includesBudRadioPath ? "Earbud radio (HeadsetAdv/AACP)" : "Case relay only (CaseAdv)"
    }

    private var legendNote: some View {
        Text("Point shapes show how each value reached the Mac. A value that arrives only by case relay means the case can see the earbud, but the earbud itself is not talking over Bluetooth. Gaps are periods when the Mac received no AirPods data, not periods of inactivity. Battery percentage is not battery health.")
            .font(.callout).foregroundStyle(.secondary)
    }
}
