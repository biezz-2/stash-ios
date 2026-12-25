import Foundation
import XCTest
@testable import StashKit

final class SyncCryptoTests: XCTestCase {
    private struct AccountVectors: Decodable {
        struct AccountKey: Decodable {
            let pkcs8: String
            let pub: String
        }
        struct Recovery: Decodable {
            let code: String
            let typed: String
            let bytes: String
            let recAuth: String
            let recWrap: String
            let recHash: String
        }
        struct VaultCase: Decodable {
            let aad: String
            let key: String
            let vault: SyncVault
        }
        struct Case: Decodable {
            let `case`: String
            let name: String
            let password: String
            let passwordUtf8Hex: String
            let kdf: SyncKdf
            let root: String
            let authKey: String
            let wrapKey: String
            let authHash: String
            let recovery: Recovery
            let vaultPw: VaultCase
            let vaultRc: VaultCase
        }
        let v: Int
        let accountKey: AccountKey
        let cases: [Case]
    }

    private func loadAccountVectors() throws -> AccountVectors {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "account-vectors", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(AccountVectors.self, from: data)
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    func testRFC9106Argon2idVector() throws {
        // RFC 9106 Section 5.3 Argon2id test vector (p=4, m=32, t=3, tagLen=32)
        let pwd = [UInt8](repeating: 0x01, count: 32)
        let salt = [UInt8](repeating: 0x02, count: 16)
        let secret = [UInt8](repeating: 0x03, count: 8)
        let ad = [UInt8](repeating: 0x04, count: 12)
        let tag = try Argon2id.hash(password: pwd, salt: salt, m: 32, t: 3, p: 4, tagLength: 32, secret: secret, ad: ad)
        XCTAssertEqual(hex(tag), "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659")
    }

    func testOfficialAccountVectorsMatchByteForByte() throws {
        let vectors = try loadAccountVectors()
        let pkcs8 = try SyncCrypto.unb64(vectors.accountKey.pkcs8)
        XCTAssertEqual(vectors.cases.count, 3)

        for tc in vectors.cases {
            // 1. Unicode NFC password encoding
            let pwdBytes = SyncAccountCrypto.passwordBytes(tc.password)
            XCTAssertEqual(hex(pwdBytes), tc.passwordUtf8Hex, "NFC mismatch for \(tc.case)")

            // 2. Argon2id + HKDF-SHA256 derivation
            let derived = try SyncAccountCrypto.derivePassword(tc.password, kdf: tc.kdf)
            XCTAssertEqual(SyncCrypto.b64u(derived.root), tc.root, "root mismatch for \(tc.case)")
            XCTAssertEqual(SyncCrypto.b64u(derived.authKey), tc.authKey, "authKey mismatch for \(tc.case)")
            XCTAssertEqual(SyncCrypto.b64u(derived.wrapKey), tc.wrapKey, "wrapKey mismatch for \(tc.case)")
            XCTAssertEqual(derived.authHash, tc.authHash, "authHash mismatch for \(tc.case)")

            // 3. Recovery code parsing, formatting, and HKDF derivation
            let rec = try SyncAccountCrypto.deriveRecovery(code: tc.recovery.typed, saltBase64URL: tc.kdf.salt)
            XCTAssertEqual(SyncCrypto.b64u(rec.bytes), tc.recovery.bytes, "recovery bytes mismatch for \(tc.case)")
            XCTAssertEqual(try SyncAccountCrypto.formatRecoveryCode(rec.bytes), tc.recovery.code, "recovery format mismatch for \(tc.case)")
            XCTAssertEqual(SyncCrypto.b64u(rec.recAuth), tc.recovery.recAuth, "recAuth mismatch for \(tc.case)")
            XCTAssertEqual(SyncCrypto.b64u(rec.recWrap), tc.recovery.recWrap, "recWrap mismatch for \(tc.case)")
            XCTAssertEqual(rec.recHash, tc.recovery.recHash, "recHash mismatch for \(tc.case)")

            // 4. Password vault (AAD, exact seal, open, and tamper rejection)
            XCTAssertEqual(SyncAccountCrypto.vaultAAD(name: tc.name, kind: .password), tc.vaultPw.aad)
            let pwNonce = try SyncCrypto.unb64(tc.vaultPw.vault.n)
            let sealedPw = try SyncAccountCrypto.sealVault(key: derived.wrapKey, nonce: pwNonce, name: tc.name, kind: .password, pkcs8: pkcs8)
            XCTAssertEqual(sealedPw, tc.vaultPw.vault, "vaultPw seal mismatch for \(tc.case)")
            let openedPw = try SyncAccountCrypto.openVault(key: derived.wrapKey, name: tc.name, kind: .password, vault: tc.vaultPw.vault)
            XCTAssertEqual(openedPw, pkcs8, "vaultPw open mismatch for \(tc.case)")

            // 5. Recovery vault (AAD, exact seal, open)
            XCTAssertEqual(SyncAccountCrypto.vaultAAD(name: tc.name, kind: .recovery), tc.vaultRc.aad)
            let rcNonce = try SyncCrypto.unb64(tc.vaultRc.vault.n)
            let sealedRc = try SyncAccountCrypto.sealVault(key: rec.recWrap, nonce: rcNonce, name: tc.name, kind: .recovery, pkcs8: pkcs8)
            XCTAssertEqual(sealedRc, tc.vaultRc.vault, "vaultRc seal mismatch for \(tc.case)")
            let openedRc = try SyncAccountCrypto.openVault(key: rec.recWrap, name: tc.name, kind: .recovery, vault: tc.vaultRc.vault)
            XCTAssertEqual(openedRc, pkcs8, "vaultRc open mismatch for \(tc.case)")

            // 6. Wrong AAD (mismatched vault kind or account name) must fail authentication
            XCTAssertThrowsError(try SyncAccountCrypto.openVault(key: derived.wrapKey, name: tc.name, kind: .recovery, vault: tc.vaultPw.vault))
            XCTAssertThrowsError(try SyncAccountCrypto.openVault(key: derived.wrapKey, name: "other_user", kind: .password, vault: tc.vaultPw.vault))
        }
    }

    func testStrictBase64URL() throws {
        XCTAssertEqual(SyncCrypto.b64u([]), "")
        XCTAssertEqual(try SyncCrypto.unb64(""), [])
        for sample in [[UInt8]([0]), [0, 1], [0, 1, 2], [0xFF, 0xFE, 0xFD, 0xFC]] {
            XCTAssertEqual(try SyncCrypto.unb64(SyncCrypto.b64u(sample)), sample)
        }
        // Reject padding, standard base64 chars, whitespace, length 4n+1, and non-zero trailing bits
        for bad in ["AA==", "AA=", "ab+c", "ab/c", " abcd", "a", "AB", "AAB"] {
            XCTAssertThrowsError(try SyncCrypto.unb64(bad), "Expected failure for '\(bad)'")
        }
    }

    func testKdfBoundsAndAccountNames() {
        let validSalt = SyncCrypto.b64u([UInt8](0..<16))
        XCTAssertNoThrow(try SyncKdf(m: 65_536, t: 3, p: 1, salt: validSalt).checked())
        XCTAssertThrowsError(try SyncKdf(alg: "scrypt", m: 65_536, t: 3, p: 1, salt: validSalt).checked())
        XCTAssertThrowsError(try SyncKdf(m: 16_384, t: 3, p: 1, salt: validSalt).checked())
        XCTAssertThrowsError(try SyncKdf(m: 512_000, t: 3, p: 1, salt: validSalt).checked())
        XCTAssertThrowsError(try SyncKdf(m: 65_536, t: 1, p: 1, salt: validSalt).checked())
        XCTAssertThrowsError(try SyncKdf(m: 65_536, t: 3, p: 5, salt: validSalt).checked())
        XCTAssertThrowsError(try SyncKdf(m: 65_536, t: 3, p: 1, salt: SyncCrypto.b64u([UInt8](0..<8))).checked())

        XCTAssertTrue(SyncAccountCrypto.isAccountName("listener_one"))
        XCTAssertFalse(SyncAccountCrypto.isAccountName("ab"))
        XCTAssertFalse(SyncAccountCrypto.isAccountName("Upper_Case"))
        XCTAssertEqual(SyncAccountCrypto.typedName("  My-User_01! "), "myuser_01")
        XCTAssertTrue(SyncAccountCrypto.isReserved("stash"))
        XCTAssertFalse(SyncAccountCrypto.isReserved("listener_one"))
    }

    func testSyncAADAndPlaces() {
        XCTAssertEqual(SyncCrypto.aad(spaceId: "s_abc", epoch: 1, place: SyncPlace.log), "stash-sync/1|s_abc|1|log")
        XCTAssertEqual(SyncCrypto.aad(spaceId: "s_abc", epoch: 2, place: SyncPlace.snapshot(uptoSeq: 42, part: 0, count: 3)), "stash-sync/1|s_abc|2|snapshot:42:0/3")
        XCTAssertEqual(SyncPlace.remoteCmd(from: "d_phone", to: "d_pc"), "remote-cmd:d_phone:d_pc")
    }
}
