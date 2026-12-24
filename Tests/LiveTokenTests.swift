import StashKit
import XCTest
@testable import Stash

/// Throwaway: the app's own steps towards Spotify, signed out, over the real network. Says how each was answered, never with what.
@MainActor
final class LiveTokenTests: XCTestCase {
    func testTheStepsBeforeAnySignIn() async throws {
        Journal.shared.note("live", "from here")
        let client = try Accounts.make(.spotify, "")
        do { _ = try await client.profile(); print("TEST live: the profile was answered") } catch { print("TEST live: ended with \(Journal.words(error))") }
        print("TEST live: Spotify gave a token: \(await client.isSignedIn)")
        let lines = Journal.shared.text().components(separatedBy: "live: from here").last ?? ""
        for line in lines.split(separator: "\n") where line.contains("Spotify: ") { print("TEST live: \(line)") }
        fflush(stdout)
    }
}
