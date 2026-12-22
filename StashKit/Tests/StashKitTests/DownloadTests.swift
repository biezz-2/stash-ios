import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// YouTube, answering as the test says: by app name for the player, "search" for a search, "file" for the sound's last byte.
private actor FakeYouTube {
    var answers: [String: (Int, String)] = [:]
    private(set) var asked: [String] = []
    private(set) var bodies: [JSON] = []
    func set(_ key: String, _ body: String) { answers[key] = (200, body) }
    func set(_ key: String, _ status: Int, _ body: String) { answers[key] = (status, body) }
    func clear() { asked = []; bodies = [] }

    func answer(_ r: URLRequest) throws -> (Data, HTTPURLResponse) {
        let body = r.httpBody.flatMap { JSON($0) }
        if let body { bodies.append(body) }
        let client = body?["context"]?["client"]
        let key = r.url!.path.hasSuffix("search") ? (body?["params"] == nil ? "search all" : "search")
            : r.url!.path.hasSuffix("player") ? (client?["clientName"]?.text ?? "") : "file"
        asked.append(key)
        guard let (status, text) = answers[key] else { throw URLError(.badServerResponse) }
        return (Data(text.utf8), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

final class YouTubeSoundTests: XCTestCase {
    private let youtube = FakeYouTube()
    private func sound(now: @escaping @Sendable () -> Date = { Date() }) -> YouTubeSound { YouTubeSound(send: { [youtube] in try await youtube.answer($0) }, now: now) }

    /// A recorded piece of a search, put back where YouTube has it: a "Songs" shelf, or a section for each row.
    private func recorded(_ name: String) throws -> String {
        let text = try String(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")), encoding: .utf8)
        let sections = text.hasPrefix("[") ? text : #"[{"musicShelfRenderer":\#(text)}]"#
        return #"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":\#(sections)}}}}]}}}"#
    }
    private func wanted(_ title: String, _ artist: String, _ ms: Int = 0, service: String = "spotify", id: String = "s") -> SyncedSong {
        SyncedSong(id: 1, service: service, song: RemoteTrack(id: id, title: title, artists: [artist], durationMs: ms), trackID: nil)
    }
    private static func playable(_ url: String) -> String {
        """
        {"responseContext":{"visitorData":"V1"},"playabilityStatus":{"status":"OK"},"streamingData":{"adaptiveFormats":[
         {"mimeType":"audio/webm; codecs=\\"opus\\"","bitrate":160000,"url":"https://v.example/opus"},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.5\\"","bitrate":50000,"url":"https://v.example/low"},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":190000,"url":"https://v.example/drc","isDrc":true},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":180000,"url":"https://v.example/dub","audioTrack":{"audioIsDefault":false}},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":170000},
         {"mimeType":"audio/mp4; codecs=\\"mp4a.40.2\\"","bitrate":130000,"url":"\(url)","contentLength":"1000"}]}}
        """
    }
    private static func refused(_ status: String, _ why: String) -> String { #"{"playabilityStatus":{"status":"\#(status)","reason":"\#(why)"}}"# }

    func testRecordedSearchesAreRead() throws {
        func read(_ name: String) throws -> [RemoteTrack] { YouTubeSound.songs(try XCTUnwrap(JSON(Data(recorded(name).utf8)))) }
        let shelf = try read("search_songs_shelf_live")
        XCTAssertEqual(shelf.map(\.id), ["Ba1mzFtR_Zk", "jXX93PprOMQ", "-fKJLtBYCAo", "JRW5TbVApFw", "L3HuPWCaIrU"])
        XCTAssertEqual(shelf.map(\.artists), [["Insaneintherainmusic"], ["The Deku Trio", "GameChops", "Unplugged"], ["Nuovi Venti Saxophone Quartet"], ["JAŸ-Z"],
                                              ["Yeahman", "Hajna", "Mina Shankha"]])
        // "4:44" is an album there, not a length.
        XCTAssertEqual(shelf.map(\.album), ["Mii Channel Theme", "Mii Channel Jazz", "Nuovi Venti Saxophone Quartet", "4:44", "Ostriconi (Remixes)"])
        XCTAssertEqual(shelf.map(\.durationMs), [313_000, 163_000, 81_000, 232_000, 362_000])
        // Signed out, rows carry no length. A listener's upload and a podcast are left out.
        let flat = try read("search_flat_live_rows")
        XCTAssertEqual(flat.map(\.id), ["Ba1mzFtR_Zk", "jXX93PprOMQ"])
        XCTAssertEqual(flat.map(\.artists), [["Insaneintherainmusic"], ["The Deku Trio", "GameChops", "Unplugged"]])
        XCTAssertEqual(flat.map(\.durationMs), [0, 0])
    }

    func testASongIsFoundInARecordedSearch() async throws {
        let text = try recorded("search_songs_shelf_live"), listed = YouTubeSound.songs(try XCTUnwrap(JSON(Data(text.utf8))))
        await youtube.set("search", text)
        await youtube.set("search all", "{}")
        let sound = sound(), first = try XCTUnwrap(listed.first)
        let found = try await sound.video(of: wanted(first.title, first.artists[0], first.durationMs))
        XCTAssertTrue(listed.contains { $0.id == found })
        let body = await youtube.bodies[0]
        XCTAssertEqual(body["query"]?.text, "\(first.artists[0]) \(first.title)")
        XCTAssertNil(body["context"]?["client"]?["visitorData"])

        // Not there: everything is searched too, then it is said so.
        do { _ = try await sound.video(of: wanted("Not A Song Anyone Made", "Nobody")); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .noMatch) }
        let asked = await youtube.asked
        XCTAssertEqual(asked, ["search", "search", "search all"])
    }

    func testAYouTubeSongIsItsOwnVideo() async throws {
        let id = try await sound().video(of: wanted("T", "A", service: "youtubeMusic", id: "dQw4w9WgXcQ"))
        XCTAssertEqual(id, "dQw4w9WgXcQ")
        let asked = await youtube.asked
        XCTAssertEqual(asked, [])
    }

    func testTheBestPlainAACIsTakenAndTheAppThatGaveItIsAskedFirst() async throws {
        // The first app's file plays a megabyte and then refuses; the second's is fine.
        await youtube.set("IOS_PRODUCER", Self.refused("LOGIN_REQUIRED", "Sign in to confirm you’re not a bot"))
        await youtube.set("VISIONOS", Self.playable("https://v.example/aac"))
        await youtube.set("file", 206, "x")
        let sound = sound()
        let file = try await sound.file(of: "dQw4w9WgXcQ")
        XCTAssertEqual(file.url.absoluteString, "https://v.example/aac")
        XCTAssertEqual(file.request.value(forHTTPHeaderField: "Range"), "bytes=0-999")
        _ = try await sound.file(of: "dQw4w9WgXcQ")
        let asked = await youtube.asked, last = await youtube.bodies.last
        XCTAssertEqual(asked, ["IOS_PRODUCER", "VISIONOS", "file", "VISIONOS", "file"])
        XCTAssertEqual(last?["context"]?["client"]?["visitorData"]?.text, "V1")
    }

    func testAFileThatStopsPartwayIsPassedOver() async throws {
        for app in ["IOS_PRODUCER", "VISIONOS", "ANDROID_VR", "IOS"] { await youtube.set(app, Self.playable("https://v.example/aac")) }
        await youtube.set("file", 403, "")
        do { _ = try await sound().file(of: "dQw4w9WgXcQ"); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .refused("")) }
        let asked = await youtube.asked
        XCTAssertEqual(asked.filter { $0 == "file" }.count, 4)
    }

    func testRefusals() async throws {
        // Gone: the other apps aren't asked.
        await youtube.set("IOS_PRODUCER", Self.refused("ERROR", "This video is unavailable"))
        do { _ = try await sound().file(of: "dQw4w9WgXcQ"); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .refused("This video is unavailable")) }
        var asked = await youtube.asked
        XCTAssertEqual(asked, ["IOS_PRODUCER"])

        // Every app asks whether it's a bot: YouTube is left alone for four minutes.
        for app in ["IOS_PRODUCER", "VISIONOS", "ANDROID_VR", "IOS"] { await youtube.set(app, Self.refused("LOGIN_REQUIRED", "Sign in to confirm you're not a bot")) }
        let clock = Clock(), sound = sound(now: { clock.date })
        await youtube.clear()
        for wait in [0.0, 200] {
            clock.date += wait
            do { _ = try await sound.file(of: "dQw4w9WgXcQ"); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .busy) }
        }
        asked = await youtube.asked
        XCTAssertEqual(asked.count, 4)
        clock.date += 60
        await youtube.set("IOS_PRODUCER", 429, "")
        do { _ = try await sound.file(of: "dQw4w9WgXcQ"); XCTFail() } catch { XCTAssertEqual(error as? SoundProblem, .busy) }
        asked = await youtube.asked
        XCTAssertEqual(asked.count, 5)
    }
}

private final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_800_000_000) }

