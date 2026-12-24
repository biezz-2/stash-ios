import StashKit
import XCTest
@testable import Stash

private actor PretendLibrary: MusicService {
    private var isOut = false, waits = false
    private(set) var read: [String] = []
    func set(isOut: Bool) { self.isOut = isOut }
    func set(waits: Bool) { self.waits = waits }

    func profile() throws -> AccountProfile { AccountProfile(id: "a", name: "A") }
    func playlists() throws -> Remote<RemotePlaylist> {
        if isOut { throw ServiceProblem.signedOut }
        return Remote(["p", "q"].map { RemotePlaylist(id: $0, name: $0, count: 9) }, isComplete: true)
    }
    func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
    func likedSongs() -> Remote<RemoteTrack> { Remote([RemoteTrack(id: "l", title: "L", artists: ["A"], durationMs: 200_000)], isComplete: true) }
    func tracks(of playlist: String) async throws -> Remote<RemoteTrack> {
        read.append(playlist)
        while waits { try await Task.sleep(for: .milliseconds(10)) }
        return Remote([RemoteTrack(id: "s" + playlist, title: "S", artists: ["A"], album: "", artURL: nil, durationMs: 1, explicit: nil)], isComplete: true)
    }
}

private struct NoSignIns: SignInStore {
    func read(_ name: String) -> Data? { nil }
    func save(_ data: Data, as name: String) {}
    func remove(_ name: String) {}
}

@MainActor
final class SyncModelTests: XCTestCase {
    private var service: PretendLibrary!
    private var folder: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        service = PretendLibrary()
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "sync-tests")
        defaults.removePersistentDomain(forName: "sync-tests")
    }

    private func model(wifi: Bool = true) -> SyncModel {
        let accounts = Accounts(store: NoSignIns(), defaults: defaults) { _, _ in AccountProfile(id: "a", name: "A") }
        let service = service!
        return SyncModel(folder: folder, accounts: accounts, defaults: defaults, client: { $0 == .spotify ? service : nil }, isOnWifi: { wifi })
    }

    private func id(_ ref: String, _ m: SyncModel) throws -> Int64 { try XCTUnwrap(m.playlists.first { $0.ref == ref }).id }

    func testASyncThenAPickReadsItsSongsAndSurvivesARestart() async throws {
        let m = model()
        XCTAssertNil(m.lastSync)
        m.start()
        XCTAssertTrue(m.isSyncing)
        await m.finish()
        XCTAssertFalse(m.isSyncing)
        XCTAssertNotNil(m.lastSync)
        XCTAssertEqual(m.playlists.map(\.ref), ["liked", "p", "q"])
        XCTAssertEqual(m.picked, [])
        let q = try id("q", m)
        await m.pick([q], true)
        await m.finish()
        XCTAssertEqual(m.picked.map(\.count), [1])
        let read = await service.read
        XCTAssertEqual(read, ["q"])

        let again = model()
        await again.load()
        XCTAssertEqual(again.picked.map(\.ref), ["q"])
        XCTAssertEqual(again.lastSync?.timeIntervalSince1970 ?? 0, m.lastSync?.timeIntervalSince1970 ?? 1, accuracy: 0.01)
        let songs = await again.songs(in: q)
        XCTAssertEqual(songs.map(\.song.id), ["sq"])
    }

    /// Library's Liked list shows them.
    func testAServicesLikedSongsAreKnownOnceTheyAreHere() async throws {
        let path = folder.appending(path: "library.db").path(percentEncoded: false), m = model()
        m.start()
        await m.finish()
        await m.pick([try id("liked", m)], true)
        await m.finish()
        XCTAssertEqual(m.picked.map(\.count), [1])
        XCTAssertEqual(m.serviceLikes, [])
        let track = try LibraryStore(path: path).add(Track(title: "L", artist: "A", durationMs: 200_000, fileName: "l.m4a", format: "AAC"))
        // Found on this phone, instead of downloaded.
        let next = try await DownloadQueue(path: path).next()
        XCTAssertNil(next)
        await m.load()
        XCTAssertEqual(m.serviceLikes, [track.id])
    }

    func testPickingWhileOneIsBeingRead() async throws {
        let m = model()
        m.start()
        await m.finish()
        await service.set(waits: true)
        let p = try id("p", m), q = try id("q", m)
        await m.pick([p], true)
        XCTAssertTrue(m.isSyncing)
        await m.pick([q], true)
        await service.set(waits: false)
        for _ in 0..<200 where m.isSyncing || m.picked.contains(where: { $0.syncedAt == nil }) { try await Task.sleep(for: .milliseconds(20)) }
        let read = await service.read
        XCTAssertEqual(read, ["p", "q"])
        XCTAssertEqual(m.picked.map(\.count), [1, 1])
    }

    func testStoppingAndARefusedSignIn() async throws {
        let m = model()
        m.start()
        m.stop()
        await m.finish()
        XCTAssertFalse(m.isSyncing)
        XCTAssertNil(m.lastSync)
        XCTAssertNil(m.trouble)
        var outcomes = await m.history().map(\.outcome)
        XCTAssertEqual(outcomes, [.stopped])
        await service.set(isOut: true)
        m.start()
        await m.finish()
        XCTAssertNil(m.lastSync)
        XCTAssertTrue(m.trouble?.contains("Spotify") == true)
        outcomes = await m.history().map(\.outcome)
        XCTAssertEqual(outcomes, [.failed, .stopped])
    }

    func testAMissedAutoSyncRunsOnceWhenTheAppOpens() async throws {
        let tomorrow = Date() + 86_400
        let offline = model(wifi: false)
        await offline.catchUp(at: tomorrow)
        XCTAssertFalse(offline.isSyncing, "it's off")
        offline.schedule.isOn = true
        await offline.catchUp(at: tomorrow)
        XCTAssertFalse(offline.isSyncing, "Wi-Fi only")
        // The schedule is there after a restart.
        let m = model()
        XCTAssertTrue(m.schedule.isOn)
        await m.catchUp(at: tomorrow)
        XCTAssertTrue(m.isSyncing)
        await m.finish()
        let runs = await m.history()
        XCTAssertEqual(runs.map(\.outcome), [.done])
        XCTAssertEqual(runs.first?.playlists, 2)
        await m.catchUp(at: Date())
        XCTAssertFalse(m.isSyncing, "it has been done")
    }
}
