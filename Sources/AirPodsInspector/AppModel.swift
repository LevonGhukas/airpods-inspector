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
    /// Bluetooth address of the AirPods set to diagnose during this run. Kept for the whole run, so
    /// the app never silently switches to another set that connects later. Not saved between runs:
    /// every launch starts clean and asks again when several sets are known.
    var selectedDeviceAddress: String?
    /// Shows the device chooser (opened at launch when the Mac knows several AirPods sets).
    var showDeviceChooser = false
    private var hasOfferedChooser = false
    var historyHours: Double {
        didSet { UserDefaults.standard.set(historyHours, forKey: Keys.historyHours) }
    }
    /// Model numbers typed in by the user. Device-specific, so not saved between runs.
    var declaredModels = DeclaredModels() {
        didSet { rerunEngine() }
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

    // MARK: Overnight watch
    var watchComponent: Component = .left
    private(set) var watch: OvernightWatch?
    private var watchTask: Task<Void, Never>?
    private var sleepActivity: NSObjectProtocol?
    var isWatching: Bool { watchTask != nil }
    /// Seconds between checks during the watch.
    let watchInterval: TimeInterval = 60
    private var isUpdating = false

    // MARK: Contact test
    var contactTestComponent: Component = .left
    private(set) var contactTest: ContactTest?
    private(set) var contactTestResult: ContactTestResult?
    private var contactTestTask: Task<Void, Never>?
    var isContactTestRunning: Bool { contactTestTask != nil }

    // MARK: Clean slate
    var cleanSlateComponent: Component = .left
    private(set) var cleanSlate: CleanSlateSession?
    /// Description of the clean-slate action in progress, if any.
    private(set) var cleanSlateBusy: String?
    private(set) var cleanSlateMessage: String?

    private let inspector = Inspector()

    private enum Keys {
        static let historyHours = "historyHours"
        static let declaredModels = "declaredModels"
        static let selectedDeviceAddress = "selectedDeviceAddress"
    }

    init() {
        // Clean start: remove device-specific state saved by earlier versions or runs, so no previous
        // device is shown. (Only the app's own settings; the macOS system log is never touched.)
        UserDefaults.standard.removeObject(forKey: Keys.selectedDeviceAddress)
        UserDefaults.standard.removeObject(forKey: Keys.declaredModels)
        let storedHours = UserDefaults.standard.double(forKey: Keys.historyHours)
        historyHours = storedHours > 0 ? storedHours : 72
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

    /// Full inspection (device info + log history). `hours` overrides the configured window.
    func refresh(hours: Double? = nil) async {
        guard !isLoading else { return }
        isLoading = true
        lastError = nil
        let window = hours ?? historyHours
        statusMessage = "Reading \(String(format: "%g", window)) h of Bluetooth logs…"
        defer { isLoading = false }

        var fresh = await inspector.inspect(logHistory: window * 3600, preferredAddress: selectedDeviceAddress)
        // A remembered set that this Mac no longer knows at all (and no clean slate in progress):
        // fall back to the default choice instead of showing nothing.
        if fresh.primaryAirPods == nil, cleanSlate == nil, selectedDeviceAddress != nil, !fresh.airPodsDevices.isEmpty {
            selectedDeviceAddress = nil
            fresh = await inspector.inspect(logHistory: window * 3600, preferredAddress: nil)
        }
        if selectedDeviceAddress == nil {
            selectedDeviceAddress = fresh.targetAddress
        }
        snapshot = fresh
        // Once per run: if several sets are known, let the user confirm which one to inspect.
        if !hasOfferedChooser, fresh.airPodsDevices.count > 1 {
            hasOfferedChooser = true
            showDeviceChooser = true
        }
        rerunEngine()
        let unavailable = fresh.sourceStatuses.filter { !$0.available }
        if !unavailable.isEmpty {
            lastError = unavailable.map { "\($0.kind.displayName): \($0.detail)" }.joined(separator: "\n")
        }
        statusMessage = "Updated \(fresh.capturedAt.formatted(date: .omitted, time: .standard))"
    }

    /// Cheap update: current batteries + log events since the last scan. Used by monitoring and recovery checks.
    func incrementalUpdate() async {
        // Monitoring, the overnight watch and recovery checks may all call this; one at a time.
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        guard var current = snapshot else {
            await refresh()
            return
        }
        // No target set: nothing can be attributed (see Inspector.inspect). A full refresh will
        // pick up a set as soon as one is paired again.
        guard let targetAddress = current.targetAddress else {
            statusMessage = "No AirPods set paired or selected"
            return
        }
        let now = Date()
        // Overlap by a minute so events logged slightly late are not missed (duplicates are merged away).
        let since = (current.log.queriedTo ?? now.addingTimeInterval(-300)).addingTimeInterval(-60)
        let (log, logStatus) = await inspector.fetchLog(
            from: since, to: nil, deviceAddress: targetAddress,
            knownDeviceIdentifiers: Set(current.log.deviceIdentifiers))
        current.log.merge(log)
        // After the merge, so identifiers learned in this window help match the power sources.
        let (power, powerStatus) = await inspector.fetchPowerSources(
            observedAt: Date(), deviceName: current.primaryAirPods?.name,
            deviceIdentifiers: Set(current.log.deviceIdentifiers))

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

    // MARK: - Overnight watch

    func startWatch() {
        guard watchTask == nil, let context else { return }
        watch = OvernightWatch(component: watchComponent, context: context)
        Notifier.requestPermission()
        // Prevent idle sleep while watching. (Closing a MacBook's lid still sleeps it.)
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Watching AirPods overnight")
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.incrementalUpdate()
                self.evaluateWatch()
                // Cancellation (Stop) interrupts the sleep; the loop condition then ends the task.
                try? await Task.sleep(for: .seconds(self.watchInterval))
            }
        }
    }

    func stopWatch() {
        watchTask?.cancel()
        watchTask = nil
        if let sleepActivity {
            ProcessInfo.processInfo.endActivity(sleepActivity)
        }
        sleepActivity = nil
        watch?.stop(at: Date())
    }

    private func evaluateWatch() {
        guard var current = watch, let context else { return }
        let event = current.update(with: context)
        watch = current
        guard let event else { return }
        switch event.kind {
        case .recovered:
            Notifier.notify(title: "\(current.component.displayName) is responding", body: event.text)
        case .changed:
            Notifier.notify(title: "\(current.component.displayName): something changed", body: event.text)
        case .dataResumed, .started, .stopped:
            break   // logged in the app, not worth waking anyone up for
        }
    }

    // MARK: - Contact test

    func startContactTest() {
        guard contactTestTask == nil, snapshot != nil else { return }
        contactTest = ContactTest(component: contactTestComponent, startedAt: Date())
        contactTestResult = nil
        // Poll quickly so each step's events are captured while the user handles the earbuds.
        contactTestTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.incrementalUpdate()
                // Cancellation interrupts the sleep; the loop condition then ends the task.
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func advanceContactTest() {
        guard var test = contactTest else { return }
        test.advance(at: Date())
        contactTest = test
        if test.isFinished {
            Task { await finishContactTest() }
        }
    }

    func setContactLight(step: Int, _ light: CaseLight) {
        contactTest?.lights[step] = light
    }

    func cancelContactTest() {
        contactTestTask?.cancel()
        contactTestTask = nil
        contactTest = nil
        contactTestResult = nil
    }

    private func finishContactTest() async {
        contactTestTask?.cancel()
        contactTestTask = nil
        // Wait for a poll that may still be running, then read the last events of the test.
        while isUpdating {
            try? await Task.sleep(for: .milliseconds(200))
        }
        await incrementalUpdate()
        guard let test = contactTest, let context else { return }
        contactTestResult = test.analyze(context)
    }

    // MARK: - Device selection

    /// AirPods sets this Mac knows, for the picker.
    var knownAirPods: [ProfiledDevice] { snapshot?.airPodsDevices ?? [] }

    func selectDevice(address: String) async {
        guard address.uppercased() != selectedDeviceAddress?.uppercased() else { return }
        stopMonitoring()
        stopWatch()
        cancelContactTest()
        cancelCleanSlate()
        recoveryBaselines = [:]
        recoveryChecks = [:]
        monitoringSamples = []
        selectedDeviceAddress = address.uppercased()
        await refresh()
    }

    // MARK: - Clean slate

    func startCleanSlate() async {
        cleanSlate = CleanSlateSession(component: cleanSlateComponent, startedAt: Date())
        cleanSlateMessage = nil
        cleanSlateBusy = "Measuring the earbud before the clean slate…"
        defer { cleanSlateBusy = nil }
        await refresh(hours: 1)
        guard let context else { return }
        cleanSlate?.recordBefore(EarbudStatus(component: cleanSlateComponent, context: context))
    }

    func cancelCleanSlate() {
        cleanSlate = nil
        cleanSlateMessage = nil
    }

    func markCleanSlate(_ step: CleanSlateSession.Step, _ state: CleanSlateSession.StepState, note: String? = nil) {
        cleanSlate?.mark(step, state, note: note)
        cleanSlateMessage = nil
    }

    func setResetResult(completed: Bool, note: String) {
        cleanSlate?.resetCompleted = completed
        markCleanSlate(.resetAirPods, .done, note: completed ? "Light flashed amber, then white (completed)." : "Did not complete. Light: \(note.isEmpty ? "not described" : note)")
    }

    func openBluetoothSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings"),
              NSWorkspace.shared.open(url) else {
            cleanSlateMessage = "Could not open System Settings. Open System Settings › Bluetooth manually."
            return
        }
    }

    /// Checks with system_profiler that the AirPods are no longer paired with this Mac.
    func verifyForgottenOnMac() async {
        cleanSlateBusy = "Checking whether the Mac still lists the AirPods…"
        defer { cleanSlateBusy = nil }
        let result = await Task.detached { [inspector] in
            Result { try inspector.systemProfiler.fetch() }
        }.value
        switch result {
        case .success(let devices):
            // Check this specific set: other AirPods paired with the Mac must not block or fake the result.
            let target = selectedDeviceAddress?.uppercased()
            let stillListed = devices.contains { $0.looksLikeAirPods && $0.address?.uppercased() == target }
            if target == nil {
                cleanSlateMessage = "No AirPods set is selected. Choose the set in the toolbar first."
            } else if stillListed {
                cleanSlateMessage = "The Mac still lists these AirPods. Forget them in System Settings › Bluetooth and check again."
            } else {
                markCleanSlate(.forgetOnMac, .done, note: "Verified: the selected AirPods are no longer paired with this Mac.")
            }
        case .failure(let error):
            cleanSlateMessage = "Could not check: \(error.localizedDescription)"
        }
    }

    /// Restarts the Mac's Bluetooth daemon. macOS shows its own administrator password dialog;
    /// the password never passes through this app. launchd restarts bluetoothd automatically.
    func restartBluetoothService() async {
        cleanSlateBusy = "Restarting the Mac's Bluetooth service…"
        defer { cleanSlateBusy = nil }
        let (status, errorText) = await Task.detached { () -> (Int32, String) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "do shell script \"/usr/bin/pkill bluetoothd\" with administrator privileges"]
            let errorPipe = Pipe()
            process.standardError = errorPipe
            process.standardOutput = Pipe()
            do {
                try process.run()
            } catch {
                return (-1, error.localizedDescription)
            }
            process.waitUntilExit()
            let text = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return (process.terminationStatus, text)
        }.value

        if status == 0 {
            // Give bluetoothd time to come back before the next step.
            try? await Task.sleep(for: .seconds(10))
            markCleanSlate(.restartBluetooth, .done, note: "bluetoothd restarted.")
        } else if errorText.contains("-128") || errorText.localizedCaseInsensitiveContains("cancel") {
            cleanSlateMessage = "Cancelled in the password dialog. Nothing was changed."
        } else {
            markCleanSlate(.restartBluetooth, .failed, note: "Restart failed: \(errorText.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Final measurement: fresh device info, then up to 2 minutes of polling for radio contact
    /// that happened after re-pairing.
    func measureCleanSlateAfter() async {
        guard let session = cleanSlate else { return }
        cleanSlateBusy = "Measuring for up to 2 minutes. Keep the case lid open next to the Mac…"
        defer { cleanSlateBusy = nil }
        let since = session.pairedAgainAt ?? session.startedAt
        await refresh(hours: 1)
        for _ in 0..<12 {
            if let context, EarbudStatus(component: session.component, context: context, since: since).radio == .heard { break }
            try? await Task.sleep(for: .seconds(10))
            await incrementalUpdate()
        }
        guard let context else { return }
        cleanSlate?.recordAfter(EarbudStatus(component: session.component, context: context, since: since))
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
