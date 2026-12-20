import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// YouTube Music's catalogue, read from answers recorded on 2026-12-20 (signed out, cut down to what is read).
final class CatalogTests: XCTestCase {
    private func recorded(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")))
    }

    /// A YouTube that answers each kind of request with a recording; a kind left out fails.
    private func youtube(_ answers: [String: String]) -> YouTubeSound {
        let files = answers.compactMapValues { try? recorded($0) }
        return YouTubeSound(send: { r in
            let body = r.httpBody.flatMap { JSON($0) }
            let key = r.url!.path.hasSuffix("browse") ? "browse" : body?["params"]?.text ?? "plain"
            guard let data = files[key] else { throw URLError(.badServerResponse) }
            return (data, HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
    }

    private let everything = ["plain": "catalog_search_plain", YouTubeSound.songsFilter: "catalog_search_songs", YouTubeSound.albumsFilter: "catalog_search_albums",
                              YouTubeSound.artistsFilter: "catalog_search_artists"]

    func testASearchGivesSongsArtistsAndAlbumsEachWhole() async throws {
        let found = try await youtube(everything).search("glass animals heat waves")
        // The card on top is the music video here: left out, the song leads the songs.
        XCTAssertNil(found.top)
        XCTAssertEqual(found.songs.count, 20)
        XCTAssertEqual(found.songs[0], RemoteTrack(id: "XDjB9E3YtUE", title: "Heat Waves", artists: ["Glass Animals"], album: "Dreamland",
                                                    artURL: found.songs[0].artURL, durationMs: 239_000))
        XCTAssertTrue(try XCTUnwrap(found.songs[0].artURL).contains("=w544-h544"))
        XCTAssertEqual(found.songs[1].artists, ["Glass Animals", "iann dior"])
        XCTAssertEqual(found.songs[1].album, "Dreamland (+ Bonus Levels)")
        XCTAssertEqual(found.songs[3].explicit, true)
        XCTAssertTrue(found.songs.allSatisfy { $0.durationMs > 0 && !$0.artists.isEmpty })

        XCTAssertEqual(found.artists.map(\.name), ["Glass Animals", "Lime"])
        XCTAssertEqual(found.artists[0].id, "UCfeJiV0Xu-C4z4DApRcznig")
        XCTAssertEqual(found.artists[0].audience, "115M monthly audience")
        XCTAssertNotNil(found.artists[0].picture)

        XCTAssertEqual(found.albums.count, 20)
        XCTAssertEqual(found.albums[0], FoundAlbum(id: "MPREb_8nfkkpxSV9M", title: "Dreamland", artist: "Glass Animals", cover: found.albums[0].cover, year: "2020",
                                                    kind: "Album", explicit: true))
        XCTAssertEqual(found.albums[1].kind, "Single")
        XCTAssertFalse(found.albums[1].explicit)
    }

    func testAnArtistOnTopIsNotSaidAgainBelow() async throws {
        var answers = everything
        answers["plain"] = "catalog_search_plain_artist"
        let found = try await youtube(answers).search("glass animals")
        XCTAssertEqual(found.top, .artist(FoundArtist(id: "UCfeJiV0Xu-C4z4DApRcznig", name: "Glass Animals", picture: {
            if case .artist(let a) = found.top { a.picture } else { nil }
        }(), audience: "115M monthly audience")))
        XCTAssertEqual(found.artists.map(\.name), ["Lime"])
    }

    func testAPartThatFailsIsLeftOutButNotTheSongs() async throws {
        let found = try await youtube([YouTubeSound.songsFilter: "catalog_search_songs"]).search("glass animals heat waves")
        XCTAssertEqual(found.songs.count, 20)
        XCTAssertTrue(found.artists.isEmpty && found.albums.isEmpty && found.top == nil)
        do {
            _ = try await youtube(["plain": "catalog_search_plain"]).search("glass animals heat waves")
            XCTFail("found without songs")
        } catch {}
    }

    func testAnAlbumsPageGivesItsSongsInOrder() async throws {
        let page = try await youtube(["browse": "catalog_album"]).album("MPREb_8nfkkpxSV9M")
        XCTAssertEqual(page.album, FoundAlbum(id: "MPREb_8nfkkpxSV9M", title: "Dreamland", artist: "Glass Animals", cover: page.album.cover, year: "2020", kind: "Album",
                                              explicit: page.album.explicit))
        XCTAssertNotNil(page.album.cover)
        XCTAssertEqual(page.artistID, "UCfeJiV0Xu-C4z4DApRcznig")
        XCTAssertEqual(page.length, "16 songs • 45 minutes")
        XCTAssertEqual(page.songs.count, 16)
        XCTAssertEqual(page.songs.map(\.title).prefix(3), ["Dreamland", "Tangerine", "((home movie: 1994))"])
        XCTAssertEqual(page.songs[0], RemoteTrack(id: "BE7vBk_zLA4", title: "Dreamland", artists: ["Glass Animals"], album: "Dreamland", artURL: page.album.cover,
                                                  durationMs: 204_000))
        XCTAssertEqual(page.songs[15].title, "Helium")
        XCTAssertEqual(page.songs[15].durationMs, 329_000)
        XCTAssertTrue(try XCTUnwrap(page.about).hasPrefix("Dreamland is the third studio album"))
    }

    func testAnArtistsPageGivesTheirSongsAlbumsAndSingles() async throws {
        let page = try await youtube(["browse": "catalog_artist"]).artist("UCfeJiV0Xu-C4z4DApRcznig")
        XCTAssertEqual(page.artist.name, "Glass Animals")
        XCTAssertEqual(page.artist.audience, "115M monthly audience")
        XCTAssertNotNil(page.artist.picture)
        XCTAssertEqual(page.about, "dreamland.irl out now!")
        XCTAssertEqual(page.songs.count, 5)
        XCTAssertEqual(page.songs[0].id, "XDjB9E3YtUE")
        XCTAssertEqual(page.songs[0].title, "Heat Waves")
        XCTAssertEqual(page.songs[0].artists, ["Glass Animals"])
        XCTAssertEqual(page.songs[0].album, "Dreamland")
        XCTAssertEqual(page.albums.count, 8)
        XCTAssertEqual(page.albums[0].title, "I Love You So F***ing Much")
        XCTAssertEqual(page.albums[0].year, "2024")
        XCTAssertEqual(page.albums[0].artist, "Glass Animals")
        XCTAssertEqual(page.singles.count, 10)
        XCTAssertEqual(page.singles[0].kind, "Single")
        XCTAssertEqual(page.singles[0].year, "2025")
        XCTAssertTrue((page.albums + page.singles).allSatisfy { $0.id.hasPrefix("MPREb_") && $0.cover != nil })
    }

    func testAPageThatIsNotOneIsUnreadable() async throws {
        do {
            _ = try await youtube(["browse": "catalog_artist"]).album("MPREb_8nfkkpxSV9M")
            XCTFail("an artist read as an album")
        } catch { XCTAssertEqual(error as? ServiceProblem, .unreadable) }
    }
}
