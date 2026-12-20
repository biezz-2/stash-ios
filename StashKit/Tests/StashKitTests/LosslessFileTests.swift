import XCTest
@testable import StashKit

/// A FLAC stream in pieces, made by hand as Tidal's are.
private enum Made {
    static func box(_ kind: String, _ body: [UInt8]) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: (body.count + 8) >> $0) } + Array(kind.utf8) + body
    }
    static func big(_ n: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) } }

    /// STREAMINFO for 44.1 kHz, 2 channels, 16 bits, saying it is [samples] long.
    static func facts(_ samples: UInt64) -> [UInt8] {
        let packed: UInt64 = 44_100 << 44 | 1 << 41 | 15 << 36 | samples
        let start: [UInt8] = [0x10, 0x00, 0x10, 0x00, 0, 0, 0, 0, 0, 0]
        let middle: [UInt8] = (0..<8).map { UInt8(truncatingIfNeeded: packed >> UInt64(56 - $0 * 8)) }
        return start + middle + [UInt8](repeating: 0, count: 16)
    }

    static func first(samples: UInt64 = 0, withComment: Bool = false, clock: Int = 44_100, codec: String = "fLaC") -> Data {
        var blocks = [withComment ? 0x00 : 0x80, 0, 0, 34] + facts(samples)
        if withComment { blocks += [0x84, 0, 0, 4, 1, 2, 3, 4] }
        let entry = box(codec, [UInt8](repeating: 0, count: 28) + box("dfLa", [0, 0, 0, 0] + blocks))
        let stsd = box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + entry)
        let mdhd = box("mdhd", [UInt8](repeating: 0, count: 12) + big(clock) + [UInt8](repeating: 0, count: 8))
        return Data(box("ftyp", Array("isom".utf8)) + box("moov", box("trak", box("mdia", mdhd + box("minf", box("stbl", stsd))))))
    }

    /// A piece whose samples each say how long they are.
    static func piece(_ frames: String, _ lengths: [Int]) -> Data {
        let tfhd = box("tfhd", [0, 0, 0, 0, 0, 0, 0, 1])
        let trun = box("trun", [0, 0, 0x03, 0x00] + big(lengths.count) + lengths.flatMap { big($0) + big(9) })
        return Data(box("moof", box("traf", tfhd + trun)) + box("mdat", Array(frames.utf8)))
    }
}

final class FlacStreamTests: XCTestCase {
    private func said(_ start: Data) -> UInt64 {
        let b = [UInt8](start)
        return UInt64(b[21] & 0x0F) << 32 | UInt64(b[22]) << 24 | UInt64(b[23]) << 16 | UInt64(b[24]) << 8 | UInt64(b[25])
    }

    func testTheFirstPieceBecomesTheStartOfAFlacFile() throws {
        let stream = try FlacStream(firstPiece: Made.first())
        XCTAssertEqual(stream.sampleRate, 44_100)
        let start = [UInt8](stream.start(ticks: 0, tags: nil))
        XCTAssertEqual(Array(start[0..<4]), Array("fLaC".utf8))
        // The stream's facts, and nothing after them.
        XCTAssertEqual(start.count, 4 + 4 + 34)
        XCTAssertEqual(Array(start[4..<8]), [0x80, 0, 0, 34])
        XCTAssertEqual(Array(start[8...]), Made.facts(0))
    }

    func testTheLengthIsWrittenOnlyWhenTheStreamDidNotSayIt() throws {
        let unknown = try FlacStream(firstPiece: Made.first())
        let start = unknown.start(ticks: 10_000_000, tags: nil)
        XCTAssertEqual(said(start), 10_000_000)
        // The sample rate, channels and bit depth beside it are as they were.
        XCTAssertEqual([UInt8](start)[8..<21], Made.facts(0)[0..<13])
        XCTAssertEqual([UInt8](start)[21] & 0xF0, Made.facts(0)[13] & 0xF0)
        XCTAssertEqual(said(try FlacStream(firstPiece: Made.first(samples: 777)).start(ticks: 10_000_000, tags: nil)), 777)
        // A clock that isn't the sample rate: 2 s of a 1000-a-second clock is 88,200 samples.
        XCTAssertEqual(said(try FlacStream(firstPiece: Made.first(clock: 1000)).start(ticks: 2000, tags: nil)), 88_200)
    }

