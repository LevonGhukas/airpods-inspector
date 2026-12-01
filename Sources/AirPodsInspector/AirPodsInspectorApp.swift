import AppKit
import SwiftUI

@main
struct AirPodsInspectorApp: App {
    @State private var model = AppModel()

    init() {
        // Needed when launched with `swift run` (no .app bundle): show a Dock icon and a real window.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("AirPods Inspector") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 680)
                .task {
                    NSApplication.shared.activate()
                    await model.refresh()
                }
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await model.refresh() } }
                    .keyboardShortcut("r")
            }
        }
    }
}
