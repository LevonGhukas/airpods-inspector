import DiagnosticsCore
import SwiftUI

struct RecoveryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        if let context = model.context {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Guided recovery for a non-responding earbud").font(.title3.weight(.semibold))
                        Text("You perform each step on the AirPods yourself. Before a step, press Start to record a baseline; afterwards press Check. The app compares what macOS observes now with the baseline. It never resets, pairs or changes anything.")
                            .foregroundStyle(.secondary)
                        Picker("Earbud", selection: $model.recoveryComponent) {
                            Text(Component.left.displayName).tag(Component.left)
                            Text(Component.right.displayName).tag(Component.right)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 300)
                        currentState(context)
                    }

                    let steps = RecoveryPlan.steps(for: model.recoveryComponent, productName: model.productName)
                    ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                        RecoveryStepCard(number: index + 1, step: step)
                    }
                }
                .padding(24)
            }
        } else {
            LoadingPlaceholder()
        }
    }

    private func currentState(_ context: DiagnosticContext) -> some View {
        let component = model.recoveryComponent
        let silent = context.radioSilence(for: component) != nil
        let latest = context.readings(for: component).last
        let contact = context.lastRadioContact(for: component)
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(silent ? "The \(component.lowercaseName) is currently not heard over Bluetooth." : "The \(component.lowercaseName) has been heard over Bluetooth\(contact.map { " (\($0.relative))" } ?? "").")
                if let latest {
                    Text("Latest reading: \(latest.percent)%\(latest.isCharging == true ? ", charging" : "") via \(latest.sources?.summary ?? latest.origin.displayName), \(latest.observedAt.relative).")
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: silent ? "antenna.radiowaves.left.and.right.slash" : "antenna.radiowaves.left.and.right")
                .foregroundStyle(silent ? .orange : .green)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct RecoveryStepCard: View {
    @Environment(AppModel.self) private var model
    let number: Int
    let step: RecoveryStep
    @State private var checking = false

    var body: some View {
        let baseline = model.recoveryBaselines[step.id]
        let check = model.recoveryChecks[step.id]

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(number)").font(.title3.weight(.bold)).foregroundStyle(.secondary).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(step.title).font(.headline)
                    Text(step.basis).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let reference = step.reference {
                    Link("Apple guide", destination: reference).font(.callout)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(step.instructions.enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                        Text(line)
                    }
                }
            }
            .font(.callout)
            .padding(.leading, 34)

            if step.id != "escalate" {
                HStack(spacing: 10) {
                    Button(baseline == nil ? "Start: record baseline" : "Record new baseline") {
                        model.beginRecoveryStep(step)
                    }
                    Button {
                        checking = true
                        Task {
                            await model.checkRecoveryStep(step)
                            checking = false
                        }
                    } label: {
                        if checking { ProgressView().controlSize(.small) } else { Text("Check now") }
                    }
                    .disabled(baseline == nil || checking)
                    if let baseline {
                        Text(baselineText(baseline)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 34)
            }

            if let check {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(check.outcome.displayName).font(.callout.weight(.semibold))
                        ForEach(check.evidence, id: \.self) { Text($0).font(.caption) }
                        Text("Checked \(check.checkedAt.shortStamp)").font(.caption2).foregroundStyle(.tertiary)
                    }
                } icon: {
                    Image(systemName: symbol(check.outcome)).foregroundStyle(color(check.outcome))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(color(check.outcome).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .padding(.leading, 34)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }

    private func baselineText(_ baseline: RecoveryBaseline) -> String {
        var text = "Baseline \(baseline.startedAt.shortStamp)"
        if let reading = baseline.lastReading { text += ": \(reading.percent)% via \(reading.sources?.summary ?? reading.origin.displayName)" }
        if let wait = step.suggestedWait {
            let elapsed = Date().timeIntervalSince(baseline.startedAt)
            if elapsed < wait {
                text += " · suggested wait: \(Duration.seconds(wait - elapsed).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))) more"
            }
        }
        return text
    }

    private func symbol(_ outcome: RecoveryCheckResult.Outcome) -> String {
        switch outcome {
        case .recovered: "checkmark.seal.fill"
        case .changed: "arrow.triangle.2.circlepath"
        case .noChange: "equal.circle"
        case .noNewData: "hourglass"
        }
    }

    private func color(_ outcome: RecoveryCheckResult.Outcome) -> Color {
        switch outcome {
        case .recovered: .green
        case .changed: .blue
        case .noChange: .orange
        case .noNewData: .gray
        }
    }
}
