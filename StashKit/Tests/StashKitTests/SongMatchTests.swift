import XCTest
@testable import StashKit

/// The desktop's own cases (`matching.rs`), so that the two apps agree on what the same song is.
final class SongMatchTests: XCTestCase {
    private func song(_ title: String, _ artist: String, _ seconds: Int = 0, id: String = "a", explicit: Bool? = nil) -> RemoteTrack {
        RemoteTrack(id: id, title: title, artists: [artist], durationMs: seconds * 1000, explicit: explicit)
    }
    private func matches(_ a: RemoteTrack, _ b: RemoteTrack) -> Bool { SongMatch.pick(a, from: [b]) != nil }

    func testTheSameSongUnderItsOtherSpellings() {
        let want = song("Pink + White", "Frank Ocean", 184)
        for (title, artist) in [
            ("pink + white", "FRANK OCEAN"), ("Pink + White (feat. Beyoncé)", "Frank Ocean"), ("Pink + White - 2016 Remaster", "Frank Ocean"),
            ("Pink + White (Album Version)", "Frank Ocean"), ("Pink + White [Explicit]", "Frank Ocean"), ("Pink + White (Original Mix)", "Frank Ocean"),
            ("Pink + White (25th Anniversary Edition)", "Frank Ocean"), ("Pink + White", "Frank Ocean, Beyoncé"), ("Pink + White", "Frank Ocean feat. Beyoncé"),
        ] { XCTAssertTrue(matches(want, song(title, artist, 185)), "\(title) / \(artist)") }
        for (a, b) in [
            (song("Heroes - 2017 Remaster", "David Bowie"), song("Heroes", "David Bowie", 371)),
            (song("Halo", "Beyoncé", 261), song("Halo", "Beyonce")),
            (song("Stereo", "Pavement"), song("Stereo", "Pavement")),
            (song("Cynthoni - HAYABUSA", "Cynthoni"), song("HAYABUSA", "Cynthoni", 211)),
            (song("Prélude in C-Sharp Minor, Op. 3, No. 2", "Sergei Rachmaninoff", 223), song("Rachmaninoff: Prélude in C-Sharp Minor, Op. 3, No. 2", "Sergei Rachmaninoff", 224)),
            (song("ロスタイム - Losstime", "Creepy Nuts", 219), song("Losstime", "Creepy Nuts", 219)),
            (song("My Funny Valentine - Rudy Van Gelder Remaster 2007", "Miles Davis", 358), song("My Funny Valentine", "Miles Davis", 360)),
            (song("Blaze Of Glory", "Jon Bon Jovi", 340), song("Blaze Of Glory (From \"Young Guns II\" Soundtrack)", "Jon Bon Jovi", 335)),
            (song("Life (Radio Edit) (Remastered 2025)", "Haddaway", 257), song("Life (Radio Edit / Remastered 2025)", "Haddaway", 256)),
            (song("Serenade for Strings in C, Op. 48", "Pyotr Ilyich Tchaikovsky, Berliner Philharmoniker", 596), song("Serenade for Strings in C, Op. 48", "Berliner Philharmoniker", 593)),
            (song("Games People Play", "Spinners", 285), song("Games People Play", "The Spinners", 280)),
            (song("Look Like My Mama", "AZ Chike", 196), song("Look Like My Mama", "AzChike", 196)),
            (song("Hayloft (Official Video)", "Mother Mother"), song("Hayloft", "Mother Mother", 181)),
            (song("Sunday Again (with 2 Chainz)", "6LACK, 2 Chainz", 220), song("Sunday Again", "6LACK & 2 Chainz", 220)),
            (song("LOYALTY. FEAT. RIHANNA.", "Kendrick Lamar, Rihanna", 227), song("LOYALTY.", "Kendrick Lamar", 227)),
            (song("Potholderz feat. Count Bass D", "MF DOOM", 200), song("Potholderz", "MF Doom", 201)),
            (song("Machine Gun - Live At Fillmore East, 1970 / 50th Anniversary", "Jimi Hendrix", 759),
             song("Machine Gun (Live At Fillmore East, 1970 / 50th Anniversary)", "Jimi Hendrix", 753)),
            (song("Rachmaninov: 10 Preludes, Op. 23: No. 5 in G Minor", "Sergei Rachmaninoff, Nikolai Lugansky", 227), song("10 Preludes, Op. 23: No. 5 in G Minor", "Nikolai Lugansky", 228)),
            (song("Song", "A"), song("Song feat. X (Album Name)", "A")),
            (song("Song", "A"), song("Song (From \"Porco Rosso\")", "A")),
            (song("ẞé", "A"), song("ẞé feat. Xİ", "A")),
        ] { XCTAssertTrue(matches(a, b), "\(a.title) = \(b.title)") }
    }

