import Foundation

/// A FLAC file's own tags and cover. iOS plays FLAC but doesn't read these.
public struct FlacTags: Equatable, Sendable {
    public var title, artist, album: String?
    public var cover: Data?

    /// Reads them from the start of [data]; nil when it isn't FLAC. A damaged block ends the reading, keeping what came before.
    public init?(_ data: Data) {
        let b = [UInt8](data)
        guard b.count > 8, b[0...3] == [0x66, 0x4C, 0x61, 0x43] else { return nil }
        var at = 4
        while at + 4 <= b.count {
            let last = b[at] & 0x80 != 0, kind = b[at] & 0x7F
            let end = at + 4 + (Int(b[at + 1]) << 16 | Int(b[at + 2]) << 8 | Int(b[at + 3]))
            guard end <= b.count else { return }
            var block = Reader(bytes: b, at: at + 4, end: end)
            if kind == 4 { readComments(&block) } else if kind == 6, cover == nil { cover = Self.picture(&block) }
            if last { return }
            at = end
        }
    }

    private mutating func readComments(_ r: inout Reader) {
        guard let vendor = r.little(), r.take(vendor) != nil, let count = r.little() else { return }
        for _ in 0..<count {
            guard let n = r.little(), let raw = r.take(n) else { return }
            let pair = String(decoding: raw, as: UTF8.self).split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = String(pair[1])
            switch pair[0].uppercased() {
            case "TITLE": title = title ?? value
            case "ARTIST": artist = artist.map { "\($0), \(value)" } ?? value
            case "ALBUM": album = album ?? value
            default: break
            }
        }
    }

    private static func picture(_ r: inout Reader) -> Data? {
        guard r.take(4) != nil, let mime = r.big(), r.take(mime) != nil, let about = r.big(), r.take(about) != nil,
              r.take(16) != nil, let n = r.big(), let image = r.take(n), !image.isEmpty else { return nil }
        return Data(image)
    }

    private struct Reader {
        let bytes: [UInt8]
        var at: Int
        let end: Int
        mutating func take(_ n: Int) -> ArraySlice<UInt8>? {
            guard n >= 0, n <= end - at else { return nil }
            defer { at += n }
            return bytes[at..<at + n]
        }
        mutating func little() -> Int? { take(4).map { $0.reversed().reduce(0) { $0 << 8 | Int($1) } } }
        mutating func big() -> Int? { take(4).map { $0.reduce(0) { $0 << 8 | Int($1) } } }
    }
}

/// A title and artist from a file's name, for a file without tags: "Artist - Title.mp3", or the whole name as the title.
public func tagsFromFileName(_ name: String) -> (title: String, artist: String) {
    let stem = (name as NSString).deletingPathExtension
    let parts = stem.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { return (stem, "Unknown artist") }
    return (parts.dropFirst().joined(separator: " - "), parts[0])
}