    func testAPieceGivesItsFramesAndItsLength() throws {
        let (frames, ticks) = try FlacStream.frames(of: Made.piece("FRAMEDATA", [4096, 4096, 1000]))
        XCTAssertEqual(frames, [Data("FRAMEDATA".utf8)])
        XCTAssertEqual(ticks, 9192)
        // The fragment's usual length counts for each sample that doesn't say its own.
        let tfhd = Made.box("tfhd", [0, 0, 0, 0x08, 0, 0, 0, 1, 0, 0, 0x10, 0]), trun = Made.box("trun", [0, 0, 0, 0, 0, 0, 0, 3])
        let usual = Data(Made.box("moof", Made.box("traf", tfhd + trun)) + Made.box("mdat", [1]))
        XCTAssertEqual(try FlacStream.frames(of: usual).ticks, 3 * 4096)
    }

    func testWhatIsNotAFlacStreamIsRefusedInWords() {
        XCTAssertThrowsError(try FlacStream(firstPiece: Data("not an mp4 at all".utf8)))
        XCTAssertThrowsError(try FlacStream(firstPiece: Data(Made.box("moov", Made.box("trak", []))))) { XCTAssertEqual($0 as? NotFlac, NotFlac("the first piece has no track")) }
        XCTAssertThrowsError(try FlacStream(firstPiece: Made.first(codec: "mp4a"))) { XCTAssertEqual($0 as? NotFlac, NotFlac("the stream isn't FLAC")) }
        XCTAssertThrowsError(try FlacStream.frames(of: Data(Made.box("moof", []))))
        // A box that says it runs past the end stops the reading; it never reads outside.
        XCTAssertThrowsError(try FlacStream.frames(of: Data([0, 0, 1, 0] + Array("mdat".utf8) + [1, 2, 3])))
        XCTAssertThrowsError(try FlacStream.frames(of: Data([0, 0, 0, 1] + Array("mdat".utf8) + [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])))
    }