    func testAnotherVersionArtistOrLengthIsAnotherSong() {
        let want = song("Pink + White", "Frank Ocean", 184)
        for (title, artist, seconds) in [
            ("Pink + White (Live)", "Frank Ocean", 184), ("Pink + White - Acoustic", "Frank Ocean", 184), ("Pink + White (Sped Up)", "Frank Ocean", 150),
            ("Pink + White (Instrumental)", "Frank Ocean", 184), ("Pink + White (Radio Edit)", "Frank Ocean", 184), ("Pink + White (Truth)", "Frank Ocean", 184),
            ("Pink + White (Club Mix)", "Frank Ocean", 184), ("Pink + White", "A Tribute Band", 184), ("Pink + White", "Frank Ocean", 240),
            ("Pink", "Frank Ocean", 184), ("White", "Frank Ocean", 184),
        ] { XCTAssertFalse(matches(want, song(title, artist, seconds)), "\(title) / \(artist) / \(seconds)") }
        for (a, b) in [
            (song("Stereo", "Pavement"), song("Mono", "Pavement")),
            (song("Song", "Band", 200), song("Live: Song", "Band", 200)),
            (song("Life", "Haddaway", 257), song("Life (Radio Edit / Remastered 2025)", "Haddaway", 256)),
            (song("Sunday Again (with Strings)", "6LACK", 220), song("Sunday Again", "6LACK", 220)),
            (song("Song (Live, 1970)", "Band", 300), song("Song (Live, 1982)", "Band", 300)),
            (song("紅蓮華", "LiSA"), song("紅蓮華 - Instrumental", "LiSA")),
            (song("Группа крови", "Кино"), song("Группа крови - Live", "Кино")),
            (song("紅蓮華 - Live", "LiSA"), song("紅蓮華", "LiSA")),
            (song("Song", "A"), song("Song feat. X (Live)", "A")),
            (song("Song", "A"), song("Song ft. X - Remix", "A")),
            (song("Song feat. X (Acoustic)", "A"), song("Song", "A")),
            (song("Song", "A"), song("Song (From \"MTV Unplugged\")", "A")),
            (song("Song", "A"), song("Song - From \"Live at Wembley\"", "A")),
            (song("Song", "A"), song("Song (2015 Remastered Extended Version)", "A")),
            (song("Song", "A"), song("BBC Sessions: Song", "A")),
        ] { XCTAssertFalse(matches(a, b), "\(a.title) ≠ \(b.title)") }
        XCTAssertNil(SongMatch.pick(want, from: []))
        // Titles with nothing to compare, and odd marks, are never a match and never a crash.
        for title in ["", ")", "(", "()", " - ", "[", "a)", ":", "!!!"] { XCTAssertFalse(matches(song("Song", "A"), song(title, "A")), title) }
    }

    func testTheClosestOfSeveral() {
        let found = [song("Song", "Band", 206, id: "far"), song("Song", "Band", 201, id: "near"), song("Song (Live)", "Band", 200, id: "live")]
        XCTAssertEqual(SongMatch.pick(song("Song", "Band", 200), from: found)?.id, "near")
        let twins = [song("Song", "Band", 200, id: "clean", explicit: false), song("Song", "Band", 203, id: "explicit", explicit: true)]
        XCTAssertEqual(SongMatch.pick(song("Song", "Band", 200, explicit: true), from: twins)?.id, "explicit")
        let credits = [song("Interlude", "Kendrick Lamar", id: "k"), song("Interlude", "J. Cole", id: "j")]
        XCTAssertEqual(SongMatch.pick(song("Interlude", "J. Cole, Kendrick Lamar"), from: credits)?.id, "j")
        XCTAssertEqual(SongMatch.query(RemoteTrack(id: "", title: " Pink + White ", artists: ["Frank Ocean", "Beyoncé"])), "Frank Ocean Pink + White")
    }
}