final class DownloadQueueTests: XCTestCase {
    private var store: LibraryStore!
    private var queue: DownloadQueue!

    override func setUpWithError() throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        queue = try DownloadQueue(path: path)
        // Two playlists that share "b"; "q" isn't kept on the phone yet.
        try store.list(Remote(["p", "q"].map { RemotePlaylist(id: $0, name: $0.uppercased()) }, isComplete: true), kind: .playlist, of: "spotify", at: Date())
        for (n, ids) in [["a", "b", "a"], ["b", "c"]].enumerated() {
            let songs = ids.map { RemoteTrack(id: $0, title: "Song " + $0, artists: ["A"], durationMs: 200_000) }
            try store.fill(try store.playlists()[n], with: Remote(songs, isComplete: true), at: Date())
        }
    }

    private func turn(_ name: String, _ on: Bool) throws { try store.setOn(XCTUnwrap(store.playlists().first { $0.ref == name }).id, on) }
    private func waiting() async throws -> [String] { try await queue.waiting().map(\.song.song.id) }
    private func track(_ title: String, _ file: String) -> Track { Track(title: title, artist: "A", durationMs: 200_500, fileName: file, format: "AAC") }

    func testTheQueueIsWhatTheKeptPlaylistsMiss() async throws {
        var ids = try await waiting()
        XCTAssertEqual(ids, [])
        try turn("p", true)
        try turn("q", true)
        ids = try await waiting()
        XCTAssertEqual(ids, ["a", "b", "c"], "each once, in the playlists' order")
        let names = try await queue.waiting().map(\.playlist)
        XCTAssertEqual(names, ["P", "P", "Q"])

        let next = try await queue.next(), a = try XCTUnwrap(next)
        let second = try await queue.next(), b = try XCTUnwrap(second)
        XCTAssertEqual([a.song.song.id, b.song.song.id], ["a", "b"])
        ids = try await waiting()
        XCTAssertEqual(ids, ["c"])
        await queue.release(b.id)
        ids = try await waiting()
        XCTAssertEqual(ids, ["b", "c"])
        let added = try await queue.finish(a.id, with: track("Song a", "1.m4a"))
        XCTAssertNotNil(added)
        let again = try await queue.finish(a.id, with: track("Song a", "2.m4a"))
        XCTAssertNil(again, "it has its file already")
        XCTAssertEqual(try store.tracks().map(\.fileName), ["1.m4a"])
        XCTAssertEqual(try store.playlists()[0].onPhone, 2, "it is in the playlist twice")

        // Switched off: what waited no longer does, what is here stays.
        try turn("p", false)
        ids = try await waiting()
        XCTAssertEqual(ids, ["b", "c"])
        XCTAssertEqual(try store.tracks().count, 1)
    }

    func testFailuresWaitForARetryAndTheListenersOwnRemovalsForTheirPlaylist() async throws {
        try turn("p", true)
        try turn("q", true)
        let songs = try await queue.waiting().map(\.id)
        try await queue.fail(songs[0], because: "Not on YouTube Music")
        try await queue.cancel(songs[1])
        var ids = try await waiting()
        XCTAssertEqual(ids, ["c"])
        var counts = try await queue.counts()
        XCTAssertEqual([counts.waiting, counts.failed], [1, 1])
        let ended = try await queue.ended()
        XCTAssertEqual(ended.map(\.state), [.failed("Not on YouTube Music")])

        try await queue.retry()
        ids = try await waiting()
        XCTAssertEqual(ids, ["a", "c"], "what the listener took off stays off")
        try turn("q", true)
        ids = try await waiting()
        XCTAssertEqual(ids, ["a", "b", "c"])
        try await queue.cancelAll()
        counts = try await queue.counts()
        XCTAssertEqual([counts.waiting, counts.failed], [0, 0])
    }

    func testADeletedSongIsNotDownloadedBack() async throws {
        try turn("p", true)
        let first = try await queue.next(), a = try XCTUnwrap(first)
        let added = try await queue.finish(a.id, with: track("Song a", "1.m4a"))
        try store.remove(XCTUnwrap(added).id)
        let ids = try await waiting(), ended = try await queue.ended()
        XCTAssertEqual(ids, ["b"])
        XCTAssertEqual(ended, [])
    }

    func testASongAlreadyHereIsLinkedNotDownloaded() async throws {
        let mine = try store.add(track("Song A (2011 Remaster)", "mine.flac"))
        _ = try store.add(track("Song b (Live)", "live.flac"))
        try turn("p", true)
        let next = try await queue.next()
        XCTAssertEqual(next?.song.song.id, "b", "a live take isn't the song")
        XCTAssertEqual(try store.songs(in: store.playlists()[0].id).map(\.trackID), [mine.id, nil, mine.id])
    }
}
