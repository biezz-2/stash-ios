import XCTest
@testable import StashKit

final class AlbumColorTests: XCTestCase {
    /// Every hue, pale to vivid and dark to bright: no cover may make a button or its text unreadable.
    func testEveryCoverReadsOnBothThemes() throws {
        for light in [false, true] {
            let p = light ? Palette.light : .dark
            for h in stride(from: 0.0, to: 360, by: 15) {
                for s in [0.0, 0.1, 0.3, 0.7, 1] {
                    for l in [0.0, 0.1, 0.3, 0.5, 0.8, 1] {
                        let cover = try XCTUnwrap(CoverPalette(pixels: [UInt32](repeating: ARGB(h: h, s: s, l: l).value, count: 64)))
                        let r = cover.roles(light: light), at = "h\(h) s\(s) l\(l) light \(light)"
                        XCTAssertGreaterThanOrEqual(r.accent.contrast(with: r.onAccent), 4.5, at)
                        for base in [p.background, p.surface, p.elevated] {
                            XCTAssertGreaterThanOrEqual(r.accent.contrast(with: base), 3, at)
                            XCTAssertGreaterThanOrEqual(r.ink.contrast(with: base), 4.5, at)
                        }
                    }
                }
            }
        }
    }

    func testTheColourfulPartWins() throws {
        let pixels = [UInt32](repeating: 0xFF101010, count: 800) + [UInt32](repeating: 0xFFE05020, count: 200)
        let accent = try XCTUnwrap(CoverPalette(pixels: pixels)).roles(light: false).accent
        XCTAssertEqual(accent.hsl.h, 15, accuracy: 4)
        XCTAssertGreaterThan(accent.hsl.s, 0.5)
    }

    func testBlackAndWhiteStaysGreyAndAnInvisibleCoverIsNone() throws {
        let grey = try XCTUnwrap(CoverPalette(pixels: [0xFF000000, 0xFF808080, 0xFFFFFFFF])).roles(light: false).accent
        XCTAssertLessThan(grey.hsl.s, 0.07)
        XCTAssertNil(CoverPalette(pixels: [0x00FF0000]))
        XCTAssertNil(CoverPalette(pixels: []))
    }

    func testHSLGoesBothWays() {
        for v: UInt32 in [0xFFFF0000, 0xFF12AB34, 0xFF0000FF, 0xFFFFFFFF, 0xFF000000, 0xFF7C3AED] {
            XCTAssertEqual(ARGB(ARGB(v).hsl).value, v)
        }
    }

    func testIdleIsTheThemesOwnGrey() {
        XCTAssertEqual(AlbumRoles.idle(light: false).accent, Palette.dark.accent)
        XCTAssertEqual(AlbumRoles.idle(light: true).accent, Palette.light.accent)
    }
}
