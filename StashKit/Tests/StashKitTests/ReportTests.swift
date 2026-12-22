import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

final class ReportTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUp() { folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("journal-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testTheLogGoesOnAfterARestartAndSaysWhen() {
        let at = Date(timeIntervalSince1970: 1_798_000_000.25)
        let journal = Journal(now: { at })
        journal.note("app", "before there is a file")
        journal.open(in: folder)
        journal.note("sync", "started\nwith a second line")
        let again = Journal(now: { at })
        again.open(in: folder)
        again.note("app", "opened")
        XCTAssertEqual(again.text(), "12-23 04:26:40.250 sync: started with a second line\n12-23 04:26:40.250 app: opened\n")
    }

    func testTheLogStaysSmallAndKeepsTheNewest() {
        let journal = Journal(limit: 2_000)
        journal.open(in: folder)
        for n in 1...500 { journal.note("downloads", "line \(n)") }
        let text = journal.text()
        XCTAssertLessThan(text.utf8.count, 4_300)
        XCTAssertGreaterThan(text.utf8.count, 1_900)
        let lines = text.split(separator: "\n")
        XCTAssertTrue(lines.last!.hasSuffix("downloads: line 500"))
        // Without a gap from the oldest that is kept.
        XCTAssertTrue(lines.first!.hasSuffix("line \(501 - lines.count)"))
    }

    func testAnAnswerIsNotedWithoutWhatWasAskedOrSaid() async throws {
        let journal = Journal()
        journal.open(in: folder)
        var request = URLRequest(url: URL(string: "https://api-partner.spotify.com/pathfinder/v1/query?operationName=libraryV3&variables=%7B%22secret%22%3A1%7D")!)
        request.setValue("Bearer abc.def", forHTTPHeaderField: "Authorization")
        let send = journal.noting("Spotify") { r in (Data("private words".utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) }
        _ = try await send(request)
        let line = journal.text()
        XCTAssertTrue(line.contains("Spotify: GET api-partner.spotify.com/pathfinder/v1/query (libraryV3) 200, 13 bytes, "), line)
        for secret in ["abc.def", "private", "secret"] { XCTAssertFalse(line.contains(secret), line) }
    }

    func testAnAnswerThatDidNotComeIsNotedAndThrownOn() async {
        let journal = Journal()
        journal.open(in: folder)
        let send = journal.noting("YouTube") { _ in throw URLError(.timedOut) }
        do {
            _ = try await send(URLRequest(url: URL(string: "https://music.youtube.com/youtubei/v1/browse?key=k")!))
            XCTFail("It should have thrown")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        XCTAssertTrue(journal.text().contains("YouTube: GET music.youtube.com/youtubei/v1/browse failed after "), journal.text())
        XCTAssertTrue(journal.text().hasSuffix("URLError -1001\n"), journal.text())
    }

    func testNothingThatOpensAnAccountGetsThrough() {
        let cases = [
            ("Cookie: sp_dc=AQB-x_1; other=2", "sp_dc=[REDACTED]"),
            ("SAPISID=abc/def; __Secure-3PSID=g.a000", "SAPISID=[REDACTED]; __Secure-3PSID=[REDACTED]"),
            ("cookie: anything at all", "cookie: [REDACTED]"),
            ("Authorization: Bearer BQC.a-b_c", "Authorization: Bearer [REDACTED]"),
            ("authorization: SAPISIDHASH 170_abc", "Authorization: [REDACTED]"),
            (#"{"accessToken":"BQDx.y","clientId":"1"}"#, #"{"accessToken=[REDACTED],"clientId":"1"}"#),
            ("write to a.b+c@example.co.uk now", "write to [REDACTED_EMAIL] now"),
            ("NSErrorFailingURLKey=https://lgf.audio.example.com/x/0.mp4?token=1~2&sig=3, code", "NSErrorFailingURLKey=https://lgf.audio.example.com/x/0.mp4?[REDACTED] code"),
        ]
        for (given, wanted) in cases {
            let got = Report.clean(given)
            XCTAssertTrue(got.contains(wanted), "\(given) → \(got)")
        }
        let harmless = "Stash 0.1.0 (1) · iOS 26.1 · iPhone17,3\n- Ines Okoro - Glass Hours [Not found on YouTube Music]\nTidal today: 212 / 300"
        XCTAssertEqual(Report.clean(harmless), harmless)
    }

    func testTheReportReadsPartByPart() {
        let text = Report.text([.init("Stash", "0.1.0"), .init("Crashes", ""), .init("Log", Report.tail("a\nb\nc\n", 2))])
        XCTAssertEqual(text, "== Stash ==\n0.1.0\n\n== Crashes ==\nnone\n\n== Log ==\nb\nc")
    }
}
