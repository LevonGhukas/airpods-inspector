import DiagnosticsCore
import SwiftUI

struct ContactTestView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Does the case detect the earbud?").font(.title3.weight(.semibold))
                    Text("The case reads each earbud through its two charging contacts. This test checks whether a value appears within seconds of putting the earbud in, and whether the earbud's own Bluetooth radio starts. That separates a contact or case problem from a fault inside the earbud. You move the earbuds; the app only listens.")
                        .foregroundStyle(.secondary)
                }

                if let test = model.contactTest {
                    if let result = model.contactTestResult {
                        resultCard(result)
                        Button("Run again") {
                            model.cancelContactTest()
                        }
                    } else if test.isFinished {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Reading the last events and analysing…")
                        }
                    } else {
                        runningSteps(test)
                    }
                } else {
                    HStack(spacing: 12) {
                        Picker("Earbud to test", selection: $model.contactTestComponent) {
                            Text(Component.left.displayName).tag(Component.left)
                            Text(Component.right.displayName).tag(Component.right)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                        Button("Start test") { model.startContactTest() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.snapshot == nil)
                    }
                    Text("Takes about 2 minutes. Keep the case right next to the Mac and watch its status light at each step.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(24)
        }
    }

    private func runningSteps(_ test: ContactTest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(test.steps) { step in
                ContactStepRow(test: test, step: step)
            }
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }

    private func resultCard(_ result: ContactTestResult) -> some View {
        let color: Color = switch result.verdict {
        case .budResponding: .green
        case .detectedButSilent: .orange
        case .notDetected: .red
        case .inconclusive: .gray
        }
        return VStack(alignment: .leading, spacing: 10) {
            Label(result.title, systemImage: symbol(result.verdict))
                .font(.title3.weight(.semibold))
                .foregroundStyle(color)
            Text(result.explanation).textSelection(.enabled)
            Text("EVIDENCE").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(result.evidence, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                    Text(line).textSelection(.enabled)
                }
                .font(.callout)
            }
            Text("Completed \(result.completedAt.shortStamp)").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.3)))
    }

    private func symbol(_ verdict: ContactTestResult.Verdict) -> String {
        switch verdict {
        case .budResponding: "checkmark.seal.fill"
        case .detectedButSilent: "bolt.horizontal.circle.fill"
        case .notDetected: "bolt.slash.circle.fill"
        case .inconclusive: "questionmark.circle.fill"
        }
    }
}

/// One step of the running test. A separate view keeps each expression small for the type checker.
private struct ContactStepRow: View {
    @Environment(AppModel.self) private var model
    let test: ContactTest
    let step: ContactTestStep

    private var isCurrent: Bool { step.id == test.currentStep }
    private var isDone: Bool { step.id < test.currentStep }
    private var isVisible: Bool { isCurrent || isDone }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon
            VStack(alignment: .leading, spacing: 6) {
                Text("\(step.id + 1). \(step.title)").font(.headline)
                if isVisible {
                    Text(step.instruction).font(.callout)
                }
                if isVisible && step.id < test.steps.count - 1 {
                    lightPicker
                }
                if isCurrent {
                    elapsedLabel
                    controls
                }
            }
        }
        .opacity(isVisible ? 1 : 0.5)
    }

    private var statusIcon: some View {
        let name = isDone ? "checkmark.circle.fill" : (isCurrent ? "circle.inset.filled" : "circle")
        let color: Color = isDone ? .green : (isCurrent ? .accentColor : .secondary)
        return Image(systemName: name).foregroundStyle(color).font(.title3)
    }

    private var lightPicker: some View {
        let selection = Binding<CaseLight>(
            get: { test.lights[step.id] ?? .notNoted },
            set: { model.setContactLight(step: step.id, $0) })
        return Picker("Case light", selection: selection) {
            ForEach(CaseLight.allCases) { light in
                Text(light.displayName).tag(light)
            }
        }
        .frame(maxWidth: 260)
    }

    // `SwiftUI.` is needed: this app has its own view named TimelineView (the battery chart).
    private var elapsedLabel: some View {
        let start = test.stepStarts[step.id]
        return SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = Int(context.date.timeIntervalSince(start))
            Text("\(elapsed) s in this step" + (elapsed < 20 ? ". Wait until about 20 s" : ""))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack {
            Button(test.isLastStep ? "Finish" : "Next step") { model.advanceContactTest() }
                .buttonStyle(.borderedProminent)
            Button("Cancel", role: .cancel) { model.cancelContactTest() }
        }
    }
}
