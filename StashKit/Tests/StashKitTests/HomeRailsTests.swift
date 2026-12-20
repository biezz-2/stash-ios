import XCTest
@testable import StashKit

final class HomeRailsTests: XCTestCase {
    func testAMixSitsOnTheRailAndroidPutsItOn() {
        for name in ["Daily Mix 1", "daily mix 12", "My Mix 3", "My Mix3", "Discover Weekly", " Release Radar ", "On Repeat", "My Supermix", "daylist"] {
            XCTAssertEqual(MixRail.of(name: name), .madeForYou, name)
        }
        for name in ["Glass Animals Radio", "Heat Waves radio", "Daily Mix 1 Radio"] { XCTAssertEqual(MixRail.of(name: name), .radios, name) }
        for name in ["Chill Mix", "90s Mix", "Daily Mix", "My Mix tape", "Daily Mix 1a", "Happy Mix"] { XCTAssertEqual(MixRail.of(name: name), .moodDecades, name) }
    }

    func testOnlyAMixHasARail() {
        func list(_ kind: Playlist.Kind, _ name: String) -> Playlist {
            Playlist(id: 1, service: "spotify", ref: "r", name: name, kind: kind, artURL: nil, count: 0, onPhone: 0, isOn: true, syncedAt: nil)
        }
        XCTAssertEqual(list(.mix, "Daily Mix 2").rail, .madeForYou)
        XCTAssertNil(list(.playlist, "Daily Mix 2").rail)
        XCTAssertNil(list(.liked, "Liked Songs").rail)
    }
}
