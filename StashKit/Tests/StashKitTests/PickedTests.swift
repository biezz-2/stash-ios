import XCTest
@testable import StashKit

/// Songs picked from Search: wanted like a kept playlist's, in a list no page shows.
final class PickedTests: XCTestCase {
    private var store: LibraryStore!
    private var queue: DownloadQueue!

    override func setUpWithError() throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        queue = try DownloadQueue(path: path)
    }

    private func song(_ id: String, _ title: String) -> RemoteTrack { RemoteTrack(id: id, title: title, artists: ["Glass Animals"], album: "Dreamland", durationMs: 200_000) }
    private func waiting() async throws -> [String] { try await queue.waiting().map(\.song.song.id) }

    func testPickedSongsWaitInTheOrderPickedAndNoPageShowsTheirList() async throws {
        try await queue.pick([song("aaaaaaaaaa1", "One"), song("aaaaaaaaaa2", "Two")])
        try await queue.pick([song("aaaaaaaaaa3", "Three"), song("aaaaaaaaaa1", "One")])
        var ids = try await waiting()
        XCTAssertEqual(ids, ["aaaaaaaaaa1", "aaaaaaaaaa2", "aaaaaaaaaa3"])
        XCTAssertEqual(try store.playlists(), [])
        let first = try await queue.waiting()[0]
        XCTAssertEqual(first.song.service, "youtubeMusic", "its id is the video: nothing to match")
        XCTAssertEqual(first.song.song.album, "Dreamland")

        var standing = try await queue.standing(of: ["aaaaaaaaaa1", "aaaaaaaaaa2", "never"])
        XCTAssertEqual(standing, ["aaaaaaaaaa1": .waiting, "aaaaaaaaaa2": .waiting])

        let next = try await queue.next(), one = try XCTUnwrap(next)
        let added = try await queue.finish(one.id, with: Track(title: "One", artist: "Glass Animals", durationMs: 200_000, fileName: "1.m4a", format: "AAC"))
        let after = try await queue.next(), two = try XCTUnwrap(after)
        try await queue.fail(two.id, because: "Not found")
        standing = try await queue.standing(of: ["aaaaaaaaaa1", "aaaaaaaaaa2", "aaaaaaaaaa3"])
        XCTAssertEqual(standing, ["aaaaaaaaaa1": .here(try XCTUnwrap(added).id), "aaaaaaaaaa2": .failed("Not found"), "aaaaaaaaaa3": .waiting])
        ids = try await waiting()
        XCTAssertEqual(ids, ["aaaaaaaaaa3"])

        // Picked again, a failed one is wanted again; one taken off isn't wanted until it is picked again.
        try await queue.pick([song("aaaaaaaaaa2", "Two")])
        ids = try await waiting()
        XCTAssertEqual(ids, ["aaaaaaaaaa2", "aaaaaaaaaa3"])
        let last = try await queue.waiting().last
        try await queue.cancel(try XCTUnwrap(last).id)
        standing = try await queue.standing(of: ["aaaaaaaaaa3"])
        XCTAssertEqual(standing, [:])
        try await queue.pick([song("aaaaaaaaaa3", "Three")])
        standing = try await queue.standing(of: ["aaaaaaaaaa3"])
        XCTAssertEqual(standing, ["aaaaaaaaaa3": .waiting])
    }

    func testASongAlreadyOnThePhoneIsNotDownloadedAgain() async throws {
        let here = try store.add(Track(title: "One", artist: "Glass Animals", album: "Dreamland", durationMs: 200_400, fileName: "x.flac", format: "FLAC"))
        try await queue.pick([song("aaaaaaaaaa1", "One")])
        let next = try await queue.next()
        XCTAssertNil(next, "linked to the file that is here")
        let standing = try await queue.standing(of: ["aaaaaaaaaa1"])
        XCTAssertEqual(standing, ["aaaaaaaaaa1": .here(here.id)])
    }
}
