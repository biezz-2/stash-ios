import StashKit
import XCTest
@testable import Stash

@MainActor
final class DiagnosticsTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "diagnostics-tests")
        defaults.removePersistentDomain(forName: "diagnostics-tests")
    }

    private struct SignedIn: SignInStore {
        func read(_ name: String) -> Data? {
            Data(#"{"secret":"s3cret","profile":{"id":"ada-id","name":"Ada Lovelace"},"expired":\#(name == "youtubeMusic")}"#.utf8)
        }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }

    func testTheReportSaysHowThingsStandAndNamesNobody() async throws {
        let library = Library(folder: folder), settings = DownloadSettings(source: nil, defaults: defaults)
        let accounts = Accounts(store: SignedIn(), defaults: defaults) { _, _ in AccountProfile(id: "ada-id", name: "Ada Lovelace") }
        let journal = Journal(), crashes = Crashes(folder: folder.appending(path: "crashes"))
        journal.open(in: folder.appending(path: "log"))
        for n in 1...300 { journal.note("app", "line \(n)") }
        let downloads = Downloads(library: library, defaults: defaults, settings: settings, watchesNetwork: false)
        let page = Diagnostics(library: library, accounts: accounts, sync: SyncModel(folder: folder, accounts: accounts, defaults: defaults), downloads: downloads,
                               settings: settings, journal: journal, crashes: crashes)
        var report = await page.report()
        for wanted in ["== Stash ==\nTime: ", "Spotify: connected\n", "YouTube Music: sign-in expired\n", "Tidal downloads: not in this build\n", "Songs: 0, liked 0, file missing 0",
                       "== Recent sync history ==\nnone", "Downloads: From YouTube\n", "Auto-sync: Off", "== Recent crash reports ==\nnone", "app: line 300"] {
            XCTAssertTrue(report.shown.contains(wanted), "\(wanted) is not in \(report.shown.prefix(1500))")
        }
        // The page shows the end of the log; what is shared has all of it.
        XCTAssertFalse(report.shown.contains("app: line 100\n"))
        XCTAssertTrue(report.shared.contains("app: line 1\n"))
        for secret in ["s3cret", "Ada", "ada-id"] { XCTAssertFalse(report.shared.contains(secret), secret) }

        crashes.keep("Stash +183288", at: Date())
        report = await page.report()
        XCTAssertTrue(report.shown.contains("== Recent crash reports ==\nStash +183288\n"))
    }

    func testCrashesAreKeptTheNewestFirstAndSoIsHowTheLastRunEnded() throws {
        let crashes = Crashes(folder: folder)
        XCTAssertEqual(crashes.files, [])
        for day in 1...7 { crashes.keep("crash \(day)", at: Date(timeIntervalSince1970: Double(day) * 86_400)) }
        XCTAssertEqual(try crashes.files.map { try String(contentsOf: $0, encoding: .utf8) }, ["crash 7", "crash 6", "crash 5", "crash 4", "crash 3"])
        XCTAssertFalse(crashes.isOnScreen)
        crashes.isOnScreen = true
        XCTAssertTrue(Crashes(folder: folder).isOnScreen)
        crashes.isOnScreen = false
        XCTAssertFalse(crashes.isOnScreen)
    }

    func testTheFontsNoticesAreInTheApp() throws {
        let text = try String(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "Notices", withExtension: "txt")), encoding: .utf8)
        for wanted in ["The Inter Project Authors", "The Space Grotesk Project Authors", "SIL OPEN FONT LICENSE Version 1.1", "OTHER DEALINGS IN THE FONT SOFTWARE."] { XCTAssertTrue(text.contains(wanted), wanted) }
    }
}
