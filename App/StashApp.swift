import SwiftUI

@main
struct StashApp: App {
    @State private var library: Library
    @State private var player: Player

    init() {
        let library = Library()
        _library = State(initialValue: library)
        _player = State(initialValue: Player(library: library))
    }

    var body: some Scene {
        WindowGroup {
            Shell()
                .followsAlbum(of: player)
                .stashTheme()
                .environment(library)
                .environment(player)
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