    func testTheWordsAndCoverWrittenAreTheOnesReadBack() throws {
        let cover = Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 7, count: 300))
        let tags = FlacTags(title: "Año Nuevo", artist: "Ann, Bob", album: "Record", cover: cover)
        // The stream's own comment block goes: the song's words take its place.
        let stream = try FlacStream(firstPiece: Made.first(withComment: true))
        let (frames, ticks) = try FlacStream.frames(of: Made.piece("FRAMEDATA", [4096]))
        let file = stream.start(ticks: ticks, tags: tags) + frames[0]
        XCTAssertEqual(FlacTags(file), tags)
        XCTAssertEqual(said(file), 4096)
        // Exactly one block says it is the last, and the sound follows it.
        let (blocks, sound) = try XCTUnwrap(Flac.blocks([UInt8](file)))
        XCTAssertEqual(blocks.map(\.kind), [0, 4, 6])
        XCTAssertEqual(Data([UInt8](file)[sound...]), Data("FRAMEDATA".utf8))
        // No album and no cover: neither is written.
        let bare = stream.start(ticks: 0, tags: FlacTags(title: "T", artist: "A", album: "", cover: nil))
        XCTAssertEqual(try XCTUnwrap(Flac.blocks([UInt8](bare))).blocks.map(\.kind), [0, 4])
        XCTAssertEqual(FlacTags(bare), FlacTags(title: "T", artist: "A", album: nil, cover: nil))
    }

    /// A real stream, cut in pieces by ffmpeg: 6 s of 44.1 kHz stereo. Two pieces give their samples one usual length, the third gives
    /// each its own.
    private func real(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/flac_stream")))
    }

    func testARealStreamBecomesTheFileItsFramesMake() throws {
        let first = try real("first.mp4"), pieces = try ["piece1.m4s", "piece2.m4s", "piece3.m4s"].map(real)
        let stream = try FlacStream(firstPiece: first)
        var sound = Data(), ticks: UInt64 = 0
        for piece in pieces {
            let read = try FlacStream.frames(of: piece)
            for frames in read.frames { sound += frames }
            ticks += read.ticks
        }
        XCTAssertEqual(ticks, 6 * 44_100)
        let file = stream.start(ticks: ticks, tags: nil) + sound
        XCTAssertEqual(said(file), 264_600)
        // The very bytes of a file made apart from this code, which ffmpeg decodes to the stream's own samples.
        XCTAssertEqual(SHA256.hash([UInt8](file)).map { String(format: "%02x", $0) }.joined(), "ce283e31c89e9496d9d12f0e881d9f8a95a4ae73b339e068b0569e0ff1925840")
        // The stream as one file reads the same.
        let whole = first + pieces.joined()
        let all = try FlacStream.frames(of: whole)
        XCTAssertEqual(try FlacStream(firstPiece: whole).start(ticks: all.ticks, tags: nil) + all.frames.joined(), file)
    }

    func testDownloadedPiecesAndWholeFilesAreWrittenAsTheFlacFileTheLibraryKeeps() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func fixture(_ name: String) throws -> URL { try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/flac_stream")) }
        func hash(_ file: URL) throws -> String { SHA256.hash([UInt8](try Data(contentsOf: file))).map { String(format: "%02x", $0) }.joined() }
        let first = try fixture("first.mp4"), pieces = try ["piece1.m4s", "piece2.m4s", "piece3.m4s"].map(fixture)
        let bare = folder.appendingPathComponent("bare.flac")
        try FlacFile.write(first: first, pieces: pieces, tags: nil, to: bare)
        XCTAssertEqual(try hash(bare), "ce283e31c89e9496d9d12f0e881d9f8a95a4ae73b339e068b0569e0ff1925840")

        // With the song's words and cover: the same sound behind them, and the length in its place.
        let tags = FlacTags(title: "Song", artist: "Ann", album: "Record", cover: Data([0xFF, 0xD8, 0xFF, 1, 2, 3]))
        let named = folder.appendingPathComponent("named.flac")
        try FlacFile.write(first: first, pieces: pieces, tags: tags, to: named)
        let file = try Data(contentsOf: named), plain = try Data(contentsOf: bare)
        XCTAssertEqual(FlacTags(file), tags)
        XCTAssertEqual(said(file), 264_600)
        XCTAssertEqual(file.suffix(plain.count - 42), plain.dropFirst(42))

        // A FLAC file that came whole takes the words; so does the stream as one MP4 file.
        let whole = folder.appendingPathComponent("whole.flac"), again = FlacTags(title: "Other", artist: "Bob", album: nil, cover: nil)
        try FlacFile.write(whole: named, tags: again, to: whole)
        XCTAssertEqual(FlacTags(try Data(contentsOf: whole)), again)
        XCTAssertEqual(try Data(contentsOf: whole).suffix(plain.count - 42), plain.dropFirst(42))
        let oneFile = folder.appendingPathComponent("stream.mp4"), fromOne = folder.appendingPathComponent("from-one.flac")
        try (try [first] + pieces).reduce(Data()) { $0 + (try Data(contentsOf: $1)) }.write(to: oneFile)
        try FlacFile.write(whole: oneFile, tags: tags, to: fromOne)
        XCTAssertEqual(try Data(contentsOf: fromOne), file)

        // What isn't lossless sound leaves no file behind.
        let not = folder.appendingPathComponent("not.flac")
        XCTAssertThrowsError(try FlacFile.write(whole: pieces[0], tags: tags, to: not))
        XCTAssertThrowsError(try FlacFile.write(first: first, pieces: [first], tags: tags, to: not))
        XCTAssertFalse(FileManager.default.fileExists(atPath: not.path))
    }

    func testAWholeFlacFileTakesNewWordsAndKeepsItsSound() throws {
        // Its facts, where to seek, old words, an old cover and padding, then the sound.
        let old = Flac.file(blocks: [(0, Made.facts(123)), (3, [9, 9, 9]), (4, [0, 0, 0, 0, 0, 0, 0, 0]), (6, [1]), (1, [0, 0, 0, 0])]) + Array("SOUND".utf8)
        let tags = FlacTags(title: "New", artist: "Them", album: "It", cover: Data([0x89, 0x50, 0x4E, 0x47, 1, 2]))
        let (front, sound) = try tags.front(for: Data(old))
        XCTAssertEqual(Array(old[sound...]), Array("SOUND".utf8))
        let file = front + Data(old[sound...])
        XCTAssertEqual(FlacTags(file), tags)
        XCTAssertEqual(try XCTUnwrap(Flac.blocks([UInt8](file))).blocks.map(\.kind), [0, 3, 4, 6])
        XCTAssertEqual(said(file), 123)
        // Not FLAC, or cut off inside its blocks: refused, never guessed at.
        XCTAssertThrowsError(try tags.front(for: Data("ID3 something else".utf8)))
        XCTAssertThrowsError(try tags.front(for: Data(old.prefix(60))))
    }
}

final class DashTests: XCTestCase {
    private let from = URL(string: "https://stash.example/v1/t/dash/1.mpd?exp=9")!

    /// A list as Tidal writes them: whole, signed addresses with `&amp;`, and repeats.
    private func tidal(_ timeline: String, media: String = "https://sp.example/a/$Number$.mp4?token=x&amp;sig=y~z", more: String = "") -> String {
        """
        <?xml version='1.0' encoding='UTF-8'?>
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT3M34.048S">
         <Period id="0"><AdaptationSet id="0" contentType="audio" mimeType="audio/mp4">
          <Representation id="0" codecs="flac" bandwidth="1653274" audioSamplingRate="44100">\(more)
           <SegmentTemplate timescale="44100" initialization="https://sp.example/a/0.mp4?token=x&amp;sig=y~z" media="\(media)" startNumber="1">
            <SegmentTimeline>\(timeline)</SegmentTimeline>
           </SegmentTemplate>
          </Representation>
         </AdaptationSet></Period>
        </MPD>
        """
    }

