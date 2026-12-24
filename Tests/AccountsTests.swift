import StashKit
import XCTest
@testable import Stash

private final class MemoryStore: SignInStore {
    var saved: [String: Data] = [:]
    var broken = false
    func read(_ name: String) -> Data? { saved[name] }
    func save(_ data: Data, as name: String) throws { if broken { throw Keychain.Failure(status: -1) }; saved[name] = data }
    func remove(_ name: String) throws { if broken { throw Keychain.Failure(status: -1) }; saved[name] = nil }
}

@MainActor
final class AccountsTests: XCTestCase {
    private let store = MemoryStore()
    private var defaults: UserDefaults!
    private let suite = "accounts-tests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: "installed")
    }

    private func profile(_ name: String) -> AccountProfile { AccountProfile(id: name.lowercased(), name: name) }

    /// The secret is the account's name; "dead" and "offline" fail.
    private func accounts() -> Accounts {
        Accounts(store: store, defaults: defaults) { _, secret in
            if secret == "dead" { throw ServiceProblem.signedOut }
            if secret == "offline" { throw URLError(.notConnectedToInternet) }
            return AccountProfile(id: secret.lowercased(), name: secret)
        }
    }

    func testAConnectedAccountIsThereAfterARestart() async {
        let a = accounts()
        XCTAssertEqual(a.state(.spotify), .signedOut)
        await a.connect(.spotify, with: " Rawn\n")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertEqual(a.state(.youtubeMusic), .signedOut)
        XCTAssertEqual(accounts().state(.spotify), .connected(profile("Rawn")))
        a.disconnect(.spotify)
        XCTAssertEqual(a.state(.spotify), .signedOut)
        XCTAssertTrue(store.saved.isEmpty)
    }

    func testAnExpiredSignInStillCountsAsConnected() async {
        let a = accounts()
        XCTAssertEqual(a.connected, [])
        await a.connect(.youtubeMusic, with: "dead")
        XCTAssertEqual(a.connected, [])
        store.saved["spotify"] = Data(#"{"secret":"dead","profile":{"id":"rawn","name":"Rawn"},"expired":true}"#.utf8)
        let b = accounts()
        XCTAssertEqual(b.connected, [.spotify])
        await b.connect(.youtubeMusic, with: "Rawn")
        XCTAssertEqual(b.connected, [.spotify, .youtubeMusic])
    }

    func testAFailedSignInSavesNothingAndSaysWhy() async {
        let a = accounts()
        for secret in ["dead", "offline"] {
            a.problem = nil
            await a.connect(.youtubeMusic, with: secret)
            XCTAssertNotNil(a.problem, secret)
            XCTAssertEqual(a.state(.youtubeMusic), .signedOut)
        }
        a.problem = nil
        store.broken = true
        await a.connect(.youtubeMusic, with: "Rawn")
        XCTAssertNotNil(a.problem)
        XCTAssertEqual(a.state(.youtubeMusic), .signedOut)
        XCTAssertTrue(store.saved.isEmpty)
    }

    func testAnotherAccountNeverReplacesTheConnectedOne() async {
        let a = accounts()
        await a.connect(.spotify, with: "Rawn")
        await a.connect(.spotify, with: "Someone")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
        XCTAssertTrue(a.problem?.message.contains("Someone") == true)
        XCTAssertEqual(accounts().state(.spotify), .connected(profile("Rawn")))
    }

    func testOnlyAClearNoExpiresASignIn() async throws {
        struct Saved: Codable { var secret: String, profile: AccountProfile, expired: Bool }
        for (service, secret) in [(Service.spotify, "dead"), (.youtubeMusic, "offline")] {
            store.saved[service.rawValue] = try JSONEncoder().encode(Saved(secret: secret, profile: profile("Rawn"), expired: false))
        }
        let a = accounts()
        await a.check()
        XCTAssertEqual(a.state(.spotify), .expired(profile("Rawn")))
        XCTAssertEqual(a.state(.youtubeMusic), .connected(profile("Rawn")))
        XCTAssertNil(a.problem)
        XCTAssertEqual(accounts().state(.spotify), .expired(profile("Rawn")))
        await a.connect(.spotify, with: "Rawn")
        XCTAssertEqual(a.state(.spotify), .connected(profile("Rawn")))
    }

    func testAFreshInstallStartsSignedOut() async {
        await accounts().connect(.spotify, with: "Rawn")
        defaults.removeObject(forKey: "installed")
        XCTAssertEqual(accounts().state(.spotify), .signedOut)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(defaults.bool(forKey: "installed"))
    }

    func testTheRealKeychain() throws {
        let keychain = Keychain(service: "app.stashfm.ios.tests")
        defer { try? keychain.remove("a") }
        try keychain.save(Data("one".utf8), as: "a")
        try keychain.save(Data("two".utf8), as: "a")
        XCTAssertEqual(keychain.read("a"), Data("two".utf8))
        XCTAssertNil(keychain.read("b"))
        try keychain.remove("a")
        try keychain.remove("a")
        XCTAssertNil(keychain.read("a"))
    }

    func testOnlyASignedInSessionsCookiesAreTaken() throws {
        func cookie(_ name: String, _ value: String, _ domain: String) throws -> HTTPCookie {
            try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/"]))
        }
        let spotify = try cookie("sp_dc", "abc", ".spotify.com")
        XCTAssertEqual(Service.spotify.secret(in: [spotify]), "abc")
        XCTAssertNil(Service.spotify.secret(in: [try cookie("sp_dc", "abc", ".notspotify.com")]))
        XCTAssertNil(Service.spotify.secret(in: [try cookie("sp_t", "abc", ".spotify.com")]))

        let id = try cookie("SAPISID", "s", ".youtube.com"), login = try cookie("LOGIN_INFO", "l", ".youtube.com")
        XCTAssertNil(Service.youtubeMusic.secret(in: [id]))
        let all = [id, login, try cookie("SAPISID", "google", ".google.com"), spotify]
        XCTAssertEqual(Service.youtubeMusic.secret(in: all), "SAPISID=s; LOGIN_INFO=l")
    }
}
