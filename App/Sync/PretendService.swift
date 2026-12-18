#if DEBUG
import StashKit
import UIKit

/// Playlists with plain coloured covers, for the screenshots.
struct PretendService: MusicService {
    let service: Service
    /// Stays in the middle of a sync.
    let isSlow: Bool

    private static func art(_ n: Int) -> String {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 240)).image { context in
            UIColor(hue: CGFloat(n * 37 % 100) / 100, saturation: 0.65, brightness: 0.7, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
            UIColor(hue: CGFloat((n * 37 + 12) % 100) / 100, saturation: 0.5, brightness: 0.95, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 40 + n * 13 % 60, y: 50, width: 140, height: 140))
        }
        return "data:image/png;base64," + (image.pngData() ?? Data()).base64EncodedString()
    }

    func profile() async throws -> AccountProfile { AccountProfile(id: "demo", name: "Demo") }

    func playlists() async throws -> Remote<RemotePlaylist> {
        let isSpotify = service == .spotify
        let names = isSpotify ? ["Night Drive", "Sunday Kitchen", "Long Runs", "Quiet Hours", "Road Trip", "A very long playlist name that has to be cut off somewhere"] : ["Live Sessions", "Focus"]
        let found = names.enumerated().map { n, name in
            RemotePlaylist(id: name, name: name, artURL: n == 3 ? nil : Self.art(isSpotify ? n : n + 9), count: 24 + n * 31)
        }
        return Remote(found, isComplete: true)
    }

    func mixes() async throws -> Remote<RemotePlaylist> {
        let name = service == .spotify ? "Daily Mix" : "My Mix"
        return Remote((1...4).map { n in RemotePlaylist(id: "mix\(n)", name: "\(name) \(n)", artURL: Self.art(n + 20), count: 50, isMix: true) }, isComplete: true)
    }

    func likedSongs() async throws -> Remote<RemoteTrack> { try await tracks(of: "liked") }

    func tracks(of playlist: String) async throws -> Remote<RemoteTrack> {
        if isSlow { try await Task.sleep(for: .seconds(600)) }
        let songs = (1...18).map { n in
            RemoteTrack(id: "\(playlist)\(n)", title: "\(playlist) \(n)", artists: ["Marlow Vane"], album: "Switchboard", artURL: Self.art(n), durationMs: 200_000, explicit: nil)
        }
        return Remote(songs, isComplete: true)
    }
}
#endif
