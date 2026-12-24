import Foundation
import Observation
import Security
import StashKit

/// The services Stash signs in to.
enum Service: String, CaseIterable, Identifiable {
    case spotify, youtubeMusic
    var id: Self { self }
    var name: String { self == .spotify ? "Spotify" : "YouTube Music" }
}

/// Where the sign-ins are kept: the Keychain, or memory in tests.
protocol SignInStore {
    func read(_ name: String) -> Data?
    func save(_ data: Data, as name: String) throws
    func remove(_ name: String) throws
}

/// The phone's Keychain. Sign-ins stay on this phone (no iCloud, not in backups restored elsewhere), and can be read while it
/// is locked, for syncs in the background.
struct Keychain: SignInStore {
    struct Failure: Error { let status: OSStatus }
    var service = "app.stashfm.ios.accounts"

    private func item(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }

    func read(_ name: String) -> Data? {
        var query = item(name), found: CFTypeRef?
        query[kSecReturnData] = true
        return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
    }

    func save(_ data: Data, as name: String) throws {
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item(name) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item(name).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove(_ name: String) throws {
        let status = SecItemDelete(item(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// The connected accounts, as the screens see them.
@MainActor @Observable
final class Accounts {
    enum State: Equatable { case signedOut, connecting, connected(AccountProfile), expired(AccountProfile) }
    struct Problem: Equatable { let title, message: String }

    /// Asks a service whose sign-in this is.
    typealias Identify = @Sendable (Service, String) async throws -> AccountProfile

    private struct SignIn: Codable, Equatable { var secret: String; var profile: AccountProfile; var expired = false }

    private(set) var states: [Service: State] = [:]
    /// Why the last sign-in or sign-out didn't work, for an alert.
    var problem: Problem?

    @ObservationIgnored private var signIns: [Service: SignIn] = [:]
    @ObservationIgnored private let store: SignInStore
    @ObservationIgnored private let identify: Identify

    init(store: SignInStore = Keychain(), defaults: UserDefaults = .standard, identify: @escaping Identify = { try await Accounts.ask($0, $1) }) {
        self.store = store
        self.identify = identify
        // The Keychain outlives a deleted app: a fresh install starts signed out.
        if !defaults.bool(forKey: "installed") {
            for s in Service.allCases { try? store.remove(s.rawValue) }
            defaults.set(true, forKey: "installed")
        }
        for s in Service.allCases {
            signIns[s] = store.read(s.rawValue).flatMap { try? JSONDecoder().decode(SignIn.self, from: $0) }
            show(s)
        }
    }

    func state(_ service: Service) -> State { states[service] ?? .signedOut }

    /// The services to show: an expired sign-in still has its playlists.
    var connected: [Service] { Service.allCases.filter { ![.signedOut, .connecting].contains(state($0)) } }

    /// Signs in with Spotify's `sp_dc` cookie, or YouTube's whole cookie header. Nothing is saved until the service has said
    /// whose it is, and another account never silently replaces the one that's there.
    func connect(_ service: Service, with secret: String) async {
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty, state(service) != .connecting else { return }
        states[service] = .connecting
        defer { show(service) }
        do {
            let who = try await identify(service, secret)
            if let old = signIns[service]?.profile, !old.id.isEmpty, !who.id.isEmpty, !old.isSameAccount(as: who) {
                problem = Problem(title: "That's a different account", message: "Stash is connected to \(service.name) as \(old.name), but you signed in as \(who.name). Nothing was changed. To switch, disconnect \(old.name) first.")
                return
            }
            try keep(SignIn(secret: secret, profile: who), for: service)
            Journal.shared.note("accounts", "\(service.name) connected")
        } catch {
            Journal.shared.note("accounts", "\(service.name) didn't connect: \(Journal.words(error))")
            problem = Problem(title: "\(service.name) isn't connected", message: Self.explain(error, service))
        }
    }

    func disconnect(_ service: Service) {
        do {
            try store.remove(service.rawValue)
            signIns[service] = nil
            Journal.shared.note("accounts", "\(service.name) disconnected")
        } catch { problem = Problem(title: "\(service.name) is still connected", message: "The sign-in couldn't be removed from this phone. Try again.") }
        show(service)
    }

    /// Asks each connected service whether the sign-in still works. Only a clear no makes it expired: being offline doesn't.
    func check() async {
        for service in Service.allCases {
            guard var signIn = signIns[service], !signIn.expired, state(service) != .connecting else { continue }
            do { _ = try await identify(service, signIn.secret) } catch ServiceProblem.signedOut {
                // Unless it was disconnected or signed in again meanwhile.
                guard signIns[service] == signIn, state(service) != .connecting else { continue }
                signIn.expired = true
                Journal.shared.note("accounts", "\(service.name): the sign-in no longer works")
                try? keep(signIn, for: service)
                show(service)
            } catch {}
        }
    }

    /// The service, signed in. Nil when it isn't connected, or its sign-in no longer works.
    func client(_ service: Service) -> (any MusicService)? {
        guard let signIn = signIns[service], !signIn.expired else { return nil }
        return try? Self.client(service, signIn.secret)
    }

    private func keep(_ signIn: SignIn, for service: Service) throws {
        try store.save(JSONEncoder().encode(signIn), as: service.rawValue)
        signIns[service] = signIn
    }

    private func show(_ service: Service) {
        states[service] = signIns[service].map { $0.expired ? .expired($0.profile) : .connected($0.profile) } ?? .signedOut
    }

    private static func explain(_ error: Error, _ service: Service) -> String {
        switch error {
        case ServiceProblem.signedOut: "\(service.name) didn't accept the sign-in. Try signing in again."
        case ServiceProblem.refused(let code): "\(service.name) refused the request (error \(code)). Try again in a while."
        case ServiceProblem.unreadable: "\(service.name) answered in a way Stash doesn't understand. Try again in a while."
        case is URLError: "\(service.name) couldn't be reached. Check your connection and try again."
        default: "The sign-in couldn't be saved on this phone. Try again."
        }
    }

    /// Keeps no cookies and no cache: each request carries only what it was given.
    nonisolated private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    nonisolated static func ask(_ service: Service, _ secret: String) async throws -> AccountProfile { try await client(service, secret).profile() }

    nonisolated private static func client(_ service: Service, _ secret: String) throws -> any MusicService {
        let send = Journal.shared.noting(service.name) { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ServiceProblem.unreadable }
            return (data, http)
        }
        switch service {
        case .spotify:
            // Pasted with its name, or with a line break inside: not a cookie value.
            let value = secret.hasPrefix("sp_dc=") ? String(secret.dropFirst(6)) : secret
            guard !value.contains(where: { $0.isWhitespace || $0 == ";" }) else { throw ServiceProblem.signedOut }
            return SpotifyClient(cookie: value, send: send)
        case .youtubeMusic:
            guard let cookies = YouTubeCookies(secret) else { throw ServiceProblem.signedOut }
            return YouTubeMusicClient(cookies: cookies, send: send)
        }
    }
}
