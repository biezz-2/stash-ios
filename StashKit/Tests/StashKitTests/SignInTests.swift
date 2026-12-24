import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// A pretend service: answers from a list of rules and remembers what it was asked.
final class FakeWeb: @unchecked Sendable {
    typealias Answer = (status: Int, body: String, headers: [String: String])
    private let lock = NSLock()
    private var asked: [URLRequest] = []
    private let answer: @Sendable (URLRequest, Int) -> Answer

    /// [answer] gets the request and how many times that path was asked before.
    init(_ answer: @escaping @Sendable (URLRequest, Int) -> Answer) { self.answer = answer }

    var requests: [URLRequest] { lock.withLock { asked } }
    func requests(to path: String) -> [URLRequest] { requests.filter { $0.url!.path == path } }

    var send: Send {
        { request in
            let before = self.lock.withLock { () -> Int in
                defer { self.asked.append(request) }
                return self.asked.filter { $0.url!.path == request.url!.path && $0.httpMethod == request.httpMethod }.count
            }
            let a = self.answer(request, before)
            return (Data(a.body.utf8), HTTPURLResponse(url: request.url!, statusCode: a.status, httpVersion: nil, headerFields: a.headers)!)
        }
    }
}

private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

final class SignInTests: XCTestCase {
    private static let time = Date(timeIntervalSince1970: 1_766_073_600) // Thu, 18 Dec 2025 16:00:00 GMT
    private static let token = "{\"accessToken\":\"tok\",\"accessTokenExpirationTimestampMs\":1766077200000,\"isAnonymous\":false,\"clientId\":\"cid\"}"
    private static let profile = "{\"data\":{\"me\":{\"profile\":{\"username\":\"Rawn123\",\"name\":\" Rawn \",\"uri\":\"spotify:user:rawn123\"}}}}"
    private static let granted = "{\"response_type\":\"RESPONSE_GRANTED_TOKEN_RESPONSE\",\"granted_token\":{\"token\":\"ct\"}}"

    /// Spotify on a good day, with [change] for the bad ones.
    private func spotify(_ change: @escaping @Sendable (URLRequest, Int) -> FakeWeb.Answer? = { _, _ in nil }) -> FakeWeb {
        FakeWeb { request, before in
            if let changed = change(request, before) { return changed }
            switch request.url!.path {
            case "/api/token": return (200, Self.token, ["Set-Cookie": "a=1; Path=/, sp_t=device-1; Path=/"])
            case "/v1/clienttoken": return (200, Self.granted, [:])
            case "/pathfinder/v1/query": return (200, Self.profile, [:])
            default: return (200, "<html>\"clientVersion\":\"9.9.9\"</html>", ["Date": "Thu, 18 Dec 2025 16:00:00 GMT"])
            }
        }
    }

    private func client(_ web: FakeWeb) -> SpotifyClient { SpotifyClient(cookie: "secret", send: web.send, now: { Self.time.addingTimeInterval(9000) }) }

    private func problem(_ work: () async throws -> AccountProfile) async -> ServiceProblem? {
        do { _ = try await work(); return nil } catch { return error as? ServiceProblem }
    }

