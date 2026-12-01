import DiagnosticsCore
import SwiftUI

struct CleanSlateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reset every software layer, then measure again").font(.title3.weight(.semibold))
                    Text("Forget the AirPods on the Mac and iPhone, restart the Mac's Bluetooth service, reset and re-pair the AirPods. If the earbud is still silent afterwards, a software or pairing cause is ruled out as far as a user can, and a hardware fault is strongly indicated. Steps that change something ask first. Bluetooth preference files and your other devices' pairings are never touched.")
                        .foregroundStyle(.secondary)
                }

                if let message = model.cleanSlateMessage { ErrorBanner(message: message) }
                if let busy = model.cleanSlateBusy {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(busy) }
                }

                if let session = model.cleanSlate {
                    ForEach(CleanSlateSession.Step.allCases) { step in
                        CleanSlateStepCard(session: session, step: step)
                    }
                    if session.after != nil { CleanSlateVerdictCard(session: session) }
                    Button("Start over", role: .destructive) { model.cancelCleanSlate() }
                        .disabled(model.cleanSlateBusy != nil)
                } else {
                    HStack(spacing: 12) {
                        Picker("Earbud", selection: $model.cleanSlateComponent) {
                            Text(Component.left.displayName).tag(Component.left)
                            Text(Component.right.displayName).tag(Component.right)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                        Button("Start clean slate") { Task { await model.startCleanSlate() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isLoading)
                    }
                    Text("About 10 minutes. You need the AirPods, your iPhone, and your Mac administrator password. Open the case lid next to the Mac now.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(24)
        }
    }
}

// MARK: - Step card

private struct CleanSlateStepCard: View {
    @Environment(AppModel.self) private var model
    let session: CleanSlateSession
    let step: CleanSlateSession.Step
    @State private var confirmRestart = false
    @State private var resetNote = ""

    private var state: CleanSlateSession.StepState { session.state(step) }

    /// A step unlocks once the previous one is no longer pending.
    private var unlocked: Bool {
        guard let previous = CleanSlateSession.Step(rawValue: step.rawValue - 1) else { return true }
        return session.state(previous) != .pending
    }

    private var canAct: Bool { unlocked && state == .pending && model.cleanSlateBusy == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if unlocked {
                instructions
                if let note = session.note(step) {
                    Text(note).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if state == .pending { actions }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
        .opacity(unlocked ? 1 : 0.5)
        .confirmationDialog("Restart the Mac's Bluetooth service?", isPresented: $confirmRestart) {
            Button("Restart Bluetooth") { Task { await model.restartBluetoothService() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All Bluetooth devices disconnect for a few seconds and reconnect by themselves. macOS will ask for your administrator password.")
        }
    }

    private var header: some View {
        HStack {
            Text("\(step.rawValue + 1). \(CleanSlateSession.title(step))").font(.headline)
            Spacer()
            stateBadge
        }
    }

    @ViewBuilder private var stateBadge: some View {
        switch state {
        case .done: Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption.weight(.semibold))
        case .skipped: Label("Skipped", systemImage: "forward.circle").foregroundStyle(.orange).font(.caption.weight(.semibold))
        case .failed: Label("Failed", systemImage: "xmark.circle.fill").foregroundStyle(.red).font(.caption.weight(.semibold))
        case .pending: EmptyView()
        }
    }

    @ViewBuilder private var instructions: some View {
        let lines: [String] = switch step {
        case .before:
            ["Records the earbud's current state, so the result can be compared afterwards."]
        case .forgetOnMac:
            ["Open Bluetooth Settings, click ⓘ next to your AirPods › Forget This Device… › confirm.",
             "macOS may offer to remove them from all devices on your Apple ID. That is fine for a clean slate.",
             "Then press Check: the app verifies that the Mac no longer lists them."]
        case .restartBluetooth:
            ["Restarts bluetoothd (macOS starts it again automatically). Needs your administrator password.",
             "A Bluetooth keyboard or mouse disconnects for a few seconds."]
        case .phone:
            ["iPhone/iPad: Settings › Bluetooth › ⓘ next to the AirPods › Forget This Device (skip if not listed).",
             "Restart the iPhone: power off, wait 30 seconds, power on."]
        case .resetAirPods:
            RecoveryPlan.steps(for: session.component, productName: model.productName)
                .first { $0.id == "reset" }?.instructions.filter { !$0.contains("Forget This Device") } ?? []
        case .pairAgain:
            ["Open the lid next to your iPhone and follow the setup card.",
             "On the Mac they usually appear automatically via iCloud; otherwise pair them in System Settings › Bluetooth."]
        case .after:
            ["Put both earbuds in the case, keep the lid OPEN next to the Mac, then press Measure. It listens for up to 2 minutes."]
        }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(line)
                }
            }
        }
        .font(.callout)
    }

    @ViewBuilder private var actions: some View {
        switch step {
        case .before:
            Text("Recorded automatically when the clean slate starts.").font(.caption).foregroundStyle(.secondary)
        case .forgetOnMac:
            HStack {
                Button("Open Bluetooth Settings") { model.openBluetoothSettings() }
                Button("Check") { Task { await model.verifyForgottenOnMac() } }.buttonStyle(.borderedProminent)
                skipButton
            }
            .disabled(!canAct)
        case .restartBluetooth:
            HStack {
                Button("Restart Bluetooth…") { confirmRestart = true }.buttonStyle(.borderedProminent)
                skipButton
            }
            .disabled(!canAct)
        case .phone, .pairAgain:
            HStack {
                Button("Done") { model.markCleanSlate(step, .done) }.buttonStyle(.borderedProminent)
                skipButton
            }
            .disabled(!canAct)
        case .resetAirPods:
            VStack(alignment: .leading, spacing: 8) {
                Text("What did the status light do?").font(.callout.weight(.medium))
                HStack {
                    Button("Flashed amber, then white") { model.setResetResult(completed: true, note: "") }
                        .buttonStyle(.borderedProminent)
                    TextField("Otherwise, describe the light", text: $resetNote).frame(maxWidth: 280)
                    Button("Did not complete") { model.setResetResult(completed: false, note: resetNote) }
                    skipButton
                }
            }
            .disabled(!canAct)
        case .after:
            Button("Measure") { Task { await model.measureCleanSlateAfter() } }
                .buttonStyle(.borderedProminent)
                .disabled(!canAct)
        }
    }

    private var skipButton: some View {
        Button("Skip") { model.markCleanSlate(step, .skipped, note: "Skipped by you.") }
    }
}

// MARK: - Verdict

private struct CleanSlateVerdictCard: View {
    let session: CleanSlateSession

    private var color: Color {
        switch session.verdict {
        case .recovered: .green
        case .hardwareIndicated: .red
        case .cleanSlateIncomplete, .notPaired: .orange
        case .notMeasured: .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(session.verdictTitle).font(.title3.weight(.semibold)).foregroundStyle(color)
            Text(session.verdictExplanation).textSelection(.enabled)
            if let before = session.before {
                Text("Before: \(before.summary)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let after = session.after {
                Text("After: \(after.summary)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("Tip: export the report now (toolbar › Export) to keep the evidence.").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.3)))
    }
}
