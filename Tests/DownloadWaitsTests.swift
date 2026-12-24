import StashKit
import XCTest
@testable import Stash

/// Stash's Tidal, YouTube and the files' own servers, by song: each says its problems in turn, and then gives what it was asked for.
private actor Pretend {
    enum Place: String { case find, sound, youtube, file }
    private var problems: [String: [any Error]] = [:]
    private var forGood: [Place: any Error] = [:]
    private var lacks = Set<String>()
    private var waits = false
    private(set) var asked: [String] = []

    func fail(_ place: Place, _ song: String, _ errors: [any Error]) { problems["\(place) \(song)"] = errors }
    func fail(_ place: Place, forGood error: (any Error)?) { forGood[place] = error }
    /// Tidal doesn't have it.
    func lack(_ song: String) { lacks.insert(song) }
    func set(waits: Bool) { self.waits = waits }
    func count(_ place: Place, _ song: String? = nil) -> Int {
        let key = "\(place) \(song ?? "")"
        return asked.filter { song == nil ? $0.hasPrefix(key) : $0 == key }.count
    }

    private func ask(_ place: Place, _ song: String) throws {
        let key = "\(place) \(song)"
        asked.append(key)
        if let error = forGood[place] { throw error }
        if let first = problems[key]?.first {
            problems[key]?.removeFirst()
            throw first
        }
    }

    func find(_ song: RemoteTrack) throws -> TidalTrack? {
        try ask(.find, song.id)
        return lacks.contains(song.id) ? nil : TidalTrack(id: "td:" + song.id, song: song, best: "lossless")
    }

    func sound(_ track: String) throws -> TidalSound {
        let song = String(track.dropFirst(3))
        try ask(.sound, song)
        return TidalSound(url: URL(string: "https://stash.invalid/hires.flac?\(song)")!, inPieces: false, codec: "flac")
    }

    func youtube(_ song: SyncedSong) throws -> SoundFile {
        try ask(.youtube, song.song.id)
        return SoundFile(url: URL(string: "https://stash.invalid/fragments.m4a?\(song.song.id)")!, length: nil)
    }

    func file(_ request: URLRequest, _ progress: @Sendable (Double) async -> Void) async throws -> URL {
        let url = request.url!
        // Only Tidal's files break off: YouTube's come from somewhere else.
        if url.lastPathComponent == "hires.flac" { try ask(.file, url.query ?? "") }
        await progress(0.5)
        while waits { try await Task.sleep(for: .milliseconds(10)) }
        let copy = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(url.pathExtension)")
        try FileManager.default.copyItem(at: DownloadWaitsTests.sample(url.lastPathComponent), to: copy)
        return copy
    }
}

/// What the downloads do while YouTube asks to wait, Stash's server can't be reached, or the phone is on mobile data.
@MainActor
final class DownloadWaitsTests: XCTestCase {
    private var library: Library!
    private var defaults: UserDefaults!
    private var pretend: Pretend!

    nonisolated static func sample(_ name: String) throws -> URL { try XCTUnwrap(Bundle(for: DownloadWaitsTests.self).url(forResource: name, withExtension: nil)) }

