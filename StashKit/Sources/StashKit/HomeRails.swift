import Foundation

/// Home's rails of a service's mixes, in the order shown (Android's MixRail).
public enum MixRail: String, CaseIterable, Hashable, Identifiable, Sendable {
    case madeForYou, radios, moodDecades

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .madeForYou: "Made for you"
        case .radios: "Radios"
        case .moodDecades: "Mood & decades"
        }
    }

    private static let madeForYouNames: Set<String> = [
        "discover weekly", "release radar", "on repeat", "repeat rewind", "daylist", "time capsule",
        "my supermix", "discover mix", "replay mix", "archive mix", "new release mix",
    ]

    /// Which rail a mix with this name sits on: a radio beats the made-for-you set, and what is neither is a mood or a decade.
    public static func of(name: String) -> MixRail {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if name.hasSuffix("radio") { return .radios }
        if madeForYouNames.contains(name) { return .madeForYou }
        for start in ["daily mix", "my mix"] where name.hasPrefix(start) {
            let number = name.dropFirst(start.count).trimmingCharacters(in: .whitespaces)
            if !number.isEmpty, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber) { return .madeForYou }
        }
        return .moodDecades
    }
}

extension Playlist {
    /// The rail of Home it sits on, when it is a mix.
    public var rail: MixRail? { kind == .mix ? MixRail.of(name: name) : nil }
}
