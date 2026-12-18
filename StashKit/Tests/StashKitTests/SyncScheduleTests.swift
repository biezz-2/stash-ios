import XCTest
@testable import StashKit

final class SyncScheduleTests: XCTestCase {
    private var calendar = Calendar(identifier: .gregorian)

    override func setUp() { calendar.timeZone = TimeZone(identifier: "America/New_York")! }

    /// December 2026: the 18th is a Friday.
    private func day(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }

    private func schedule(_ days: Int = SyncSchedule.daily, on: Bool = true) -> SyncSchedule {
        var s = SyncSchedule()
        s.isOn = on
        s.days = days
        return s
    }

    func testTheNextRun() {
        XCTAssertNil(schedule(on: false).next(after: day(18, 5), calendar: calendar))
        XCTAssertNil(schedule(0).next(after: day(18, 5), calendar: calendar))
        XCTAssertEqual(schedule().next(after: day(18, 5), calendar: calendar), day(18, 6))
        XCTAssertEqual(schedule().next(after: day(18, 6), calendar: calendar), day(19, 6))
        XCTAssertEqual(schedule(SyncSchedule.weekdays).next(after: day(18, 7), calendar: calendar), day(21, 6))
        XCTAssertEqual(schedule(SyncSchedule.weekends).next(after: day(20, 7), calendar: calendar), day(26, 6))
        // Only Fridays, asked just after this one.
        XCTAssertEqual(schedule(1 << 4).next(after: day(18, 7), calendar: calendar), day(25, 6))
    }

    func testAMissedRunIsDueUntilASync() {
        let s = schedule()
        XCTAssertTrue(s.isDue(at: day(18, 9), lastSync: day(17, 20), calendar: calendar))
        XCTAssertFalse(s.isDue(at: day(18, 9), lastSync: day(18, 6, 1), calendar: calendar))
        XCTAssertFalse(s.isDue(at: day(18, 5), lastSync: day(17, 20), calendar: calendar))
        XCTAssertTrue(s.isDue(at: day(18, 5), lastSync: nil, calendar: calendar))
        XCTAssertFalse(schedule(on: false).isDue(at: day(18, 9), lastSync: nil, calendar: calendar))
        XCTAssertFalse(schedule(0).isDue(at: day(18, 9), lastSync: nil, calendar: calendar))
        // Fridays only: last Friday's run still counts on Thursday.
        XCTAssertTrue(schedule(1 << 4).isDue(at: day(24, 9), lastSync: day(17, 9), calendar: calendar))
    }

    func testDays() {
        var s = schedule(0)
        s.toggle(6)
        XCTAssertTrue(s.includes(6) && !s.includes(0))
        s.toggle(6)
        XCTAssertEqual(s.days, 0)
    }

    func testTheHistoryKeepsTheLast30() throws {
        let store = try LibraryStore(path: NSTemporaryDirectory() + "stash-\(UUID().uuidString).db")
        for n in 1...33 {
            let start = Date(timeIntervalSince1970: Double(n * 100))
            try store.record(SyncRun(started: start, finished: start + 5, outcome: n == 33 ? .partly : .done, newSongs: n, playlists: 2, detail: n == 33 ? "why" : nil))
        }
        let runs = try store.runs()
        XCTAssertEqual(runs.map(\.newSongs), Array((4...33).reversed()))
        XCTAssertEqual(runs.first?.outcome, .partly)
        XCTAssertEqual(runs.first?.detail, "why")
        XCTAssertNil(runs.last?.detail)
    }
}
