// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AirPodsInspector",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AirPodsInspector", targets: ["AirPodsInspector"]),
        .executable(name: "airpods-inspector-cli", targets: ["AirPodsInspectorCLI"]),
        .library(name: "DiagnosticsCore", targets: ["DiagnosticsCore"]),
    ],
    targets: [
        // Everything testable lives here: models, parsers, adapters, rule engine, recovery checks, export.
        .target(
            name: "DiagnosticsCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOBluetooth"),
            ]
        ),
        // SwiftUI dashboard.
        .executableTarget(
            name: "AirPodsInspector",
            dependencies: ["DiagnosticsCore"]
        ),
        // Headless command-line front end (same engine, useful for scripting and bug reports).
        .executableTarget(
            name: "AirPodsInspectorCLI",
            dependencies: ["DiagnosticsCore"]
        ),
        .testTarget(
            name: "DiagnosticsCoreTests",
            dependencies: ["DiagnosticsCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
