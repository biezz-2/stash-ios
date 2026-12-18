import Foundation

/// A song the Downloads page shows.
public struct Download: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case waiting, done(Date), failed(String) }
    public let song: SyncedSong
    /// The first playlist it is kept for.
    public let playlist: String?
    public let state: State
    public var id: Int64 { song.id }
}

/// The queue isn't a list of its own: it is every song in a playlist that's kept on this phone and has no file here, except those that
/// failed or that the listener took off. So it can't fall out of step with the library, whatever interrupts it.
extension LibraryStore {
    static let downloadsSchema = [
        // Why a song that should be here isn't: it failed, or the listener didn't want it. `detail` is in words, for the failed.
        "CREATE TABLE left_out (song_id INTEGER PRIMARY KEY REFERENCES songs(id) ON DELETE CASCADE, detail TEXT, at REAL NOT NULL)",
        "ALTER TABLE songs ADD COLUMN downloaded_at REAL",
    ]

    private static let wanted = """
        FROM songs s JOIN playlist_songs l ON l.song_id = s.id JOIN playlists p ON p.id = l.playlist_id
        WHERE p.is_on = 1 AND p.is_gone = 0 AND s.track_id IS NULL AND NOT EXISTS (SELECT 1 FROM left_out o WHERE o.song_id = s.id)
        """
    private static let songColumns = "s.id, s.service, s.ref, s.title, s.artists, s.album, s.art_url, s.duration_ms, s.explicit, s.added_at, s.track_id"

    /// The songs waiting, playlist by playlist in their own order. SQLite gives the columns beside MIN from its row: the first place.
    func waiting(limit: Int) throws -> [Download] {
        try db.query("SELECT \(Self.songColumns), p.name, MIN(p.id * 1000000 + l.position) AS place \(Self.wanted) GROUP BY s.id ORDER BY place LIMIT ?", [.int(Int64(limit))]) {
            Download(song: Self.syncedSong($0), playlist: $0.text(11), state: .waiting)
        }
    }

    func waitingCount() throws -> Int { Int(try db.query("SELECT COUNT(DISTINCT s.id) \(Self.wanted)") { $0.int(0) }.first ?? 0) }

    func failedCount() throws -> Int { Int(try db.query("SELECT COUNT(*) FROM left_out WHERE detail IS NOT NULL") { $0.int(0) }.first ?? 0) }

    /// What was downloaded and what failed, the newest first.
    func ended(limit: Int) throws -> [Download] {
        try db.query("""
            SELECT \(Self.songColumns), o.detail, COALESCE(o.at, s.downloaded_at) AS ended FROM songs s LEFT JOIN left_out o ON o.song_id = s.id
            WHERE o.detail IS NOT NULL OR (s.downloaded_at IS NOT NULL AND s.track_id IS NOT NULL) ORDER BY ended DESC, s.id DESC LIMIT ?
            """, [.int(Int64(limit))]) { r in
            Download(song: Self.syncedSong(r), playlist: nil, state: r.text(11).map { .failed($0) } ?? .done(Date(timeIntervalSince1970: r.real(12) ?? 0)))
        }
    }

    static func syncedSong(_ r: Database.Row) -> SyncedSong {
        let artists = (r.text(4) ?? "").components(separatedBy: artistMark).filter { !$0.isEmpty }
        let song = RemoteTrack(id: r.text(2) ?? "", title: r.text(3) ?? "", artists: artists, album: r.text(5) ?? "", artURL: r.text(6),
                               durationMs: Int(r.int(7)), explicit: r.real(8).map { $0 == 1 }, addedAt: r.real(9).map(Date.init(timeIntervalSince1970:)))
        return SyncedSong(id: r.int(0), service: r.text(1) ?? "", song: song, trackID: r.real(10).map { Int64($0) })
    }

    /// Says that [song] is the file [track], which was here already.
    func link(_ song: Int64, to track: Int64) throws { try db.run("UPDATE songs SET track_id = ? WHERE id = ?", [.int(track), .int(song)]) }

