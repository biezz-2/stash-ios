import XCTest
@testable import StashKit

final class LibraryTests: XCTestCase {
    private func path() -> String { NSTemporaryDirectory() + "stash-\(UUID().uuidString).db" }

    func testSongsSurviveReopening() throws {
        let p = path()
        let added = try LibraryStore(path: p).add(Track(title: "Señorita 'quoted'", artist: "Ábc", album: "X", durationMs: 1234, fileName: "a.flac", artName: "a.jpg", format: "FLAC", addedAt: Date(timeIntervalSince1970: 100.5)))
        let store = try LibraryStore(path: p)
        XCTAssertEqual(try store.tracks(), [added])
        try store.setLiked(added.id, at: Date(timeIntervalSince1970: 7))
        try store.countPlay(added.id)
        let t = try XCTUnwrap(store.tracks().first)
        XCTAssertEqual(t.likedAt, Date(timeIntervalSince1970: 7)); XCTAssertEqual(t.playCount, 1)
        try store.setLiked(added.id, at: nil)
        XCTAssertFalse(try XCTUnwrap(store.tracks().first).isLiked)
        XCTAssertThrowsError(try store.add(added), "one row a file")
        try store.remove(added.id)
        XCTAssertEqual(try store.tracks(), [])
    }

    func testALibraryFromANewerAppIsRefused() throws {
        let p = path()
        _ = try LibraryStore(path: p)
        try Database(path: p).run("PRAGMA user_version = 99")
        XCTAssertThrowsError(try LibraryStore(path: p))
    }

    func testSearchAndSorts() {
        let songs = [song(1, artist: "Beyoncé", album: "B", plays: 2), song(2, artist: "abba", album: "A", plays: 9), song(3, artist: "Zed", album: "B")]
        XCTAssertEqual(songs.matching("beyonce SONG").map(\.id), [1])
        XCTAssertEqual(songs.matching("  ").count, 3)
        XCTAssertEqual(songs.sorted(by: .recentlyAdded).map(\.id), [3, 2, 1])
        XCTAssertEqual(songs.sorted(by: .artist).map(\.id), [2, 1, 3])
        XCTAssertEqual(songs.sorted(by: .mostPlayed).map(\.id), [2, 1, 3])
        XCTAssertEqual(songs.byArtist().map(\.name), ["abba", "Beyoncé", "Zed"])
        XCTAssertEqual(songs.byAlbum().map(\.name), ["A", "B", "B"])
    }

    func testClock() {
        let cases: [(Double, String)] = [(0, "0:00"), (7.9, "0:07"), (187, "3:07"), (3765, "1:02:45"), (-1, "0:00"), (Double.nan, "0:00")]
        for (seconds, text) in cases { XCTAssertEqual(clock(seconds), text) }
    }

    func testFileNames() {
        XCTAssertTrue(tagsFromFileName("Radiohead - Nude - Live.flac") == ("Nude - Live", "Radiohead"))
        XCTAssertTrue(tagsFromFileName("track01.mp3") == ("track01", "Unknown artist"))
    }

    func testFlacTags() throws {
        func little(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(n >> ($0 * 8) & 0xFF) } }
        func big(_ n: Int) -> [UInt8] { little(n).reversed() }
        func block(_ kind: UInt8, _ body: [UInt8], last: Bool = false) -> [UInt8] { [kind | (last ? 0x80 : 0)] + big(body.count).dropFirst() + body }
        let comments = ["title=Nude", "ARTIST=Radiohead", "ARTIST=Guest", "ALBUM=In=Rainbows", "junk"]
        let tags = little(3) + Array("lib".utf8) + little(comments.count) + comments.flatMap { little($0.utf8.count) + Array($0.utf8) }
        let picture = big(3) + big(9) + Array("image/png".utf8) + big(0) + [UInt8](repeating: 0, count: 16) + big(3) + [1, 2, 3]
        let file = Array("fLaC".utf8) + block(0, [UInt8](repeating: 0, count: 34)) + block(4, tags) + block(6, picture, last: true) + [9, 9]
        let t = try XCTUnwrap(FlacTags(Data(file)))
        XCTAssertEqual(t.title, "Nude"); XCTAssertEqual(t.artist, "Radiohead, Guest"); XCTAssertEqual(t.album, "In=Rainbows"); XCTAssertEqual(t.cover, Data([1, 2, 3]))
        XCTAssertNil(FlacTags(Data("ID3 something".utf8)))
        for n in 9..<file.count { _ = FlacTags(Data(file[0..<n])) } // cut anywhere: no crash
        let lying = Array("fLaC".utf8) + block(4, [0xFF, 0xFF, 0xFF, 0xFF], last: true)
        XCTAssertNil(try XCTUnwrap(FlacTags(Data(lying))).title)
    }
}
