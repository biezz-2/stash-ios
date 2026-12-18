import Foundation

/// A library on a service Stash can sync.
public protocol MusicService: Sendable {
    func playlists() async throws -> Remote<RemotePlaylist>
    func mixes() async throws -> Remote<RemotePlaylist>
    func likedSongs() async throws -> Remote<RemoteTrack>
    func tracks(of playlist: String) async throws -> Remote<RemoteTrack>
}

/// What a sync did with one service.
public struct SyncReport: Equatable, Sendable {
    public var newPlaylists = 0
    public var newSongs = 0
    /// Playlists that couldn't be read, or only partly.
    public var troubled: [String] = []
    /// Why nothing at all could be read.
    public var problem: ServiceProblem?
    public var isOffline = false
    public init() {}
    public var isClean: Bool { troubled.isEmpty && problem == nil && !isOffline }
}

/// Brings what the services have into the library. It writes over a connection of its own, so the screens stay free.
public actor Syncer {
    public enum Progress: Equatable, Sendable { case listing, reading(name: String, done: Int, total: Int) }

    private let store: LibraryStore
    private let now: @Sendable () -> Date

    public init(path: String, now: @escaping @Sendable () -> Date = { Date() }) throws {
        store = try LibraryStore(path: path)
        self.now = now
    }

    /// Lists a service's playlists and mixes, then reads the songs of those switched on. New ones start switched off: the listener
    /// picks what to keep. Throws only when the library can't be written, or the sync is cancelled.
    public func sync(_ service: any MusicService, named name: String, progress: @Sendable (Progress) async -> Void = { _ in }) async throws -> SyncReport {
        var report = SyncReport()
        await progress(.listing)
        do {
            let playlists = try await service.playlists()
            var mixes = Remote<RemotePlaylist>([], isComplete: false)
            do { mixes = try await service.mixes() } catch { try Self.stop(on: error); report.troubled.append("Mixes") }
            try Task.checkCancellation()
            // A mix the listener has saved is listed twice: it stays a mix.
            let mixIDs = Set(mixes.items.map(\.id))
            let own = Remote(playlists.items.filter { !mixIDs.contains($0.id) }, isComplete: playlists.isComplete)
            if !playlists.isComplete { report.troubled.append("Playlists") }
            let date = now()
            try store.list(Remote([RemotePlaylist(id: "liked", name: "Liked Songs")], isComplete: true), kind: .liked, of: name, at: date)
            report.newPlaylists += try store.list(own, kind: .playlist, of: name, at: date)
            report.newPlaylists += try store.list(mixes, kind: .mix, of: name, at: date)

            let revisions = Dictionary((playlists.items + mixes.items).compactMap { p in p.revision.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
            let wanted = try store.playlists().filter { $0.service == name && $0.isOn }
            for (n, playlist) in wanted.enumerated() {
                await progress(.reading(name: playlist.name, done: n, total: wanted.count))
                try Task.checkCancellation()
                // Unchanged since it was last read whole.
                if let revision = revisions[playlist.ref], try store.revision(of: playlist.id) == revision { continue }
                do {
                    let read = playlist.kind == .liked ? try await liked(service, playlist) : try await service.tracks(of: playlist.ref)
                    report.newSongs += try store.fill(playlist, with: read, at: now())
                    if !read.isComplete { report.troubled.append(playlist.name) }
                } catch let error where !(error is DatabaseError) {
                    try Self.stop(on: error)
                    report.troubled.append(playlist.name)
                }
            }
        } catch let error as ServiceProblem {
            report.problem = error
        } catch is URLError {
            report.isOffline = true
        }
        return report
    }

    /// Liked Songs in an order that holds still from one sync to the next.
    private func liked(_ service: any MusicService, _ playlist: Playlist) async throws -> Remote<RemoteTrack> {
        var read = try await service.likedSongs()
        read.items = likedOrder(read.items, before: try store.songs(in: playlist.id).map(\.song.id))
        return read
    }

    private static func stop(on error: Error) throws {
        if error as? ServiceProblem == .signedOut || error is CancellationError || Task.isCancelled { throw error }
    }
}
