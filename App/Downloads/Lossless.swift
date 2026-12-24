import CryptoKit
import Foundation
import Observation
import StashKit

/// Stash's Tidal, as the downloads ask it. Tests and screenshots put their own in its place.
struct Lossless: Sendable {
    var find: @Sendable (RemoteTrack) async throws -> TidalTrack?
    /// Where a song's sound is. This is what the day's allowance counts.
    var sound: @Sendable (String, DownloadChoice) async throws -> TidalSound
    /// The list of a sound's pieces, as it is written.
    var pieces: @Sendable (URL) async throws -> String
    /// How much of today's allowance is used: as last heard, or [asking] the source now.
    var allowance: @Sendable (_ asking: Bool) async -> Allowance?
}

extension Lossless {
    /// The one this build was given: where Stash's signed config is and the key that checks it are put in when the app is built. A build
    /// without them has no Tidal, and downloads from YouTube alone.
    static func built(send: @escaping Send, info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> Lossless? {
        guard let address = (info["StashConfigURL"] as? String).flatMap({ URL(string: $0) }), address.scheme == "https",
              let key = info["StashConfigKey"] as? String, !key.isEmpty else { return nil }
        // In the Keychain, which outlives the app: taking Stash off the phone and putting it back gives no new allowance.
        let store = Keychain(service: "app.stashfm.ios.stash")
        var install = StashTidal.newInstall()
        // A new one is only kept where there is none, not where the one that's there can't be read yet.
        do {
            if let kept = try store.read("install") { install = String(decoding: kept, as: UTF8.self) } else { try store.save(Data(install.utf8), as: "install") }
        } catch {}
        let version = info["CFBundleShortVersionString"] as? String ?? "0"
        let tools = StashTidal.Tools(send: send, verify: verify, kept: { try? store.read("config") }, keep: { data in _ = try? store.save(data, as: "config") })
        let tidal = StashTidal(config: address, key: key, install: install, agent: "Stash/\(version) (iPhone)", tools: tools)
        return Lossless(find: { try await tidal.find($0) }, sound: { try await tidal.sound(of: $0, $1) }, pieces: { url in
            let (data, response) = try await send(URLRequest(url: url, timeoutInterval: 20))
            guard response.statusCode == 200 else { throw ServiceProblem.refused(response.statusCode) }
            return String(decoding: data, as: UTF8.self)
        }, allowance: { asking in
            if asking { _ = try? await tidal.askAllowance() }
            return await tidal.allowance
        })
    }

    /// Whether [signature] is the key's own over [bytes] (ECDSA, P-256, SHA-256).
    static let verify: StashConfig.Verify = { bytes, signature, point in
        guard let key = try? P256.Signing.PublicKey(x963Representation: point),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return key.isValidSignature(signature, for: bytes)
    }
}

/// What the listener wants downloads to be (Settings › Audio & Quality), and how much of the day's Tidal allowance is used.
@MainActor @Observable
final class DownloadSettings {
    var choice: DownloadChoice { didSet { if choice != oldValue { save() } } }
    private(set) var allowance: Allowance?
    /// Nil in a build without Stash's Tidal: every download is from YouTube, and there is nothing to choose.
    @ObservationIgnored let source: Lossless?
    @ObservationIgnored private let defaults: UserDefaults

    init(source: Lossless?, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
        choice = Self.kept(in: defaults)
    }

    /// Reads the choices again: see `StashApp.openAgain`.
    func read() { choice = Self.kept(in: defaults) }

    private static func kept(in defaults: UserDefaults) -> DownloadChoice {
        var choice = DownloadChoice()
        if let quality = defaults.string(forKey: "downloadQuality").flatMap(DownloadChoice.Quality.init) { choice.quality = quality }
        for (key, part) in switches where defaults.object(forKey: key) != nil { choice[keyPath: part] = defaults.bool(forKey: key) }
        return choice
    }

    private static let switches: [(String, WritableKeyPath<DownloadChoice, Bool>)] =
        [("downloadHiRes", \.hiRes), ("downloadTidalAac", \.aacWhenNoFlac), ("downloadYouTubeFallback", \.youtubeFallback)]

    private func save() {
        defaults.set(choice.quality.rawValue, forKey: "downloadQuality")
        for (key, part) in Self.switches { defaults.set(choice[keyPath: part], forKey: key) }
    }

    /// What a download asks for now.
    var asked: DownloadChoice { source == nil ? DownloadChoice(quality: .youtube) : choice }

    func heard(_ allowance: Allowance?) { if let allowance { self.allowance = allowance } }

    /// Asks the source, for the page that shows it.
    func askAllowance() async { heard(await source?.allowance(true)) }

    /// Settings' own row: "Lossless · Hi-Res".
    var summary: String {
        switch asked.quality {
        case .lossless: "Lossless · \(choice.hiRes ? "Hi-Res" : "CD")"
        case .aac: "AAC 320"
        case .youtube: "From YouTube"
        }
    }

    /// "Tidal today: 212 / 300 · resets 8:00 PM", as Android says it; nil while nothing is known.
    func today(at now: Date = Date()) -> String? {
        guard let allowance else { return nil }
        guard let limit = allowance.limit else { return "Tidal today: Unlimited (supporter)" }
        // A day that has ended since reads nothing used, and ends at the same hour.
        var (used, resets) = (allowance.used, allowance.resetsAt)
        if resets <= now { (used, resets) = (0, resets.addingTimeInterval((now.timeIntervalSince(resets) / 86_400).rounded(.down) * 86_400 + 86_400)) }
        return "Tidal today: \(used) / \(limit) · resets \(resets.formatted(date: .omitted, time: .shortened))"
    }
}