    func testSHA1AndCodesMatchTheReference() {
        XCTAssertEqual(SHA1.hex("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(SHA1.hex(String(repeating: "a", count: 119)), "ee971065aaa017e0632a8ca6c77bb3bf8b1dfc56")
        XCTAssertEqual(SpotifyCode.make(at: 0), "204513")
        XCTAssertEqual(SpotifyCode.make(at: 1_766_073_600), "404434")
        XCTAssertEqual(SpotifyCode.make(at: 2_000_000_029), "731828")
    }

    func testSpotifySaysWhoIsSignedIn() async throws {
        // Both clocks: the phone's is 2.5 hours off here, and the token from Spotify's clock would already look expired to it.
        let web = spotify()
        let who = try await SpotifyClient(cookie: "secret", send: web.send, now: { Self.time }).profile()
        XCTAssertEqual(who, AccountProfile(id: "Rawn123", name: "Rawn"))
        let token = try XCTUnwrap(web.requests(to: "/api/token").first)
        XCTAssertEqual(token.value(forHTTPHeaderField: "Cookie"), "sp_dc=secret")
        XCTAssertTrue(token.url!.query!.contains("totp=404434&totpServer=404434&totpVer=61"))
        let query = try XCTUnwrap(web.requests(to: "/pathfinder/v1/query").first)
        XCTAssertEqual(query.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(query.value(forHTTPHeaderField: "Client-Token"), "ct")
        XCTAssertEqual(query.value(forHTTPHeaderField: "Spotify-App-Version"), "9.9.9")
        XCTAssertNil(query.value(forHTTPHeaderField: "Cookie"), "the sign-in goes only where it's needed")
        let body = String(decoding: web.requests(to: "/v1/clienttoken").first?.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("device-1"))
    }

    func testTheCodeUsesSpotifysClockNotThePhones() async {
        let web = spotify()
        _ = await problem { try await client(web).profile() }
        XCTAssertTrue(web.requests(to: "/api/token").first!.url!.query!.contains("totp=404434&"))
    }

    func testADeadCookieIsSignedOutAndTroubleIsNot() async {
        let anonymous = spotify { r, _ in r.url!.path == "/api/token" ? (200, "{\"accessToken\":\"x\",\"isAnonymous\":true}", [:]) : nil }
        var found = await problem { try await client(anonymous).profile() }
        XCTAssertEqual(found, .signedOut)
        let busy = spotify { r, _ in r.url!.path == "/api/token" ? (503, "", [:]) : nil }
        found = await problem { try await client(busy).profile() }
        XCTAssertEqual(found, .refused(503))
        let odd = spotify { r, _ in r.url!.path == "/pathfinder/v1/query" ? (200, "{\"data\":{\"me\":null}}", [:]) : nil }
        found = await problem { try await client(odd).profile() }
        XCTAssertEqual(found, .unreadable)
    }

    func testAnExpiredTokenIsRenewedOnce() async throws {
        let web = spotify { r, before in r.url!.path == "/pathfinder/v1/query" && before == 0 ? (401, "", [:]) : nil }
        _ = try await SpotifyClient(cookie: "c", send: web.send, now: { Self.time }).profile()
        XCTAssertEqual(web.requests(to: "/api/token").count, 2)
        let never = spotify { r, _ in r.url!.path == "/pathfinder/v1/query" ? (401, "", [:]) : nil }
        let found = await problem { try await SpotifyClient(cookie: "c", send: never.send, now: { Self.time }).profile() }
        XCTAssertEqual(found, .refused(401))
        XCTAssertEqual(never.requests(to: "/pathfinder/v1/query").count, 2)
    }

    func testOneSignInServesEveryRequest() async throws {
        // Two at once, on a slow connection: the second waits for the first one's token.
        let web = spotify(), slow = spotify()
        let together = SpotifyClient(cookie: "c", send: { r in try await Task.sleep(for: .milliseconds(20)); return try await slow.send(r) }, now: { Self.time })
        async let a = together.profile(), b = together.profile()
        let both = try await [a, b]
        XCTAssertEqual(both.map(\.name), ["Rawn", "Rawn"])
        XCTAssertEqual(slow.requests(to: "/api/token").count, 1)
        // A phone whose clock is 2.5 hours ahead: the token isn't over for that.
        let ahead = client(web)
        for _ in 0..<3 { _ = try await ahead.profile() }
        XCTAssertEqual(web.requests(to: "/api/token").count, 1)
        XCTAssertEqual(web.requests(to: "/v1/clienttoken").count, 1)
    }

    func testASignInIsGoodOnceSpotifyHasGivenItAToken() async {
        let nameless = spotify { r, _ in r.url!.path == "/v1/clienttoken" ? (400, "", [:]) : nil }
        var c = client(nameless)
        var isGood = await c.isSignedIn
        XCTAssertFalse(isGood)
        let found = await problem { try await c.profile() }
        XCTAssertEqual(found, .refused(400))
        isGood = await c.isSignedIn
        XCTAssertTrue(isGood)
        for answer in [(200, "{\"accessToken\":\"x\",\"isAnonymous\":true}"), (401, ""), (429, "")] {
            let refused = spotify { r, _ in r.url!.path == "/api/token" ? (answer.0, answer.1, [:]) : nil }
            c = client(refused)
            _ = await problem { try await c.profile() }
            isGood = await c.isSignedIn
            XCTAssertFalse(isGood, "\(answer)")
        }
    }

    func testAClientKeptForLongGetsOverTrouble() async throws {
        // The page that says the version couldn't be read once, and Spotify refuses the old version that stands in for it.
        let clock = Clock(Self.time)
        let web = spotify { r, before in
            switch r.url!.path {
            case "" where r.httpMethod == "GET" && before == 0: (503, "", [:])
            case "/v1/clienttoken" where !String(decoding: r.httpBody ?? Data(), as: UTF8.self).contains("9.9.9"): (400, "", [:])
            default: nil
            }
        }
        let c = SpotifyClient(cookie: "c", send: web.send, now: { clock.now })
        let found = await problem { try await c.profile() }
        XCTAssertEqual(found, .refused(400))
        clock.now += 61
        let who = try await c.profile()
        XCTAssertEqual(who.name, "Rawn")
        XCTAssertEqual(web.requests(to: "/api/token").count, 1)
    }

    /// Twenty playlists that Spotify refuses must not mean twenty times its web page.
    func testTheVersionIsReadAgainAtMostOnceAMinute() async {
        for (path, status, after) in [("/pathfinder/v1/query", 400, 2), ("/pathfinder/v1/query", 401, 2), ("/v1/clienttoken", 400, 2), ("/v1/clienttoken", 503, 1)] {
            let clock = Clock(Self.time), web = spotify { r, _ in r.url!.path == path ? (status, "", [:]) : nil }
            let c = SpotifyClient(cookie: "c", send: web.send, now: { clock.now })
            func pages() -> Int { web.requests.filter { $0.url!.path.isEmpty && $0.httpMethod == "GET" }.count }
            for _ in 0..<20 { _ = await problem { try await c.profile() } }
            XCTAssertEqual(pages(), 1, "\(path) \(status)")
            clock.now += 61
            for _ in 0..<20 { _ = await problem { try await c.profile() } }
            XCTAssertEqual(pages(), after, "\(path) \(status), a minute later")
        }
    }

    func testAStaleHashIsReadFromTheLivePlayer() async throws {
        let fresh = String(repeating: "ab", count: 32)
        let web = spotify { r, before in
            switch r.url!.path {
            case "/pathfinder/v1/query" where !r.url!.query!.contains(fresh): (200, "{\"errors\":[{\"message\":\"PersistedQueryNotFound\"}]}", [:])
            case "/web-player/web-player.abc123.js": (200, "x=new X(\"profileAttributes\",\"query\",\"\(fresh)\",null)", [:])
            case "", "/": (200, "<script src=\"https://open.spotifycdn.com/web-player/web-player.abc123.js\"></script>", [:])
            default: nil
            }
        }
        let who = try await SpotifyClient(cookie: "c", send: web.send, now: { Self.time }).profile()
        XCTAssertEqual(who.name, "Rawn")
        // Two at once: the second waits for what the first reads.
        let client = SpotifyClient(cookie: "c", send: { r in try await Task.sleep(for: .milliseconds(20)); return try await web.send(r) }, now: { Self.time })
        async let a = client.profile(), b = client.profile()
        let both = try await [a, b]
        XCTAssertEqual(both.map(\.name), ["Rawn", "Rawn"])
        XCTAssertEqual(web.requests(to: "/web-player/web-player.abc123.js").count, 2, "once for each client")
    }

    func testHashesThatCouldntBeReadAreReadAgainAMinuteLater() async throws {
        let fresh = String(repeating: "ab", count: 32), clock = Clock(Self.time)
        let web = spotify { r, before in
            switch r.url!.path {
            case "/pathfinder/v1/query" where !r.url!.query!.contains(fresh): (200, "{\"errors\":[{\"message\":\"PersistedQueryNotFound\"}]}", [:])
            case "/web-player/web-player.abc123.js": before == 0 ? (503, "", [:]) : (200, "x=new X(\"profileAttributes\",\"query\",\"\(fresh)\",null)", [:])
            case "", "/": (200, "<script src=\"https://open.spotifycdn.com/web-player/web-player.abc123.js\"></script>", [:])
            default: nil
            }
        }
        let client = SpotifyClient(cookie: "c", send: web.send, now: { clock.now })
        let found = await problem { try await client.profile() }
        XCTAssertEqual(found, .refused(503))
        clock.now += 61
        let who = try await client.profile()
        XCTAssertEqual(who.name, "Rawn")
    }

    func testTheVersionIsFoundInsideThePackedConfig() {
        let packed = Data("{\"clientVersion\":\"1.2.99\"}".utf8).base64EncodedString()
        XCTAssertEqual(SpotifyClient.version(in: "<script id=\"appServerConfig\" type=\"text/plain\">\(packed)</script>"), "1.2.99")
        XCTAssertNil(SpotifyClient.version(in: "<html></html>"))
    }

    func testTheSameAccountThroughTwoShapesOfItsId() {
        let a = AccountProfile(id: "spotify:user:Rawn", name: "A")
        XCTAssertTrue(a.isSameAccount(as: AccountProfile(id: "rawn", name: "B")))
        XCTAssertFalse(a.isSameAccount(as: AccountProfile(id: "other", name: "A")))
    }

    func testYouTubeCookies() throws {
        let c = try XCTUnwrap(YouTubeCookies("YSC=1; SAPISID=abc/DEF; LOGIN_INFO=x=y=="))
        XCTAssertEqual(c.authorization(at: Self.time), "SAPISIDHASH 1766073600_b59ee3fedcdebd2f62e8d0d064e030cefe6b2e66")
        XCTAssertEqual(YouTubeCookies(" __Secure-3PAPISID=zz ")?.sapisid, "zz")
        for bad in ["", "YSC=1", "SAPISID=", "SAPISID=a\r\nX-Evil: 1"] { XCTAssertNil(YouTubeCookies(bad), bad) }
    }

    func testYouTubeSaysWhoIsSignedIn() async throws {
        let list = """
        {"responseContext":{"visitorData":"v1"},"actions":[{"x":{"contents":[
          {"accountItem":{"accountName":{"simpleText":"Brand"},"isSelected":false}},
          {"accountItem":{"accountName":{"runs":[{"text":"Ra"},{"text":"wn"}]},"channelHandle":{"simpleText":"@rawn"},"isSelected":true}}]}}]}
        """
        let web = FakeWeb { _, _ in (200, list, [:]) }
        let yt = YouTubeMusicClient(cookies: try XCTUnwrap(YouTubeCookies("SAPISID=abc/DEF")), send: web.send, now: { Self.time })
        let who = try await yt.profile()
        XCTAssertEqual(who, AccountProfile(id: "@rawn", name: "Rawn"))
        let r = try XCTUnwrap(web.requests.first)
        XCTAssertEqual(r.url?.absoluteString, "https://music.youtube.com/youtubei/v1/account/accounts_list?prettyPrint=false")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "SAPISIDHASH 1766073600_b59ee3fedcdebd2f62e8d0d064e030cefe6b2e66")
        _ = try await yt.profile()
        XCTAssertEqual(web.requests.last?.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "v1")

        for (status, body, expected) in [(401, "", ServiceProblem.signedOut), (200, "{\"responseContext\":{}}", .signedOut), (500, "", .refused(500)), (200, "<html>", .unreadable)] {
            let bad = FakeWeb { _, _ in (status, body, [:]) }
            let found = await problem { try await YouTubeMusicClient(cookies: YouTubeCookies("SAPISID=a")!, send: bad.send).profile() }
            XCTAssertEqual(found, expected)
        }
    }
}
