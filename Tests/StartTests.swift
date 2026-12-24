import StashKit
import XCTest
@testable import Stash

/// A start that can't read what Stash keeps, as one before the phone's first unlock after a restart, and what is opened later.
@MainActor
final class StartTests: XCTestCase {
    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }

    private let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "start-tests")
        defaults.removePersistentDomain(forName: "start-tests")
    }

    private func sync() -> SyncModel {
        let accounts = Accounts(store: NoSignIns(), isFresh: false) { _, _ in throw ServiceProblem.unreadable }
        return SyncModel(folder: folder, accounts: accounts, defaults: defaults, client: { $0 == .spotify ? PretendService(service: $0, isSlow: false) : nil })
    }

    private func set(_ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder.appending(path: "library.db").path(percentEncoded: false))
    }

    func testWhatCouldntBeOpenedAtTheStartIsOpenedLater() async throws {
        do {
            let library = Library(folder: folder), player = Player(library: library), sync = sync()
            XCTAssertTrue(library.isNew)
            XCTAssertFalse(library.open(), "it is open")
            await library.add([try XCTUnwrap(Bundle(for: Self.self).url(forResource: "tagged.flac", withExtension: nil))])
            player.play(library.tracks)
            player.pause()
            sync.schedule.isOn = true
            sync.start()
            await sync.finish()
            XCTAssertFalse(sync.playlists.isEmpty)
        }
        // The settings can't be read either then: they look as if there were none.
        let kept = defaults.dictionaryRepresentation().filter { ["schedule", "lastSync"].contains($0.key) }
        XCTAssertEqual(kept.count, 2)
        for key in kept.keys { defaults.removeObject(forKey: key) }
        try set(0)

        let library = Library(folder: folder), player = Player(library: library), sync = sync()
        let settings = DownloadSettings(source: nil, defaults: defaults)
        let search = Search(catalog: .youTube(send: { _ in throw URLError(.notConnectedToInternet) }), defaults: defaults)
        let downloads = Downloads(library: library, defaults: defaults, settings: settings, watchesNetwork: false)
        await sync.load()
        XCTAssertFalse(library.isNew, "it is there, and only can't be read")
        XCTAssertNotNil(library.message)
        XCTAssertEqual(library.tracks.count, 0)
        XCTAssertNotNil(sync.trouble)
        // Nothing has changed yet.
        XCTAssertFalse(library.open())
        sync.open()
        XCTAssertFalse(sync.schedule.isOn)

        try set(0o644)
        for (key, value) in kept { defaults.set(value, forKey: key) }
        defaults.set(true, forKey: "downloadsPaused")
        defaults.set("aac", forKey: "downloadQuality")
        defaults.set(["marlow vane"], forKey: "recentSearches")
        XCTAssertTrue(library.open())
        sync.open()
        downloads.open()
        settings.read()
        search.read()
        player.restore()
        XCTAssertNil(library.message)
        XCTAssertEqual(library.tracks.map(\.title), ["Flac Song"])
        XCTAssertEqual(player.current?.title, "Flac Song")
        XCTAssertTrue(sync.schedule.isOn)
        XCTAssertNotNil(sync.lastSync)
        XCTAssertNil(sync.trouble)
        for _ in 0..<200 where sync.playlists.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(sync.playlists.isEmpty)
        XCTAssertEqual(downloads.hold, .paused)
        XCTAssertEqual(settings.choice.quality, .aac)
        XCTAssertEqual(search.recents, ["marlow vane"])
        // The queue works: it is read, and has nothing to say.
        let before = downloads.changes
        downloads.refresh()
        for _ in 0..<200 where downloads.changes == before { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(downloads.changes, before)
        XCTAssertNil(library.message)
    }
}
