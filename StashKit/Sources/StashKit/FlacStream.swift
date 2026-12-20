import Foundation

/// Why bytes aren't the lossless sound they were taken for, in words.
public struct NotFlac: Error, Equatable, Sendable {
    public let why: String
    public init(_ why: String) { self.why = why }
}

/// A lossless stream that comes in pieces (DASH), written as one FLAC file: the desktop's `fmp4_flac.rs`.
///
/// The first piece describes the track (the `moov` box); each one after it lists its samples (`moof`) and holds them (`mdat`). For FLAC
/// in MP4 every sample is one whole FLAC frame, and the description carries FLAC's own facts about the stream (`dfLa`, STREAMINFO first).
/// So the file is FLAC's mark, those facts, and then every `mdat` in order. Nothing is decoded: the file holds the frames that were sent.
///
/// A stream's facts usually say "length unknown". The pieces say how long each sample plays, so the length is added up as they pass and
/// written in at the end.
public struct FlacStream: Equatable, Sendable {
    /// STREAMINFO: 34 bytes.
    private let facts: [UInt8]
    public let sampleRate: Int
    /// How many ticks of a sample's length make a second.
    let timescale: Int

    /// Reads the first piece of a FLAC stream, or a whole MP4 file that holds one.
    public init(firstPiece: Data) throws {
        let b = [UInt8](firstPiece)
        guard let moov = MP4.child(b, of: 0..<b.count, "moov") else { throw NotFlac("the first piece doesn't describe a track") }
        guard let mdia = MP4.child(b, of: moov, "trak").flatMap({ MP4.child(b, of: $0, "mdia") }) else { throw NotFlac("the first piece has no track") }
        // mdhd: version and flags, when it was made and changed (twice as long in version 1), then the clock.
        guard let mdhd = MP4.child(b, of: mdia, "mdhd"), !mdhd.isEmpty, let clock = MP4.be32(b, mdhd.lowerBound + (b[mdhd.lowerBound] == 1 ? 20 : 12), mdhd), clock > 0 else {
            throw NotFlac("the track's clock can't be read")
        }
        guard let stsd = ["minf", "stbl", "stsd"].reduce(Optional(mdia), { box, name in box.flatMap { MP4.child(b, of: $0, name) } }), stsd.count > 8 else {
            throw NotFlac("the track doesn't say what it holds")
        }
        // stsd: version and flags, how many entries, then the entries. A sound entry is 28 bytes before its own boxes.
        guard let entry = MP4.child(b, of: stsd.lowerBound + 8..<stsd.upperBound, "fLaC") else { throw NotFlac("the stream isn't FLAC") }
        guard entry.count > 28, let dfla = MP4.child(b, of: entry.lowerBound + 28..<entry.upperBound, "dfLa"), dfla.count >= 4 + 4 + 34 else {
            throw NotFlac("the FLAC stream doesn't carry its description")
        }
        // dfLa: version and flags, then FLAC's blocks as a file has them. STREAMINFO must be first: kind 0, 34 bytes.
        let at = dfla.lowerBound + 4
        guard b[at] & 0x7F == 0, b[at + 1..<at + 4] == [0, 0, 34] else { throw NotFlac("the FLAC description doesn't start with its stream's facts") }
        facts = Array(b[at + 4..<at + 38])
        timescale = clock
        sampleRate = Int(facts[10]) << 12 | Int(facts[11]) << 4 | Int(facts[12]) >> 4
        guard sampleRate > 0 else { throw NotFlac("the FLAC stream doesn't say its sample rate") }
    }

    /// The start of the file: FLAC's mark, the stream's facts with its length, then the song's words and cover. [ticks] is the pieces'
    /// lengths added up; a stream that says its own length keeps it.
    public func start(ticks: UInt64, tags: FlacTags?) -> Data {
        var info = facts
        let said = UInt64(info[13] & 0x0F) << 32 | UInt64(info[14]) << 24 | UInt64(info[15]) << 16 | UInt64(info[16]) << 8 | UInt64(info[17])
        let (samples, isTooLong) = ticks.multipliedReportingOverflow(by: UInt64(sampleRate))
        let count = samples / UInt64(timescale)
        // 36 bits hold it; a length that doesn't fit stays unknown.
        if said == 0, !isTooLong, count > 0, count < 1 << 36 {
            info[13] = info[13] & 0xF0 | UInt8(count >> 32)
            for n in 0..<4 { info[14 + n] = UInt8(truncatingIfNeeded: count >> UInt64(24 - n * 8)) }
        }
        let blocks: [(kind: UInt8, body: [UInt8])] = [(0, info)] + (tags?.blocks ?? [])
        return Data(Flac.file(blocks: blocks))
    }

