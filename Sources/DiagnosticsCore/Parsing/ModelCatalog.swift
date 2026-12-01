import Foundation

/// Apple model numbers, transcribed from Apple's "Identify your AirPods" page:
/// https://support.apple.com/en-us/109525 (page published 2026-09-25, read 2026-12-01).
///
/// macOS does NOT expose model numbers (A30xx) for AirPods. These values are only used to
/// check model numbers the user typed in from the printing on the parts. Apple's page does not
/// say which earbud number is left and which is right, so the catalog does not either.
public enum ModelCatalog {
    public struct Family: Sendable, Hashable {
        public let name: String
        public let earbudModels: Set<String>
        public let caseModels: Set<String>
    }

    public static let families: [Family] = [
        Family(name: "AirPods 4", earbudModels: ["A3050", "A3053", "A3054"], caseModels: ["A3058"]),
        Family(name: "AirPods 4 (Active Noise Cancellation)", earbudModels: ["A3055", "A3056", "A3057"], caseModels: ["A3059"]),
        Family(name: "AirPods Pro 2 (USB-C)", earbudModels: ["A3047", "A3048", "A3049"], caseModels: ["A2968"]),
        Family(name: "AirPods Pro 3", earbudModels: ["A3063", "A3064", "A3065"], caseModels: ["A3122"]),
    ]

    public static func family(forEarbud model: String) -> Family? {
        let normalized = normalize(model)
        return families.first { $0.earbudModels.contains(normalized) }
    }

    public static func family(forCase model: String) -> Family? {
        let normalized = normalize(model)
        return families.first { $0.caseModels.contains(normalized) }
    }

    public static func normalize(_ model: String) -> String {
        model.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    /// Product IDs observed together with a logged marketing name. Only entries that were seen
    /// live are listed; unknown IDs are reported as unknown rather than guessed.
    public static let knownProductIDs: [Int: String] = [
        0x201B: "AirPods 4 (Active Noise Cancellation)",
    ]

    public enum CompatibilityVerdict: Sendable, Equatable {
        /// All declared parts belong to one family.
        case sameFamily(String)
        /// Parts belong to different families.
        case mixedFamilies([String])
        /// At least one declared number is not in the catalog.
        case unknownModel([String])
        /// Nothing was declared.
        case notDeclared
    }

    public static func check(_ declared: DeclaredModels) -> CompatibilityVerdict {
        let parts: [(String, Family?)] = [
            (declared.left, declared.left.isEmpty ? nil : family(forEarbud: declared.left)),
            (declared.right, declared.right.isEmpty ? nil : family(forEarbud: declared.right)),
            (declared.chargingCase, declared.chargingCase.isEmpty ? nil : family(forCase: declared.chargingCase)),
        ].filter { !$0.0.trimmingCharacters(in: .whitespaces).isEmpty }

        guard !parts.isEmpty else { return .notDeclared }
        let unknown = parts.filter { $0.1 == nil }.map { normalize($0.0) }
        if !unknown.isEmpty { return .unknownModel(unknown) }
        let names = Set(parts.compactMap { $0.1?.name })
        if names.count == 1, let name = names.first { return .sameFamily(name) }
        return .mixedFamilies(names.sorted())
    }
}
