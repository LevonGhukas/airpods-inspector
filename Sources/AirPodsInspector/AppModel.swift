import AppKit
import DiagnosticsCore
import Foundation
import Observation

/// Central app state. Lives on the main actor because SwiftUI reads it; all slow work
/// (log scans, system_profiler) runs in background tasks inside `Inspector`.
@MainActor
@Observable
final class AppModel {
    // MARK: Data
    private(set) var snapshot: InspectionSnapshot?
    private(set) var result: DiagnosticResult?
    private(set) var monitoringSamples: [BatteryReading] = []
    private(set) var isLoading = false
    private(set) var statusMessage = "Not inspected yet"
    var lastError: String?

    // MARK: Settings (persisted)
    var historyHours: Double {
        didSet { UserDefaults.standard.set(historyHours, forKey: Keys.historyHours) }
    }
    var declaredModels: DeclaredModels {
        didSet {
            if let data = try? JSONEncoder().encode(declaredModels) {
                UserDefaults.standard.set(data, forKey: Keys.declaredModels)
            }
            rerunEngine()
        }
    }

    // MARK: Live monitoring
    private(set) var isMonitoring = false
    private(set) var monitoringStartedAt: Date?
    var monitoringInterval: TimeInterval = 30
    private var monitoringTask: Task<Void, Never>?

    // MARK: Recovery assistant
    var recoveryComponent: Component = .left
    private(set) var recoveryBaselines: [String: RecoveryBaseline] = [:]
    private(set) var recoveryChecks: [String: RecoveryCheckResult] = [:]

    private let inspector = Inspector()

    private enum Keys {
        static let historyHours = "historyHours"
        static let declaredModels = "declaredModels"
    }

    init() {
        let storedHours = UserDefaults.standard.double(forKey: Keys.historyHours)
        historyHours = storedHours > 0 ? storedHours : 72
        if let data = UserDefaults.standard.data(forKey: Keys.declaredModels),
           let models = try? JSONDecoder().decode(DeclaredModels.self, from: data) {
            declaredModels = models
        } else {
            declaredModels = DeclaredModels()
        }
    }

    // MARK: - Derived

    var context: DiagnosticContext? {
        snapshot.map {
            DiagnosticContext(snapshot: $0, monitoringSamples: monitoringSamples, declaredModels: declaredModels, now: Date())
        }
    }

    var productName: String? {
        snapshot?.log.productName
            ?? snapshot?.primaryAirPods?.productIDValue.flatMap { ModelCatalog.knownProductIDs[$0] }
    }

    // MARK: - Actions

    /// Full inspection (device info + log history).
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        lastError = nil
        statusMessage = "Reading \(Int(historyHours)) h of Bluetooth logs…"
        defer { isLoading = false }

        let fresh = await inspector.inspect(logHistory: historyHours * 3600)
        snapshot = fresh
        rerunEngine()
        let unavailable = fresh.sourceStatuses.filter { !$0.available }
        if !unavailable.isEmpty {
            lastError = unavailable.map { "\($0.kind.displayName): \($0.detail)" }.joined(separator: "\n")
        }
        statusMessage = "Updated \(fresh.capturedAt.formatted(date: .omitted, time: .standard))"
    }

    /// Cheap update: current batteries + log events since the last scan. Used by monitoring and recovery checks.
    func incrementalUpdate() async {
        guard var current = snapshot else {
            await refresh()
            return
        }
        let now = Date()
        // Overlap by a minute so events logged slightly late are not missed (duplicates are merged away).
        let since = (current.log.queriedTo ?? now.addingTimeInterval(-300)).addingTimeInterval(-60)
        async let logResult = inspector.fetchLog(from: since, to: nil, deviceAddress: current.primaryAirPods?.address)
        async let powerResult = inspector.fetchPowerSources(observedAt: now)
        let (log, logStatus) = await logResult
        let (power, powerStatus) = await powerResult

        current.log.merge(log)
        current.powerSourceReadings = power
        current.capturedAt = now
        current.sourceStatuses = current.sourceStatuses
            .filter { $0.kind != .unifiedLog && $0.kind != .accessoryPowerSources } + [logStatus, powerStatus]
        snapshot = current
        if isMonitoring {
            monitoringSamples.append(contentsOf: power)
        }
        rerunEngine()
        statusMessage = "Updated \(now.formatted(date: .omitted, time: .standard))"
    }

    private func rerunEngine() {
        guard let context else { return }
        result = DiagnosticEngine().run(context)
    }

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        monitoringStartedAt = Date()
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.incrementalUpdate()
                try? await Task.sleep(for: .seconds(self.monitoringInterval))
            }
        }
    }

    func stopMonitoring() {
        monitoringTask?.cancel()
        monitoringTask = nil
        isMonitoring = false
    }

    // MARK: - Recovery

    func beginRecoveryStep(_ step: RecoveryStep) {
        guard let context else { return }
        recoveryBaselines[step.id] = RecoveryBaseline(stepID: step.id, component: recoveryComponent, context: context)
        recoveryChecks[step.id] = nil
    }

    func checkRecoveryStep(_ step: RecoveryStep) async {
        guard let baseline = recoveryBaselines[step.id] else { return }
        await incrementalUpdate()
        guard let context else { return }
        recoveryChecks[step.id] = RecoveryVerifier.check(baseline, against: context)
    }

    // MARK: - Export

    enum ExportFormat: String, CaseIterable, Identifiable {
        case json = "JSON"
        case html = "HTML"
        case pdf = "PDF"
        var id: String { rawValue }
        var fileExtension: String { rawValue.lowercased() }
    }

    func export(_ format: ExportFormat, redact: Bool) async {
        guard let snapshot, let result else { return }
        let report = ReportBuilder.build(
            snapshot: snapshot, result: result, declaredModels: declaredModels, monitoringSamples: monitoringSamples)
        let redactor = redact ? Redactor(snapshot: snapshot) : nil

        let panel = NSSavePanel()
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        panel.nameFieldStringValue = "airpods-report-\(stamp)\(redact ? "-redacted" : "").\(format.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            switch format {
            case .json:
                try ReportExporter.json(report, redactor: redactor).write(to: url)
            case .html:
                try ReportExporter.html(report, redactor: redactor).write(to: url, atomically: true, encoding: .utf8)
            case .pdf:
                let data = try await PDFRenderer.render(html: ReportExporter.html(report, redactor: redactor))
                try data.write(to: url)
            }
            statusMessage = "Exported \(url.lastPathComponent)"
        } catch {
            lastError = "Export failed: \(error.localizedDescription)"
        }
    }
}