    /// One piece's frames, in order, and how long they play in the track's clock. A whole MP4 file is read the same way.
    public static func frames(of piece: Data) throws -> (frames: [Data], ticks: UInt64) {
        let b = [UInt8](piece)
        var frames: [Data] = [], ticks: UInt64 = 0
        for (kind, body) in MP4.boxes(b, 0..<b.count) {
            if kind == "mdat" { frames.append(Data(b[body])) }
            if kind == "moof" { for (kind, traf) in MP4.boxes(b, body) where kind == "traf" { ticks &+= MP4.ticks(b, traf) } }
        }
        guard frames.contains(where: { !$0.isEmpty }) else { throw NotFlac("a piece of the stream holds no sound") }
        return (frames, ticks)
    }
}

/// A FLAC file's blocks in front of its sound.
enum Flac {
    static let mark: [UInt8] = [0x66, 0x4C, 0x61, 0x43]
    /// The longest a block can say it is.
    static let longest = 1 << 24 - 1

    /// The mark and the blocks, the last one marked as the last.
    static func file(blocks: [(kind: UInt8, body: [UInt8])]) -> [UInt8] {
        var out = mark
        for (n, block) in blocks.enumerated() {
            out.append(block.kind | (n == blocks.count - 1 ? 0x80 : 0))
            out += [16, 8, 0].map { UInt8(truncatingIfNeeded: block.body.count >> $0) }
            out += block.body
        }
        return out
    }

    /// The blocks at the front of a file, and where its sound begins. Nil when the file isn't FLAC, or [start] doesn't hold them all.
    static func blocks(_ b: [UInt8]) -> (blocks: [(kind: UInt8, body: [UInt8])], sound: Int)? {
        guard b.count > 8, Array(b[0..<4]) == mark else { return nil }
        var at = 4, blocks: [(kind: UInt8, body: [UInt8])] = []
        while at + 4 <= b.count {
            let end = at + 4 + (Int(b[at + 1]) << 16 | Int(b[at + 2]) << 8 | Int(b[at + 3]))
            guard end <= b.count else { return nil }
            blocks.append((b[at] & 0x7F, Array(b[at + 4..<end])))
            if b[at] & 0x80 != 0 { return (blocks, end) }
            at = end
        }
        return nil
    }
}

extension FlacTags {
    public init(title: String?, artist: String?, album: String?, cover: Data?) {
        self.title = title; self.artist = artist; self.album = album; self.cover = cover
    }

    /// The words (a comment block) and the cover (a picture block), as FLAC keeps them. A cover too large for a block is left out.
    var blocks: [(kind: UInt8, body: [UInt8])] {
        func little(_ n: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) } }
        func big(_ n: Int) -> [UInt8] { little(n).reversed() }
        func counted(_ text: String, _ number: (Int) -> [UInt8]) -> [UInt8] { number(text.utf8.count) + Array(text.utf8) }
        let words = [("TITLE", title), ("ARTIST", artist), ("ALBUM", album)].compactMap { name, value in
            value.flatMap { $0.isEmpty ? nil : "\(name)=\($0)" }
        }
        var out: [(kind: UInt8, body: [UInt8])] = [(4, counted("Stash", little) + little(words.count) + words.flatMap { counted($0, little) })]
        if let cover, !cover.isEmpty, cover.count < Flac.longest - 64 {
            let kind = cover.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
            // A front cover, with no words about it; its size and colours are left for the reader to find.
            out.append((6, big(3) + counted(kind, big) + big(0) + [UInt8](repeating: 0, count: 16) + big(cover.count) + Array(cover)))
        }
        return out
    }

    /// The front of a FLAC file with these words and this cover in place of its own. [start] is the file's first bytes, holding all its
    /// blocks; `sound` is where the frames begin in it. What else the file says about itself (where to seek, who made it) stays.
    public func front(for start: Data) throws -> (front: Data, sound: Int) {
        guard let (old, sound) = Flac.blocks([UInt8](start)), old.first?.kind == 0 else { throw NotFlac("the file isn't FLAC") }
        // Without the old words, cover and padding.
        let kept = old.filter { ![1, 4, 6].contains($0.kind) }
        return (Data(Flac.file(blocks: kept + blocks)), sound)
    }
}

/// MP4's boxes, as far as a FLAC stream needs them.
enum MP4 {
    static func be32(_ b: [UInt8], _ at: Int, _ within: Range<Int>) -> Int? {
        guard at >= within.lowerBound, at + 4 <= within.upperBound else { return nil }
        return Int(b[at]) << 24 | Int(b[at + 1]) << 16 | Int(b[at + 2]) << 8 | Int(b[at + 3])
    }

