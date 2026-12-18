import SwiftUI

/// The five tabs, in Android's order (TopLevelDestination.kt).
enum StashTab: String, CaseIterable, Identifiable {
    case home, library, search, sync, settings

    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .library: "Library"
        case .search: "Search"
        case .sync: "Sync"
        case .settings: "Settings"
        }
    }
    var icon: String { "Tab" + rawValue.capitalized }
}
