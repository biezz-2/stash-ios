import StashKit
import SwiftUI

/// The app's frame: one navigation stack per tab, kept alive while another tab shows, over the tab bar.
struct Shell: View {
    @Environment(\.palette) private var palette
    @State private var tab: StashTab = Shell.firstTab
    /// Tabs opened so far: a tab is built the first time it shows.
    @State private var opened: Set<StashTab> = [Shell.firstTab]

    var body: some View {
        ZStack {
            Color(palette.background).ignoresSafeArea()
            ForEach(StashTab.allCases) { t in
                if opened.contains(t) || t == tab {
                    NavigationStack { TabRoot(tab: t) }
                        .opacity(t == tab ? 1 : 0)
                        .allowsHitTesting(t == tab)
                        .accessibilityHidden(t != tab)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { TabBar(selection: $tab) }
        .onChange(of: tab) { _, new in opened.insert(new) }
    }

    /// `-tab library` opens on that tab: the screenshots in CI use it.
    private static var firstTab: StashTab {
        UserDefaults.standard.string(forKey: "tab").flatMap(StashTab.init) ?? .home
    }
}

/// A tab's first page. Only the headers exist so far; each page is built from its Android screen in turn (docs/PLAN.md).
private struct TabRoot: View {
    let tab: StashTab
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if tab == .home {
                    Image("Wordmark").resizable().scaledToFit().frame(height: 37)
                        .accessibilityLabel("Stash")
                } else {
                    Text(tab.title).stashFont(.headline)
                }
            }
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}
