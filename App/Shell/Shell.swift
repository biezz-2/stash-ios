import StashKit
import SwiftUI

/// The app's frame: one navigation stack per tab, kept alive while another tab shows, under the mini player and the tab bar.
struct Shell: View {
    @Environment(\.palette) private var palette
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab: StashTab = Shell.firstTab
    /// Tabs opened so far: a tab is built the first time it shows.
    @State private var opened: Set<StashTab> = [Shell.firstTab]
    @State private var playerOpen = Shell.firstSheet == "player"
    @State private var queueOpen = false

    var body: some View {
        let playing = player.current != nil
        ZStack(alignment: .bottom) {
            Color(palette.background).ignoresSafeArea()
            ForEach(StashTab.allCases) { t in
                if opened.contains(t) || t == tab {
                    NavigationStack { TabRoot(tab: t, openTab: { tab = $0 }) }
                        .opacity(t == tab ? 1 : 0)
                        .allowsHitTesting(t == tab)
                        .accessibilityHidden(t != tab)
                }
            }
            .environment(\.bottomChrome, TabBar.height + (playing ? MiniPlayer.height + MiniPlayer.margin : 0))
            VStack(spacing: 0) {
                if let message = library.message { Notice(message: message) { library.message = nil } }
                if playing {
                    MiniPlayer(open: { playerOpen = true }, openQueue: { queueOpen = true })
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                TabBar(selection: $tab)
            }
            .animation(.easeOut(duration: 0.25), value: playing)
            .animation(.easeOut(duration: 0.2), value: library.message)
            if playerOpen, playing {
                NowPlaying(close: { playerOpen = false }, openQueue: { queueOpen = true })
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    .zIndex(1)
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0), value: playerOpen)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onChange(of: tab) { _, new in opened.insert(new) }
        .onChange(of: playing) { _, now in
            if !now { playerOpen = false; queueOpen = false } else if Shell.firstSheet == "queue" { queueOpen = true }
        }
        .sheet(isPresented: $queueOpen) { QueueSheet().followsAlbum(of: player).stashTheme() }
    }

    /// `-tab library -sheet player` opens there: the screenshots in CI use it.
    private static var firstTab: StashTab {
        UserDefaults.standard.string(forKey: "tab").flatMap(StashTab.init) ?? .home
    }
    private static var firstSheet: String? { UserDefaults.standard.string(forKey: "sheet") }
}

private struct BottomChromeKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    /// How much of a page's bottom the mini player and the tab bar cover.
    var bottomChrome: CGFloat {
        get { self[BottomChromeKey.self] }
        set { self[BottomChromeKey.self] = newValue }
    }
}

private struct ClearsChrome: ViewModifier {
    @Environment(\.bottomChrome) private var height
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: height) }
    }
}

extension View {
    /// Lets a page scroll clear of the mini player and the tab bar.
    func clearsChrome() -> some View { modifier(ClearsChrome()) }
}

/// A line about what just happened; a tap or four seconds puts it away.
private struct Notice: View {
    let message: String
    let dismiss: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Text(message)
            .stashFont(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
            .padding(8)
            .onTapGesture(perform: dismiss)
            .transition(.opacity)
            .task(id: message) {
                UIAccessibility.post(notification: .announcement, argument: message)
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { dismiss() }
            }
    }
}

/// A tab's first page. The ones with only a header are still to be built from their Android screens (docs/PLAN.md).
private struct TabRoot: View {
    let tab: StashTab
    let openTab: (StashTab) -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Group {
            switch tab {
            case .library: LibraryPage(openTab: openTab)
            case .search: SearchPage()
            case .sync: SyncPage()
            case .settings: SettingsPage()
            default: header
            }
        }
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if tab == .home {
                    Image("Wordmark").resizable().scaledToFit().frame(height: 37)
                        .foregroundStyle(album.isPlaying ? album.ink : Color(palette.text))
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
    }
}
