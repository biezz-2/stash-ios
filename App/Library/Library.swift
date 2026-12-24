import Foundation
import Observation
import StashKit

/// The songs on this phone, as the screens see them. The files are in Application Support; the database says what they are.
@MainActor @Observable
final class Library {
    private(set) var tracks: [Track] = []
    /// What went wrong or what was done, for the notice at the bottom of the screen.
    var message: String?
    /// A chip the Library tab is asked to open on: Home's Liked Songs card sets it.
    var show: LibraryPage.Chip?
    /// "Importing 3 of 12" while files are coming in.
    private(set) var importing: (done: Int, total: Int)?

    @ObservationIgnored private var store: LibraryStore?
    @ObservationIgnored private let files: MusicFiles
    @ObservationIgnored let folder: URL
    /// Stash had no folder when it started: it has just been put on this phone.
    @ObservationIgnored let isNew: Bool

    init(folder: URL = .applicationSupportDirectory.appending(path: "Stash")) {
        files = MusicFiles(root: folder)
        self.folder = folder
        // Only when iOS clearly says so. Before the first unlock after a restart it can't read a file, but it does know what is there.
        do { isNew = try !folder.checkResourceIsReachable() } catch { isNew = (error as? CocoaError)?.code == .fileReadNoSuchFile }
        open()
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`. True when it has been opened now.
    @discardableResult
    func open() -> Bool {
        guard store == nil else { return false }
        let opened = Result {
            try files.create()
            let store = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false))
            // The iPhone's backup has the list of songs, but not what was downloaded: on a phone restored from it those songs wait for
            // their download again.
            if let downloaded = try? store.downloadedFiles(), let here = try? files.musicHere() {
                try? store.wantAgain(downloaded.subtracting(here))
                files.leaveOutOfBackup(downloaded.intersection(here))
            }
            return (store, try store.tracks())
        }
        store = try? opened.get().0
        switch opened {
        case .success(let found): (tracks, message) = (found.1, nil)
        case .failure(let error): message = "Your library couldn't be opened. \(error)"
        }
        return store != nil
    }

    var musicFiles: MusicFiles { files }

    func fileURL(_ track: Track) -> URL { files.music(track.fileName) }

    /// Copies audio files into the library. Songs already here are skipped, and files iOS can't play are counted.
    func add(_ urls: [URL]) async {
        guard let store, importing == nil, !urls.isEmpty else { return }
        var added = 0, known = 0, unreadable = 0
        importing = (0, urls.count)
        for (n, url) in urls.enumerated() {
            importing = (n, urls.count)
            do {
                let song = try await files.bringIn(url)
                if tracks.contains(where: { $0.title == song.title && $0.artist == song.artist && $0.album == song.album && abs($0.durationMs - song.durationMs) < 1000 }) {
                    files.deleteMusic(song.fileName)
                    known += 1
                } else {
                    do { tracks.insert(try store.add(song), at: 0) } catch { files.deleteMusic(song.fileName); throw error }
                    added += 1
                }
            } catch { unreadable += 1 }
        }
        importing = nil
        var parts = ["Added \(added) \(added == 1 ? "song" : "songs")"]
        if known > 0 { parts.append("\(known) already here") }
        if unreadable > 0 { parts.append("\(unreadable) couldn't be read") }
        message = parts.joined(separator: " · ")
    }

    /// A song the downloads brought in.
    func arrived(_ track: Track) { if !tracks.contains(where: { $0.id == track.id }) { tracks.insert(track, at: 0) } }

    func toggleLike(_ id: Int64) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        let date = tracks[i].isLiked ? nil : Date()
        change { try $0.setLiked(id, at: date); tracks[i].likedAt = date }
    }

    func countPlay(_ id: Int64) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        change { try $0.countPlay(id); tracks[i].playCount += 1 }
    }

    func delete(_ track: Track) {
        change {
            try $0.remove(track.id)
            tracks.removeAll { $0.id == track.id }
            files.deleteMusic(track.fileName)
            if let art = track.artName, !tracks.contains(where: { $0.artName == art }) { files.deleteCover(art) }
        }
    }

    /// The song as it is now: the queue holds copies.
    func current(_ track: Track) -> Track { tracks.first { $0.id == track.id } ?? track }

    private func change(_ work: (LibraryStore) throws -> Void) {
        guard let store else { return }
        do { try work(store) } catch { message = "That couldn't be saved. \(error)" }
    }
}
