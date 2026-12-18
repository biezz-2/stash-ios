import Foundation

/// When Auto-sync runs (Android's SyncPreferences): off until switched on, then every day at 6 over Wi-Fi.
public struct SyncSchedule: Codable, Equatable, Sendable {
    public var isOn = false
    /// Bit 0 is Monday, bit 6 Sunday.
    public var days = SyncSchedule.daily
    public var hour = 6, minute = 0
    public var wifiOnly = true

    public static let daily = 0b1111111, weekdays = 0b0011111, weekends = 0b1100000

    public init() {}

    public func includes(_ day: Int) -> Bool { days & (1 << day) != 0 }
    public mutating func toggle(_ day: Int) { days ^= 1 << day }

    /// The first run after [date]. Nil when it's off, or no day is picked.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? { run(from: date, steps: 0...7, calendar) { $0 > date } }

    /// Whether a run has come round since the last sync: iOS may not have let it happen on time.
    public func isDue(at now: Date, lastSync: Date?, calendar: Calendar = .current) -> Bool {
        guard let latest = run(from: now, steps: 0...7, calendar, back: true, where: { $0 <= now }) else { return false }
        return (lastSync ?? .distantPast) < latest
    }

    private func run(from date: Date, steps: ClosedRange<Int>, _ calendar: Calendar, back: Bool = false, where fits: (Date) -> Bool) -> Date? {
        guard isOn else { return nil }
        for step in steps {
            guard let day = calendar.date(byAdding: .day, value: back ? -step : step, to: date),
                  // Calendar counts from Sunday = 1.
                  includes((calendar.component(.weekday, from: day) + 5) % 7),
                  let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), fits(time) else { continue }
            return time
        }
        return nil
    }
}

/// A sync that has ended, for the history.
public struct SyncRun: Identifiable, Equatable, Sendable {
    public enum Outcome: String, Sendable { case done, partly, failed, stopped }
    public var id: Int64 = 0
    public let started, finished: Date
    public let outcome: Outcome
    public let newSongs, playlists: Int
    /// What couldn't be done, in words.
    public let detail: String?

    public init(started: Date, finished: Date, outcome: Outcome, newSongs: Int, playlists: Int, detail: String?) {
        self.started = started; self.finished = finished; self.outcome = outcome
        self.newSongs = newSongs; self.playlists = playlists; self.detail = detail
    }
}

extension LibraryStore {
    /// The newest first.
    public func runs() throws -> [SyncRun] {
        try db.query("SELECT id, started_at, finished_at, outcome, new_songs, playlists, detail FROM sync_runs ORDER BY id DESC") { r in
            var run = SyncRun(started: Date(timeIntervalSince1970: r.real(1) ?? 0), finished: Date(timeIntervalSince1970: r.real(2) ?? 0),
                              outcome: r.text(3).flatMap(SyncRun.Outcome.init) ?? .failed, newSongs: Int(r.int(4)), playlists: Int(r.int(5)), detail: r.text(6))
            run.id = r.int(0)
            return run
        }
    }

    /// Adds a run and lets the oldest go: the last 30 are kept.
    public func record(_ run: SyncRun) throws {
        try db.run("INSERT INTO sync_runs (started_at, finished_at, outcome, new_songs, playlists, detail) VALUES (?, ?, ?, ?, ?, ?)",
                   [.real(run.started.timeIntervalSince1970), .real(run.finished.timeIntervalSince1970), .text(run.outcome.rawValue),
                    .int(Int64(run.newSongs)), .int(Int64(run.playlists)), run.detail.map { .text($0) } ?? .null])
        try db.run("DELETE FROM sync_runs WHERE id NOT IN (SELECT id FROM sync_runs ORDER BY id DESC LIMIT 30)")
    }
}