    /// Adds the file downloaded for [song]. Nil when the song has left the library meanwhile, or has its file already.
    func finish(_ song: Int64, with track: Track, at date: Date) throws -> Track? {
        try db.transaction {
            guard try db.query("SELECT 1 FROM songs WHERE id = ? AND track_id IS NULL", [.int(song)], { $0.int(0) }).first != nil else { return nil }
            let added = try add(track)
            try db.run("UPDATE songs SET track_id = ?, downloaded_at = ? WHERE id = ?", [.int(added.id), .real(date.timeIntervalSince1970), .int(song)])
            return added
        }
    }

    /// Keeps [song] out of the queue: it failed, for the reason given, or the listener took it off (no reason).
    func leaveOut(_ song: Int64, because detail: String?, at date: Date) throws {
        try db.run("INSERT OR REPLACE INTO left_out (song_id, detail, at) VALUES (?, ?, ?)",
                   [.int(song), detail.map { .text($0) } ?? .null, .real(date.timeIntervalSince1970)])
    }

    func leaveOutWaiting(at date: Date) throws {
        try db.run("INSERT OR REPLACE INTO left_out (song_id, detail, at) SELECT DISTINCT s.id, NULL, ? \(Self.wanted)", [.real(date.timeIntervalSince1970)])
    }

    /// Puts a failed song back in the queue, or all of them.
    func retry(_ song: Int64?) throws {
        if let song { try db.run("DELETE FROM left_out WHERE song_id = ?", [.int(song)]) } else { try db.run("DELETE FROM left_out WHERE detail IS NOT NULL") }
    }
}

/// The downloads' own connection to the library, off the main thread.
public actor DownloadQueue {
    private let store: LibraryStore
    private let now: @Sendable () -> Date
    private var here: SongsHere?
    /// Handed out by `next`, and neither finished nor given back.
    private var busy = Set<Int64>()

    public init(path: String, now: @escaping @Sendable () -> Date = { Date() }) throws {
        store = try LibraryStore(path: path)
        self.now = now
    }

    /// The songs waiting, without those being downloaded.
    public func waiting(limit: Int = 100) throws -> [Download] { try store.waiting(limit: limit + busy.count).filter { !busy.contains($0.id) } }
    public func ended(limit: Int = 100) throws -> [Download] { try store.ended(limit: limit) }
    /// `waiting` counts those being downloaded too.
    public func counts() throws -> (waiting: Int, failed: Int) { (try store.waitingCount(), try store.failedCount()) }

    /// Forgets which songs are here: call it before a run, as songs come and go outside the downloads.
    public func lookAgain() { here = nil }

    /// The next song to download: each is handed out once, until it is finished or given back. Those found on this phone already are
    /// linked on the way, not downloaded.
    public func next() throws -> Download? {
        while let found = try store.waiting(limit: busy.count + 1).first(where: { !busy.contains($0.id) }) {
            if here == nil { here = SongsHere(try store.tracks()) }
            guard let track = here?.find(found.song.song) else {
                busy.insert(found.id)
                return found
            }
            do { try store.link(found.id, to: track) } catch { here = nil; throw error }
        }
        return nil
    }

    /// Gives a song back unfinished: it waits again.
    public func release(_ song: Int64) { busy.remove(song) }

    public func finish(_ song: Int64, with track: Track) throws -> Track? {
        defer { busy.remove(song) }
        let added = try store.finish(song, with: track, at: now())
        if let added { here?.add(added) }
        return added
    }

    public func fail(_ song: Int64, because reason: String) throws {
        busy.remove(song)
        try store.leaveOut(song, because: reason, at: now())
    }
    public func cancel(_ song: Int64) throws { try store.leaveOut(song, because: nil, at: now()) }
    public func cancelAll() throws { try store.leaveOutWaiting(at: now()) }
    public func retry(_ song: Int64? = nil) throws { try store.retry(song) }
}
