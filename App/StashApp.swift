import StashKit
import SwiftUI

@main
struct StashApp: App {
    @State private var library: Library
    @State private var player: Player
    @State private var accounts: Accounts

    init() {
        let library = Library()
        _library = State(initialValue: library)
        _player = State(initialValue: Player(library: library))
        #if DEBUG
        _accounts = State(initialValue: DebugLaunch.accounts() ?? Accounts())
        #else
        _accounts = State(initialValue: Accounts())
        #endif
    }

    var body: some Scene {
        WindowGroup {
            Shell()
                .followsAlbum(of: player)
                .stashTheme()
                .environment(library)
                .environment(player)
                .environment(accounts)
                #if DEBUG
                .task { await DebugLaunch.run(library, player) }
                #endif
        }
    }
}

#if DEBUG
/// What the screenshots need: `-demo YES` imports the files in Documents/Demo and plays one from partway in.
@MainActor
enum DebugLaunch {
    /// `-accounts YES`: one account connected and one expired, without asking either service.
    static func accounts() -> Accounts? {
        guard UserDefaults.standard.bool(forKey: "accounts") else { return nil }
        struct Pretend: SignInStore {
            func read(_ name: String) -> Data? {
                Data(#"{"secret":"x","profile":{"id":"demo","name":"Demo"},"expired":\#(name == "youtubeMusic")}"#.utf8)
            }
            func save(_ data: Data, as name: String) {}
            func remove(_ name: String) {}
        }
        return Accounts(store: Pretend()) { _, _ in AccountProfile(id: "demo", name: "Demo") }
    }

    static func run(_ library: Library, _ player: Player) async {
        guard UserDefaults.standard.bool(forKey: "demo") else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: .documentsDirectory.appending(path: "Demo"), includingPropertiesForKeys: nil)) ?? []
        if library.tracks.isEmpty {
            await library.add(files.sorted { $0.lastPathComponent < $1.lastPathComponent })
            for t in library.tracks.prefix(2) { library.toggleLike(t.id) }
        }
        player.play(library.tracks, from: 1)
        player.seek(to: player.duration * 0.4)
        library.message = nil
    }
}
#endif
