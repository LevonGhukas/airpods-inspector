import DiagnosticsCore
import SwiftUI

struct OvernightWatchView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Watch an earbud during a long charge").font(.title3.weight(.semibold))
                    Text("A deeply discharged earbud may need 12–24 hours of charging before it starts up again. The app checks every minute and notifies you the moment the earbud is heard over Bluetooth. It does not charge, reset or change anything; it only watches.")
                        .foregroundStyle(.secondary)
                }

                checklist

                HStack(spacing: 12) {
                    Picker("Earbud", selection: $model.watchComponent) {
                        Text(Component.left.displayName).tag(Component.left)
                        Text(Component.right.displayName).tag(Component.right)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                    .disabled(model.isWatching)

                    Button(model.isWatching ? "Stop watching" : "Start watching") {
                        model.isWatching ? model.stopWatch() : model.startWatch()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.isWatching ? .red : .accentColor)
                    .disabled(model.snapshot == nil)
                }

                if let watch = model.watch {
                    status(watch)
                    eventLog(watch)
                }
            }
            .padding(24)
        }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Before you start").font(.headline)
            item("bolt.fill", "Case connected to a wall charger or directly to the Mac (not a hub), with the earbud seated in it.")
            item("rectangle.portrait.and.arrow.right", "Case lid OPEN, close to the Mac. With the lid closed the case reports almost nothing, so a recovery would only be noticed when you open it. Charging continues with the lid open.")
            item("laptopcomputer", "Mac plugged in, lid open, this app running. The app prevents idle sleep while watching, but closing a MacBook's lid still puts it to sleep.")
            item("bell", "Allow notifications if macOS asks. When started with `swift run`, notifications appear under Script Editor.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
    }

    private func item(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text).font(.callout)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20)
        }
    }

    private func status(_ watch: OvernightWatch) -> some View {
        let outcome = watch.lastResult?.outcome
        return HStack(spacing: 16) {
            Image(systemName: watch.isRecovered ? "checkmark.seal.fill" : (model.isWatching ? "moon.zzz.fill" : "stop.circle"))
                .font(.system(size: 30))
                .foregroundStyle(watch.isRecovered ? .green : (model.isWatching ? .indigo : .secondary))
            VStack(alignment: .leading, spacing: 4) {
                Text(headline(watch, outcome)).font(.headline)
                Text("Started \(watch.startedAt.shortStamp) · \(Duration.seconds(Date().timeIntervalSince(watch.startedAt)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))) · \(watch.checks) checks")
                    .font(.callout).foregroundStyle(.secondary)
                Text(watch.lastDataAt.map { "Last data for this earbud: \($0.shortStamp)" } ?? "No data for this earbud yet. Is the case lid open near the Mac?")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .background((watch.isRecovered ? Color.green : Color.indigo).opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func headline(_ watch: OvernightWatch, _ outcome: RecoveryCheckResult.Outcome?) -> String {
        if watch.isRecovered { return "The \(watch.component.lowercaseName) is communicating again. Now try the reset (Recovery Assistant, step 4)." }
        if !model.isWatching { return "Watch stopped" }
        return switch outcome {
        case .changed: "Values changed, but no Bluetooth contact yet"
        case .noChange: "Watching. No change so far."
        case .noNewData, .none: "Watching. Waiting for data."
        case .recovered: "Recovered"
        }
    }

    private func eventLog(_ watch: OvernightWatch) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Log").font(.headline)
            ForEach(watch.events.reversed()) { event in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(event.time.formatted(date: .omitted, time: .shortened))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .frame(width: 70, alignment: .leading)
                    Text(event.text).font(.callout).textSelection(.enabled)
                }
            }
        }
    }
}