    /// The boxes directly inside [within]: each one's name and where its contents are. A box that runs past the end stops the walk.
    static func boxes(_ b: [UInt8], _ within: Range<Int>) -> [(kind: String, body: Range<Int>)] {
        var at = within.lowerBound, found: [(String, Range<Int>)] = []
        while let size = be32(b, at, within) {
            var start = at + 8, length = size
            guard start <= within.upperBound else { break }
            if size == 1 {
                // A size too large for four bytes follows the name, in eight.
                guard let high = be32(b, at + 8, within), let low = be32(b, at + 12, within), high < 1 << 20 else { break }
                (start, length) = (at + 16, high << 32 | low)
            } else if size == 0 { length = within.upperBound - at }
            guard length >= start - at, length <= within.upperBound - at else { break }
            found.append((String(decoding: b[at + 4..<at + 8], as: UTF8.self), start..<at + length))
            at += length
        }
        return found
    }

    static func child(_ b: [UInt8], of box: Range<Int>, _ kind: String) -> Range<Int>? { boxes(b, box).first { $0.kind == kind }?.body }

    /// How long a fragment's samples play, added up: each sample's own length (`trun`), else the fragment's usual one (`tfhd`).
    static func ticks(_ b: [UInt8], _ traf: Range<Int>) -> UInt64 {
        var usual: UInt64 = 0
        if let tfhd = child(b, of: traf, "tfhd"), let flags = be32(b, tfhd.lowerBound, tfhd).map({ $0 & 0xFF_FFFF }) {
            // After the flags and the track's number: where its data starts, which description it uses, then the usual length; each is
            // there only when its flag is set.
            let at = tfhd.lowerBound + 8 + (flags & 0x1 != 0 ? 8 : 0) + (flags & 0x2 != 0 ? 4 : 0)
            if flags & 0x8 != 0 { usual = UInt64(be32(b, at, tfhd) ?? 0) }
        }
        var ticks: UInt64 = 0
        for (kind, trun) in boxes(b, traf) where kind == "trun" {
            guard let flags = be32(b, trun.lowerBound, trun).map({ $0 & 0xFF_FFFF }), let count = be32(b, trun.lowerBound + 4, trun) else { continue }
            guard flags & 0x100 != 0 else { ticks &+= UInt64(count) &* usual; continue }
            // Each sample's fields in this order, each there only when its flag is set: length, size, flags, offset.
            var at = trun.lowerBound + 8 + (flags & 0x1 != 0 ? 4 : 0) + (flags & 0x4 != 0 ? 4 : 0)
            let step = [0x100, 0x200, 0x400, 0x800].filter { flags & $0 != 0 }.count * 4
            for _ in 0..<count {
                guard let length = be32(b, at, trun) else { break }
                ticks &+= UInt64(length)
                at += step
            }
        }
        return ticks
    }
}

/// Lossless sound that was downloaded, written as the FLAC file the library keeps.
public enum FlacFile {
    /// Writes a stream's pieces as one FLAC file at [out], with the song's words and cover. The pieces are read one at a time, in the
    /// order they play. Throws, leaving nothing at [out], when they aren't a FLAC stream.
    public static func write(first: URL, pieces: [URL], tags: FlacTags?, to out: URL) throws {
        let stream = try FlacStream(firstPiece: try Data(contentsOf: first))
        try writing(out) { file in
            // The length isn't known until every piece has passed: the start is written again then, in the same room.
            try file.write(contentsOf: stream.start(ticks: 0, tags: tags))
            var ticks: UInt64 = 0
            for piece in pieces {
                let read = try FlacStream.frames(of: try Data(contentsOf: piece, options: .mappedIfSafe))
                for frames in read.frames { try file.write(contentsOf: frames) }
                ticks &+= read.ticks
            }
            try file.seek(toOffset: 0)
            try file.write(contentsOf: stream.start(ticks: ticks, tags: tags))
        }
    }

    /// Writes a lossless file that came whole as a FLAC file at [out], with the song's words and cover in place of its own: a FLAC file,
    /// or an MP4 file that holds a FLAC stream. Throws, leaving nothing at [out], when it is neither.
    public static func write(whole file: URL, tags: FlacTags, to out: URL) throws {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        // The blocks are at the front; 16 MB leaves room for a very large cover.
        let head = try source.read(upToCount: 16 << 20) ?? Data()
        guard head.starts(with: Flac.mark) else { return try write(first: file, pieces: [file], tags: tags, to: out) }
        let (front, sound) = try tags.front(for: head)
        try writing(out) { to in
            try to.write(contentsOf: front)
            try source.seek(toOffset: UInt64(sound))
            while let part = try source.read(upToCount: 1 << 20), !part.isEmpty { try to.write(contentsOf: part) }
        }
    }

    private static func writing(_ out: URL, _ work: (FileHandle) throws -> Void) throws {
        guard FileManager.default.createFile(atPath: out.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let file = try FileHandle(forWritingTo: out)
            defer { try? file.close() }
            try work(file)
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }
}
