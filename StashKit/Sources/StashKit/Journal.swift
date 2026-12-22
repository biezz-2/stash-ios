import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What Stash did lately, a line each, in two small files on this phone. Nothing sends them anywhere: they leave the phone only inside a
/// report the listener shares.
public final class Journal: @unchecked Sendable {
    public static let shared = Journal()

    /// The newest of the two files grows to this before the older one goes.
    private let limit: Int
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var folder: URL?
    private var file: FileHandle?
    private var size = 0

    public init(limit: Int = 256 * 1024, now: @escaping @Sendable () -> Date = { Date() }) { self.limit = limit; self.now = now }

    private static func newest(_ folder: URL) -> URL { folder.appendingPathComponent("log.txt") }
    private static func older(_ folder: URL) -> URL { folder.appendingPathComponent("log-older.txt") }

    /// Writes to [folder] from now on, after what is there. Until then notes go nowhere.
    public func open(in folder: URL) {
        lock.withLock {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.folder = folder
            reopen()
        }
    }

    /// One line: when, what part of Stash, and what happened there.
    public func note(_ part: String, _ what: String) {
        lock.withLock {
            guard let folder, file != nil else { return }
            if size > limit {
                try? file?.close()
                try? FileManager.default.removeItem(at: Self.older(folder))
                try? FileManager.default.moveItem(at: Self.newest(folder), to: Self.older(folder))
                reopen()
            }
            let line = Data("\(Self.stamp(now())) \(part): \(what.replacingOccurrences(of: "\n", with: " "))\n".utf8)
            // A full phone: Stash goes on without its log.
            guard (try? file?.write(contentsOf: line)) != nil else { return }
            size += line.count
        }
    }

    /// Everything that is kept, the oldest first.
    public func text() -> String {
        lock.withLock {
            guard let folder else { return "" }
            return [Self.older(folder), Self.newest(folder)].compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined()
        }
    }

    private func reopen() {
        guard let folder else { return }
        let path = Self.newest(folder)
        if !FileManager.default.fileExists(atPath: path.path) { FileManager.default.createFile(atPath: path.path, contents: nil) }
        file = try? FileHandle(forWritingTo: path)
        size = Int((try? file?.seekToEnd()) ?? 0)
    }

    /// The time in UTC, as a report says it.
    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f.string(from: date)
    }

    /// [send], with a line for each answer: which page of which service, and how it went. Never what was sent or what came back.
    public func noting(_ part: String, _ send: @escaping Send) -> Send {
        { [self] request in
            let started = now()
            func took() -> String { "\(Int(now().timeIntervalSince(started) * 1000)) ms" }
            do {
                let (data, response) = try await send(request)
                note(part, "\(Self.page(request)) \(response.statusCode), \(data.count) bytes, \(took())")
                return (data, response)
            } catch {
                note(part, "\(Self.page(request)) failed after \(took()): \(Self.words(error))")
                throw error
            }
        }
    }

    /// "GET api.example.com/v1/search": an address without what is asked of it, where secrets can be. Spotify asks everything of one page,
    /// under a name.
    static func page(_ request: URLRequest) -> String {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "?" }
        let name = parts.queryItems?.first { $0.name == "operationName" }?.value.map { " (\($0))" } ?? ""
        return "\(request.httpMethod ?? "GET") \(parts.host ?? "")\(parts.path)\(name)"
    }

    /// An error in few words. The system's own description of a network error carries the whole address.
    public static func words(_ error: any Error) -> String {
        if let error = error as? URLError { return "URLError \(error.code.rawValue)" }
        return "\(error)"
    }
}