    func testTidalsListIsReadInOrderWithItsLength() throws {
        let plan = try Dash.plan(tidal(#"<S d="176128" r="2"/><S d="86016"/>"#), from: from)
        XCTAssertEqual(plan.first.absoluteString, "https://sp.example/a/0.mp4?token=x&sig=y~z")
        XCTAssertEqual(plan.pieces.map(\.absoluteString), (1...4).map { "https://sp.example/a/\($0).mp4?token=x&sig=y~z" })
        XCTAssertEqual(plan.durationMs, (3 * 176_128 + 86_016) * 1000 / 44_100)
        // A 30-second preview shows before anything is fetched.
        XCTAssertEqual(try Dash.plan(tidal(#"<S d="176128" r="6"/><S d="86016"/>"#), from: from).durationMs, 29_907)
    }

    func testNumbersStartWhereTheListSaysAndAreWrittenAsItSays() throws {
        let text = tidal("<S d='10'/><S d='10'/>", media: "seg-$Number%05d$.m4s").replacingOccurrences(of: #"startNumber="1""#, with: #"startNumber="9""#)
        // Addresses that aren't whole are read from where the list came from.
        XCTAssertEqual(try Dash.plan(text.replacingOccurrences(of: "https://sp.example/a/0.mp4?token=x&amp;sig=y~z", with: "init.mp4"), from: from).pieces.map(\.absoluteString),
                       ["https://stash.example/v1/t/dash/seg-00009.m4s", "https://stash.example/v1/t/dash/seg-00010.m4s"])
        // Or from the base the list names.
        let based = try Dash.plan(tidal("<S d='10'/>", media: "$Number$.m4s", more: "<BaseURL> https://cdn.example/x/ </BaseURL>"), from: from)
        XCTAssertEqual(based.pieces.map(\.absoluteString), ["https://cdn.example/x/1.m4s"])
        XCTAssertEqual(try Dash.numbered("a$$b-$Number$-$Number%03d$", 7), "a$b-7-007")
        // A prefixed list reads the same.
        let prefixed = tidal("<mpd:S d='10' r='1'/>").replacingOccurrences(of: "<Segment", with: "<mpd:Segment").replacingOccurrences(of: "</Segment", with: "</mpd:Segment")
        XCTAssertEqual(try Dash.plan(prefixed, from: from).pieces.count, 2)
    }

    func testAPieceWithoutALengthLeavesOnlyTheLengthUnknown() throws {
        let plan = try Dash.plan(tidal(#"<S d="100"/><S r="1"/>"#), from: from)
        XCTAssertEqual(plan.pieces.count, 3)
        XCTAssertNil(plan.durationMs)
    }

    func testWhatItDoesNotKnowIsAnErrorNotAGuess() {
        func why(_ text: String) -> String? {
            do { _ = try Dash.plan(text, from: from); return nil } catch { return (error as? DashProblem)?.why ?? "\(error)" }
        }
        XCTAssertEqual(why("<MPD></MPD>"), "no SegmentTemplate")
        XCTAssertEqual(why(tidal(#"<S d="1" r="-1"/>"#)), "a repeat this can't read")
        XCTAssertEqual(why(tidal(#"<S d="1" r="10000"/>"#)), "too many pieces")
        XCTAssertEqual(why(tidal(#"<S d="1" r="9999"/><S d="1"/>"#)), "too many pieces")
        XCTAssertNil(why(tidal(#"<S d="1" r="9999"/>"#)))
        XCTAssertEqual(why(tidal("")), "an empty SegmentTimeline")
        XCTAssertEqual(why(tidal("<S d='1'/>", media: "https://sp.example/$Time$.mp4")), "a template word this can't read")
        XCTAssertEqual(why(tidal("<S d='1'/>", media: "https://sp.example/one.mp4")), "the media template has no $Number$")
        XCTAssertEqual(why(tidal("<S d='1'/>", media: "https://sp.example/$RepresentationID$/$Number$.mp4")), "a template word this can't read")
        XCTAssertEqual(why(tidal("<S d='1'/>").replacingOccurrences(of: "</SegmentTimeline>", with: "")), "no SegmentTimeline")
        XCTAssertEqual(why(tidal("<S d='1'/>", media: "ftp://sp.example/$Number$.mp4")), "a piece's address this can't read")
        XCTAssertEqual(why(tidal("<S d='1'/>").replacingOccurrences(of: #"startNumber="1""#, with: #"startNumber="one""#)), "bad startNumber")
    }
}
