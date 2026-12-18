import AVFoundation
import CryptoKit
import StashKit

/// Where the songs and covers are kept, and how a file from outside becomes one of them.
struct MusicFiles: Sendable {
    let root: URL

    func create() throws {
        for folder in ["Music", "Covers"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    func music(_ name: String) -> URL { root.appending(path: "Music").appending(path: name) }
    func cover(_ name: String) -> URL { root.appending(path: "Covers").appending(path: name) }
    func deleteMusic(_ name: String) { try? FileManager.default.removeItem(at: music(name)) }
    func deleteCover(_ name: String) { try? FileManager.default.removeItem(at: cover(name)) }

    /// Copies [url] in and reads its tags. Throws, leaving nothing behind, when the player couldn't play it.
    nonisolated func bringIn(_ url: URL) async throws -> Track {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        let name = "\(UUID().uuidString).\(url.pathExtension.lowercased())"
        let copy = music(name)
        try FileManager.default.copyItem(at: url, to: copy)
        do {
            let audio = try AVAudioFile(forReading: copy)
            let seconds = Double(audio.length) / audio.processingFormat.sampleRate
            guard seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let named = tagsFromFileName(url.lastPathComponent)
            let tags = await Self.tags(of: copy)
            var art: String?
            if let cover = tags.cover {
                // Named by what's in it, so an album's songs share one file.
                let file = SHA256.hash(data: cover).prefix(16).map { String(format: "%02x", $0) }.joined()
                if !FileManager.default.fileExists(atPath: self.cover(file).path(percentEncoded: false)) {
                    try cover.write(to: self.cover(file), options: .atomic)
                }
                art = file
            }
            return Track(title: tags.title ?? named.title, artist: tags.artist ?? named.artist, album: tags.album ?? "",
                         durationMs: Int(seconds * 1000), fileName: name, artName: art, format: Self.format(audio))
        } catch {
            deleteMusic(name)
            throw error
        }
    }

    private static func tags(of url: URL) async -> (title: String?, artist: String?, album: String?, cover: Data?) {
        if url.pathExtension == "flac", let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            // The tags are at the front; 16 MB leaves room for a very large cover.
            if let start = try? handle.read(upToCount: 16 << 20), let t = FlacTags(start) {
                return (filled(t.title), filled(t.artist), filled(t.album), t.cover)
            }
        }
        let items = (try? await AVURLAsset(url: url).load(.commonMetadata)) ?? []
        func item(_ id: AVMetadataIdentifier) -> AVMetadataItem? { AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first }
        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let found = item(id) else { return nil }
            return filled(try? await found.load(.stringValue))
        }
        var cover: Data?
        if let found = item(.commonIdentifierArtwork) { cover = try? await found.load(.dataValue) }
        return (await text(.commonIdentifierTitle), await text(.commonIdentifierArtist), await text(.commonIdentifierAlbumName), cover)
    }

    private static func filled(_ s: String?) -> String? {
        s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func format(_ file: AVAudioFile) -> String {
        switch file.fileFormat.streamDescription.pointee.mFormatID {
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatLinearPCM: file.url.pathExtension.hasPrefix("aif") ? "AIFF" : "WAV"
        case kAudioFormatOpus: "OPUS"
        default: "AAC"
        }
    }
}