    override func setUp() async throws {
        library = Library(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        defaults = UserDefaults(suiteName: "download-waits-tests")
        defaults.removePersistentDomain(forName: "download-waits-tests")
        pretend = Pretend()
    }

    /// Without [tidal]: a listener who chose YouTube, or a build without Stash's Tidal.
    private func downloads(tidal: Bool = true, fallback: Bool = true) -> Downloads {
        let pretend = pretend!
        let source = Lossless(find: { try await pretend.find($0) }, sound: { track, _ in try await pretend.sound(track) }, pieces: { _ in "" }, allowance: { _ in nil })
        let settings = DownloadSettings(source: tidal ? source : nil, defaults: defaults)
        settings.choice.youtubeFallback = fallback
        return Downloads(library: library, defaults: defaults, settings: settings, sound: { try await pretend.youtube($0) },
                         fetch: { try await pretend.file($0, $1) }, watchesNetwork: false)
    }

    private func songs(_ ids: [String]) -> [RemoteTrack] {
        ids.map { RemoteTrack(id: $0, title: "Song " + $0, artists: ["Ann"], album: "Record", durationMs: 3_000) }
    }

    private func wait(for what: String, _ met: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !(await met()) {
            guard Date() < end else { return XCTFail("Waited 30 s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Picks the songs, and waits until nothing more comes in now.
    private func pick(_ ids: [String], _ downloads: Downloads) async throws {
        let before = downloads.changes
        downloads.pick(songs(ids))
        try await wait(for: "the songs to be in the queue") { downloads.changes > before }
        // The queue starts right after that.
        try await Task.sleep(for: .milliseconds(50))
        await downloads.finish()
    }

    private var here: [String: String] { Dictionary(library.tracks.map { ($0.title, $0.format) }, uniquingKeysWith: { a, _ in a }) }
    private func reasons(_ downloads: Downloads) -> [String] { downloads.ended.compactMap { if case .failed(let why) = $0.state { why } else { nil } } }
    private func isWaitingForYouTube(_ downloads: Downloads) -> Bool { if case .youtube = downloads.hold { true } else { false } }

    // MARK: YouTube

    func testASongYouTubeRefusesHoldsUpNoOtherAndFailsInTheEnd() async throws {
        await pretend.fail(.youtube, "a", [SoundProblem.botCheck, SoundProblem.botCheck, SoundProblem.botCheck])
        await pretend.set(waits: true)
        let downloads = downloads(tidal: false)
        downloads.pick(songs(["a", "b", "c", "d"]))
        // "a" was refused, and the other three are under way all the same.
        try await wait(for: "the others to be under way") { downloads.active.filter { $0.progress == 0.5 }.map(\.item.song.song.id).sorted() == ["b", "c", "d"] }
        XCTAssertNil(downloads.hold)
        await pretend.set(waits: false)
        await downloads.finish()
        XCTAssertEqual(here, ["Song b": "AAC", "Song c": "AAC", "Song d": "AAC"])
        XCTAssertTrue(isWaitingForYouTube(downloads), "\(String(describing: downloads.hold))")
        XCTAssertTrue(downloads.summary.hasPrefix("1 waiting · YouTube asked us to wait · Trying again at "), downloads.summary)
        XCTAssertEqual(downloads.failedCount, 0)
        var asked = await pretend.asked
        XCTAssertEqual(asked.sorted(), ["youtube a", "youtube b", "youtube c", "youtube d"], "nothing was stopped and started over")

        // Opening the app doesn't ask again before its time, and a new song doesn't wait for this one.
        downloads.start()
        await downloads.finish()
        try await pick(["e"], downloads)
        XCTAssertEqual(here["Song e"], "AAC")
        XCTAssertTrue(isWaitingForYouTube(downloads))
        asked = await pretend.asked
        XCTAssertEqual(asked.filter { $0 == "youtube a" }.count, 1)

        downloads.resume()
        await downloads.finish()
        XCTAssertTrue(isWaitingForYouTube(downloads))
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(reasons(downloads), ["YouTube asked us to wait. Try again later."])
        XCTAssertNil(downloads.hold)
        XCTAssertEqual(downloads.waitingCount, 0)

        downloads.retry()
        try await wait(for: "the song to come in after all") { library.tracks.count == 5 }
    }

    func testSongsTidalHasGoOnWhileYouTubeAsksToWait() async throws {
        await pretend.lack("a")
        await pretend.lack("c")
        await pretend.fail(.youtube, forGood: SoundProblem.busy)
        let downloads = downloads()
        try await pick(["a", "b", "c", "d", "e"], downloads)
        XCTAssertEqual(here, ["Song b": "FLAC", "Song d": "FLAC", "Song e": "FLAC"])
        XCTAssertTrue(isWaitingForYouTube(downloads))
        XCTAssertEqual(downloads.waitingCount, 2)

        // However often that is, a song isn't given up that YouTube wasn't really asked for; and Tidal isn't asked for it again.
        for _ in 0..<4 {
            downloads.resume()
            await downloads.finish()
        }
        XCTAssertEqual(downloads.failedCount, 0)
        let found = await pretend.count(.find, "a")
        XCTAssertEqual(found, 1)
        await pretend.fail(.youtube, forGood: nil)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(here["Song a"], "AAC")
        XCTAssertEqual(here["Song c"], "AAC")
        XCTAssertNil(downloads.hold)
    }

    /// With nothing but YouTube to ask, a long queue isn't gone through for nothing.
    func testAllWaitWhenOnlyYouTubeCouldGiveThem() async throws {
        await pretend.fail(.youtube, forGood: SoundProblem.busy)
        let downloads = downloads(tidal: false)
        try await pick((1...40).map { "s\($0)" }, downloads)
        XCTAssertTrue(isWaitingForYouTube(downloads))
        XCTAssertEqual(downloads.waitingCount, 40)
        let asked = await pretend.count(.youtube)
        XCTAssertLessThanOrEqual(asked, 3)
    }

    // MARK: Stash's server

    func testAShortBreakOfStashsServerStillEndsInLossless() async throws {
        await pretend.fail(.find, "a", [URLError(.cannotConnectToHost)])
        await pretend.fail(.sound, "a", [ServiceProblem.refused(500)])
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "FLAC"])
        let asked = await pretend.count(.youtube)
        XCTAssertEqual(asked, 0)
    }

    func testWhileStashsServerIsAwaySongsComeFromYouTube() async throws {
        await pretend.fail(.find, forGood: URLError(.cannotFindHost))
        let downloads = downloads()
        try await pick(["a", "b"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC", "Song b": "AAC"], "\(reasons(downloads))")
        var asked = await pretend.count(.find, "a")
        XCTAssertGreaterThan(asked, 1, "not at the first hiccup")

        // It has been away for a while now: the next song asks it once.
        try await pick(["c"], downloads)
        XCTAssertEqual(here["Song c"], "AAC")
        asked = await pretend.count(.find, "c")
        XCTAssertEqual(asked, 1)
        // And it is asked, so songs are lossless again as soon as it is back.
        await pretend.fail(.find, forGood: nil)
        try await pick(["d"], downloads)
        XCTAssertEqual(here["Song d"], "FLAC")
        XCTAssertEqual(downloads.failedCount, 0)
    }

    func testStashsServerInTroubleEndsInYouTubeToo() async throws {
        await pretend.fail(.sound, forGood: ServiceProblem.refused(520))
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC"], "\(reasons(downloads))")
    }

    /// Each time Tidal says where a song's sound is, the day's allowance is one less.
    func testADownloadThatKeepsBreakingOffCountsLittleAndEndsInYouTube() async throws {
        await pretend.fail(.file, forGood: URLError(.networkConnectionLost))
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(here, ["Song a": "AAC"], "\(reasons(downloads))")
        let (tries, counted) = (await pretend.count(.file), await pretend.count(.sound))
        XCTAssertEqual(tries, 4)
        XCTAssertEqual(counted, 2)
    }

    func testWithoutYouTubeStashsServerIsToBlame() async throws {
        await pretend.fail(.find, forGood: ServiceProblem.refused(500))
        let downloads = downloads(fallback: false)
        try await pick(["a"], downloads)
        XCTAssertEqual(reasons(downloads), ["Tidal downloads aren't available right now"])
        let asked = await pretend.count(.youtube)
        XCTAssertEqual(asked, 0)
    }

    func testOfflineIsNotStashsServerBeingAway() async throws {
        await pretend.fail(.find, forGood: URLError(.notConnectedToInternet))
        let downloads = downloads()
        try await pick(["a"], downloads)
        XCTAssertEqual(downloads.hold, .connection)
        XCTAssertEqual(downloads.waitingCount, 1)
        let asked = await pretend.count(.youtube)
        XCTAssertEqual(asked, 0)
    }

    // MARK: Mobile data

    func testASongPickedOnMobileDataSaysWhyItWaitsAndCanComeInNow() async throws {
        let downloads = downloads()
        XCTAssertFalse(downloads.hasAny)
        downloads.changed(to: .metered)
        try await pick(["a", "b"], downloads)
        XCTAssertEqual(library.message, "Waiting for Wi-Fi. To download now, open Downloads in the Sync tab.")
        XCTAssertTrue(downloads.hasAny, "the Sync tab shows the way there, with or without an account")
        XCTAssertEqual(downloads.held, "Waiting for Wi-Fi", "what an album's button says")
        XCTAssertEqual(library.tracks.count, 0)
        downloads.resume()
        await downloads.finish()
        XCTAssertEqual(library.tracks.count, 2)
        XCTAssertNil(downloads.held)

        library.message = nil
        downloads.changed(to: .free)
        try await pick(["c"], downloads)
        XCTAssertNil(library.message, "nothing to explain")
        downloads.pause()
        downloads.pick(songs(["d"]))
        try await wait(for: "the notice") { library.message != nil }
        XCTAssertEqual(library.message, "Paused. See Downloads in the Sync tab.")
    }
}
