import Foundation

/// Something of a Stash account failed derivation, validation, or decryption.
public enum SyncAccountCryptoError: Error, Equatable, Sendable {
    case unknownKdf
    case kdfOutOfBounds
    case badSalt
    case badRootLength
    case badRecoveryCode
    case badArgon2Parameters
    case crypto(SyncCryptoError)
}

/// Which vault: sealed under the password-derived key (`pw`) or recovery-code-derived key (`rc`).
public enum SyncVaultKind: String, Sendable {
    case password = "pw"
    case recovery = "rc"
}

/// Sealed account private key envelope (`{ n, c }`).
public struct SyncVault: Codable, Equatable, Sendable {
    public var n: String
    public var c: String

    public init(n: String, c: String) {
        self.n = n
        self.c = c
    }
}

/// Argon2id parameters travelling with a Stash account (`GET/POST /v1/account/start`).
public struct SyncKdf: Codable, Equatable, Sendable {
    public var alg: String
    /// Memory in KiB.
    public var m: UInt32
    /// Passes.
    public var t: UInt32
    /// Lanes.
    public var p: UInt32
    /// 16-byte salt, strict base64url without padding.
    public var salt: String

    public static let defaultM: UInt32 = 65_536
    public static let defaultT: UInt32 = 3
    public static let defaultP: UInt32 = 1
    public static let mBounds: ClosedRange<UInt32> = (32 * 1024)...(256 * 1024)
    public static let tBounds: ClosedRange<UInt32> = 2...10
    public static let pBounds: ClosedRange<UInt32> = 1...4
    public static let saltBytes = 16

    public init(alg: String = "argon2id", m: UInt32, t: UInt32, p: UInt32, salt: String) {
        self.alg = alg
        self.m = m
        self.t = t
        self.p = p
        self.salt = salt
    }

    /// Validates parameters against the server's `KDF_BOUNDS`.
    public func checked() throws -> [UInt8] {
        guard alg == "argon2id" else { throw SyncAccountCryptoError.unknownKdf }
        guard Self.mBounds.contains(m), Self.tBounds.contains(t), Self.pBounds.contains(p) else {
            throw SyncAccountCryptoError.kdfOutOfBounds
        }
        guard let saltRaw = try? SyncCrypto.unb64(salt), saltRaw.count == Self.saltBytes else {
            throw SyncAccountCryptoError.badSalt
        }
        return saltRaw
    }
}

/// Password-derived keys: `authKey` is sent at sign-in (`authHash` stored by server); `wrapKey` stays local.
public struct SyncPasswordKeys: Equatable, Sendable {
    public let root: [UInt8]
    public let authKey: [UInt8]
    public let wrapKey: [UInt8]

    public var authHash: String {
        SyncCrypto.b64u(SyncCrypto.sha256(authKey))
    }
}

/// Recovery-code-derived keys: `recAuth` proves recovery; `recWrap` opens `vaultRc`.
public struct SyncRecoveryKeys: Equatable, Sendable {
    public let bytes: [UInt8]
    public let recAuth: [UInt8]
    public let recWrap: [UInt8]

    public var recHash: String {
        SyncCrypto.b64u(SyncCrypto.sha256(recAuth))
    }
}

/// Stash account key derivation and vault cryptography (`sync-v1` §11, matching `AccountCrypto.kt` and `link/account.rs`).
public enum SyncAccountCrypto {
    public static let infoAuth = "stash-account v1 auth"
    public static let infoWrap = "stash-account v1 wrap"
    public static let infoRecoveryAuth = "stash-account v1 recovery auth"
    public static let infoRecoveryWrap = "stash-account v1 recovery wrap"
    public static let infoEnvelope = "stash-account v1 envelope"
    public static let accountKeyId = "acct"

    public static let reservedNames: Set<String> = [
        "stash", "admin", "support", "official", "staff", "help", "moderator", "mod",
        "root", "system", "security", "null", "undefined", "me", "you",
    ]

    public static func isAccountName(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        guard (3...24).contains(bytes.count) else { return false }
        return bytes.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 95 }
    }

    public static func typedName(_ s: String) -> String {
        let filtered = s.lowercased().filter { c in
            guard let a = c.asciiValue else { return false }
            return (a >= 97 && a <= 122) || (a >= 48 && a <= 57) || a == 95
        }
        return String(filtered.prefix(24))
    }

    public static func isReserved(_ name: String) -> Bool {
        reservedNames.contains(name)
    }

    public static func vaultAAD(name: String, kind: SyncVaultKind) -> String {
        "stash-account/1|\(name)|vault|\(kind.rawValue)"
    }

    /// UTF-8 of the password's Unicode NFC form.
    public static func passwordBytes(_ password: String) -> [UInt8] {
        Array(password.precomposedStringWithCanonicalMapping.utf8)
    }

    public static func keysFromRoot(_ root: [UInt8]) throws -> SyncPasswordKeys {
        guard root.count == SyncCrypto.keyBytes else { throw SyncAccountCryptoError.badRootLength }
        do {
            let authKey = try SyncCrypto.hkdfSHA256(ikm: root, salt: [], info: Array(infoAuth.utf8), length: SyncCrypto.keyBytes)
            let wrapKey = try SyncCrypto.hkdfSHA256(ikm: root, salt: [], info: Array(infoWrap.utf8), length: SyncCrypto.keyBytes)
            return SyncPasswordKeys(root: root, authKey: authKey, wrapKey: wrapKey)
        } catch let e as SyncCryptoError {
            throw SyncAccountCryptoError.crypto(e)
        }
    }

    public static func derivePassword(_ password: String, kdf: SyncKdf) throws -> SyncPasswordKeys {
        let salt = try kdf.checked()
        let pwd = passwordBytes(password)
        let root = try Argon2id.hash(password: pwd, salt: salt, m: kdf.m, t: kdf.t, p: kdf.p, tagLength: SyncCrypto.keyBytes)
        return try keysFromRoot(root)
    }

    // MARK: - Recovery code (15 bytes = 24 RFC 4648 base32 characters)

    private static let base32Alphabet: [UInt8] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
    public static let recoveryBytes = 15
    public static let recoveryChars = 24

    public static func formatRecoveryCode(_ bytes: [UInt8]) throws -> String {
        guard bytes.count == recoveryBytes else { throw SyncAccountCryptoError.badRecoveryCode }
        var out: [UInt8] = []
        out.reserveCapacity(recoveryChars)
        var buffer: UInt32 = 0
        var bits = 0
        for b in bytes {
            buffer = (buffer << 8) | UInt32(b)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(base32Alphabet[Int((buffer >> bits) & 0x1F)])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Parses a 24-character RFC 4648 base32 recovery code, ignoring case, spaces, and dashes.
    public static func parseRecoveryCode(_ code: String) throws -> [UInt8] {
        var values: [UInt8] = []
        values.reserveCapacity(recoveryChars)
        for b in code.utf8 {
            if b == 32 || b == 45 || b == 9 || b == 10 || b == 13 { continue } // space, '-', whitespace
            let upper = (b >= 97 && b <= 122) ? (b - 32) : b
            if upper >= 65 && upper <= 90 {
                values.append(upper - 65)
            } else if upper >= 50 && upper <= 55 {
                values.append(upper - 50 + 26)
            } else {
                throw SyncAccountCryptoError.badRecoveryCode
            }
        }
        guard values.count == recoveryChars else { throw SyncAccountCryptoError.badRecoveryCode }
        var out: [UInt8] = []
        out.reserveCapacity(recoveryBytes)
        var buffer: UInt32 = 0
        var bits = 0
        for v in values {
            buffer = (buffer << 5) | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        guard out.count == recoveryBytes else { throw SyncAccountCryptoError.badRecoveryCode }
        return out
    }

    public static func deriveRecovery(code: String, saltBase64URL: String) throws -> SyncRecoveryKeys {
        guard let salt = try? SyncCrypto.unb64(saltBase64URL), salt.count == SyncKdf.saltBytes else {
            throw SyncAccountCryptoError.badSalt
        }
        let raw = try parseRecoveryCode(code)
        do {
            let recAuth = try SyncCrypto.hkdfSHA256(ikm: raw, salt: salt, info: Array(infoRecoveryAuth.utf8), length: SyncCrypto.keyBytes)
            let recWrap = try SyncCrypto.hkdfSHA256(ikm: raw, salt: salt, info: Array(infoRecoveryWrap.utf8), length: SyncCrypto.keyBytes)
            return SyncRecoveryKeys(bytes: raw, recAuth: recAuth, recWrap: recWrap)
        } catch let e as SyncCryptoError {
            throw SyncAccountCryptoError.crypto(e)
        }
    }

    // MARK: - Vault sealing and opening

    public static func sealVault(key: [UInt8], nonce: [UInt8], name: String, kind: SyncVaultKind, pkcs8: [UInt8]) throws -> SyncVault {
        let aad = Array(vaultAAD(name: name, kind: kind).utf8)
        do {
            let sealed = try SyncCrypto.aesSeal(key: key, nonce: nonce, aad: aad, plaintext: pkcs8)
            return SyncVault(n: SyncCrypto.b64u(nonce), c: SyncCrypto.b64u(sealed))
        } catch let e as SyncCryptoError {
            throw SyncAccountCryptoError.crypto(e)
        }
    }

    public static func openVault(key: [UInt8], name: String, kind: SyncVaultKind, vault: SyncVault) throws -> [UInt8] {
        let aad = Array(vaultAAD(name: name, kind: kind).utf8)
        do {
            let nonce = try SyncCrypto.unb64(vault.n)
            let sealed = try SyncCrypto.unb64(vault.c)
            return try SyncCrypto.aesOpen(key: key, nonce: nonce, aad: aad, sealed: sealed)
        } catch let e as SyncCryptoError {
            throw SyncAccountCryptoError.crypto(e)
        }
    }
}

// MARK: - Pure-Swift BLAKE2b (RFC 7693)

enum BLAKE2b {
    private static let iv: [UInt64] = [
        0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
        0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
    ]

    private static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
        [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
        [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
        [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
        [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
    ]

    @inline(__always)
    private static func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 {
        (x >> n) | (x << (64 &- n))
    }

    static func hash(_ data: [UInt8], outLen: Int) -> [UInt8] {
        var h = iv
        h[0] ^= 0x0101_0000 ^ UInt64(outLen)
        var t0: UInt64 = 0
        var t1: UInt64 = 0

        func compress(_ block: [UInt8], last: Bool) {
            var m = [UInt64](repeating: 0, count: 16)
            for i in 0..<16 {
                let o = i * 8
                m[i] = UInt64(block[o]) |
                       (UInt64(block[o + 1]) << 8) |
                       (UInt64(block[o + 2]) << 16) |
                       (UInt64(block[o + 3]) << 24) |
                       (UInt64(block[o + 4]) << 32) |
                       (UInt64(block[o + 5]) << 40) |
                       (UInt64(block[o + 6]) << 48) |
                       (UInt64(block[o + 7]) << 56)
            }
            var v = [UInt64](repeating: 0, count: 16)
            for i in 0..<8 { v[i] = h[i]; v[i + 8] = iv[i] }
            v[12] ^= t0
            v[13] ^= t1
            if last { v[14] = ~v[14] }

            @inline(__always)
            func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt64, _ y: UInt64) {
                v[a] = v[a] &+ v[b] &+ x
                v[d] = rotr(v[d] ^ v[a], 32)
                v[c] = v[c] &+ v[d]
                v[b] = rotr(v[b] ^ v[c], 24)
                v[a] = v[a] &+ v[b] &+ y
                v[d] = rotr(v[d] ^ v[a], 16)
                v[c] = v[c] &+ v[d]
                v[b] = rotr(v[b] ^ v[c], 63)
            }

            for r in 0..<12 {
                let s = sigma[r]
                g(0, 4, 8, 12, m[s[0]], m[s[1]])
                g(1, 5, 9, 13, m[s[2]], m[s[3]])
                g(2, 6, 10, 14, m[s[4]], m[s[5]])
                g(3, 7, 11, 15, m[s[6]], m[s[7]])
                g(0, 5, 10, 15, m[s[8]], m[s[9]])
                g(1, 6, 11, 12, m[s[10]], m[s[11]])
                g(2, 7, 8, 13, m[s[12]], m[s[13]])
                g(3, 4, 9, 14, m[s[14]], m[s[15]])
            }
            for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
        }

        if data.isEmpty {
            compress([UInt8](repeating: 0, count: 128), last: true)
        } else {
            var offset = 0
            while data.count - offset > 128 {
                let block = Array(data[offset..<(offset + 128)])
                t0 &+= 128
                if t0 < 128 { t1 &+= 1 }
                compress(block, last: false)
                offset += 128
            }
            let rem = data.count - offset
            var lastBlock = [UInt8](repeating: 0, count: 128)
            for i in 0..<rem { lastBlock[i] = data[offset + i] }
            t0 &+= UInt64(rem)
            if t0 < UInt64(rem) { t1 &+= 1 }
            compress(lastBlock, last: true)
        }

        var out = [UInt8](repeating: 0, count: outLen)
        for i in 0..<outLen {
            out[i] = UInt8((h[i / 8] >> UInt64((i % 8) * 8)) & 0xFF)
        }
        return out
    }
}

// MARK: - Pure-Swift Argon2id (RFC 9106, version 0x13)

enum Argon2id {
    private static let version: UInt32 = 0x13
    private static let typeArgon2id: UInt32 = 2
    private static let syncPoints = 4
    private static let qwordsPerBlock = 128

    @inline(__always)
    private static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    @inline(__always)
    private static func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 {
        (x >> n) | (x << (64 &- n))
    }

    @inline(__always)
    private static func fBlaMka(_ x: UInt64, _ y: UInt64) -> UInt64 {
        let m = (x & 0xFFFF_FFFF) &* (y & 0xFFFF_FFFF)
        return x &+ y &+ (m &+ m)
    }

    @inline(__always)
    private static func gb(_ v: UnsafeMutableBufferPointer<UInt64>, _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        v[a] = fBlaMka(v[a], v[b]); v[d] = rotr(v[d] ^ v[a], 32)
        v[c] = fBlaMka(v[c], v[d]); v[b] = rotr(v[b] ^ v[c], 24)
        v[a] = fBlaMka(v[a], v[b]); v[d] = rotr(v[d] ^ v[a], 16)
        v[c] = fBlaMka(v[c], v[d]); v[b] = rotr(v[b] ^ v[c], 63)
    }

    @inline(__always)
    private static func permute16(_ v: UnsafeMutableBufferPointer<UInt64>,
                                  _ i0: Int, _ i1: Int, _ i2: Int, _ i3: Int,
                                  _ i4: Int, _ i5: Int, _ i6: Int, _ i7: Int,
                                  _ i8: Int, _ i9: Int, _ i10: Int, _ i11: Int,
                                  _ i12: Int, _ i13: Int, _ i14: Int, _ i15: Int) {
        gb(v, i0, i4, i8, i12)
        gb(v, i1, i5, i9, i13)
        gb(v, i2, i6, i10, i14)
        gb(v, i3, i7, i11, i15)
        gb(v, i0, i5, i10, i15)
        gb(v, i1, i6, i11, i12)
        gb(v, i2, i7, i8, i13)
        gb(v, i3, i4, i9, i14)
    }

    private static func compress(xBase: Int, yBase: Int, mem: UnsafeMutableBufferPointer<UInt64>,
                                 r: UnsafeMutableBufferPointer<UInt64>, z: UnsafeMutableBufferPointer<UInt64>,
                                 destBase: Int, xorDest: Bool) {
        for i in 0..<128 {
            let v = mem[xBase + i] ^ mem[yBase + i]
            r[i] = v
            z[i] = v
        }
        // Row-wise P
        for row in 0..<8 {
            let b = row * 16
            permute16(z, b, b+1, b+2, b+3, b+4, b+5, b+6, b+7, b+8, b+9, b+10, b+11, b+12, b+13, b+14, b+15)
        }
        // Column-wise P (pairs of 64-bit words)
        for col in 0..<8 {
            let b = col * 2
            permute16(z, b, b+1, b+16, b+17, b+32, b+33, b+48, b+49, b+64, b+65, b+80, b+81, b+96, b+97, b+112, b+113)
        }
        if xorDest {
            for i in 0..<128 { mem[destBase + i] ^= z[i] ^ r[i] }
        } else {
            for i in 0..<128 { mem[destBase + i] = z[i] ^ r[i] }
        }
    }

    private static func compressStandalone(_ x: UnsafeMutableBufferPointer<UInt64>,
                                           _ y: UnsafeMutableBufferPointer<UInt64>,
                                           _ r: UnsafeMutableBufferPointer<UInt64>,
                                           _ out: UnsafeMutableBufferPointer<UInt64>) {
        for i in 0..<128 {
            let v = x[i] ^ y[i]
            r[i] = v
            out[i] = v
        }
        for row in 0..<8 {
            let b = row * 16
            permute16(out, b, b+1, b+2, b+3, b+4, b+5, b+6, b+7, b+8, b+9, b+10, b+11, b+12, b+13, b+14, b+15)
        }
        for col in 0..<8 {
            let b = col * 2
            permute16(out, b, b+1, b+16, b+17, b+32, b+33, b+48, b+49, b+64, b+65, b+80, b+81, b+96, b+97, b+112, b+113)
        }
        for i in 0..<128 { out[i] ^= r[i] }
    }

    private static func hPrime(_ input: [UInt8], outLen: Int) -> [UInt8] {
        var msg = le32(UInt32(outLen))
        msg.append(contentsOf: input)
        if outLen <= 64 {
            return BLAKE2b.hash(msg, outLen: outLen)
        }
        let r = (outLen + 31) / 32 - 2
        var out: [UInt8] = []
        out.reserveCapacity(outLen)
        var v = BLAKE2b.hash(msg, outLen: 64)
        out.append(contentsOf: v[0..<32])
        for _ in 2...r {
            v = BLAKE2b.hash(v, outLen: 64)
            out.append(contentsOf: v[0..<32])
        }
        let lastLen = outLen - 32 * r
        let vLast = BLAKE2b.hash(v, outLen: lastLen)
        out.append(contentsOf: vLast)
        return out
    }

    private static func loadBlock(_ bytes: [UInt8], into mem: UnsafeMutableBufferPointer<UInt64>, base: Int) {
        for i in 0..<128 {
            let o = i * 8
            mem[base + i] = UInt64(bytes[o]) |
                            (UInt64(bytes[o + 1]) << 8) |
                            (UInt64(bytes[o + 2]) << 16) |
                            (UInt64(bytes[o + 3]) << 24) |
                            (UInt64(bytes[o + 4]) << 32) |
                            (UInt64(bytes[o + 5]) << 40) |
                            (UInt64(bytes[o + 6]) << 48) |
                            (UInt64(bytes[o + 7]) << 56)
        }
    }

    static func hash(password: [UInt8], salt: [UInt8], m: UInt32, t: UInt32, p: UInt32, tagLength: Int,
                     secret: [UInt8] = [], ad: [UInt8] = []) throws -> [UInt8] {
        guard p >= 1, t >= 1, m >= 8 * p, tagLength >= 4 else {
            throw SyncAccountCryptoError.badArgon2Parameters
        }
        let lanes = Int(p)
        let passes = Int(t)
        let segmentLength = Int(m) / (lanes * syncPoints)
        let laneLength = segmentLength * syncPoints
        let memoryBlocks = laneLength * lanes

        var h0Input: [UInt8] = []
        h0Input.append(contentsOf: le32(p))
        h0Input.append(contentsOf: le32(UInt32(tagLength)))
        h0Input.append(contentsOf: le32(m))
        h0Input.append(contentsOf: le32(t))
        h0Input.append(contentsOf: le32(version))
        h0Input.append(contentsOf: le32(typeArgon2id))
        h0Input.append(contentsOf: le32(UInt32(password.count)))
        h0Input.append(contentsOf: password)
        h0Input.append(contentsOf: le32(UInt32(salt.count)))
        h0Input.append(contentsOf: salt)
        h0Input.append(contentsOf: le32(UInt32(secret.count)))
        h0Input.append(contentsOf: secret)
        h0Input.append(contentsOf: le32(UInt32(ad.count)))
        h0Input.append(contentsOf: ad)
        let h0 = BLAKE2b.hash(h0Input, outLen: 64)

        var memory = ContiguousArray<UInt64>(repeating: 0, count: memoryBlocks * qwordsPerBlock)
        var scratchR = ContiguousArray<UInt64>(repeating: 0, count: qwordsPerBlock)
        var scratchZ = ContiguousArray<UInt64>(repeating: 0, count: qwordsPerBlock)
        var zeroBlk = ContiguousArray<UInt64>(repeating: 0, count: qwordsPerBlock)
        var inputBlk = ContiguousArray<UInt64>(repeating: 0, count: qwordsPerBlock)
        var addrBlk = ContiguousArray<UInt64>(repeating: 0, count: qwordsPerBlock)
        var tmpBlk = ContiguousArray<UInt64>(repeating: 0, count: qwordsPerBlock)

        memory.withUnsafeMutableBufferPointer { mem in
            scratchR.withUnsafeMutableBufferPointer { rBuf in
                scratchZ.withUnsafeMutableBufferPointer { zBuf in
                    zeroBlk.withUnsafeMutableBufferPointer { zeroBuf in
                        inputBlk.withUnsafeMutableBufferPointer { inBuf in
                            addrBlk.withUnsafeMutableBufferPointer { addrBuf in
                                tmpBlk.withUnsafeMutableBufferPointer { tmpBuf in
                                    // Initial two blocks per lane
                                    for lane in 0..<lanes {
                                        var b0In = h0
                                        b0In.append(contentsOf: le32(0))
                                        b0In.append(contentsOf: le32(UInt32(lane)))
                                        loadBlock(hPrime(b0In, outLen: 1024), into: mem, base: (lane * laneLength) * qwordsPerBlock)

                                        var b1In = h0
                                        b1In.append(contentsOf: le32(1))
                                        b1In.append(contentsOf: le32(UInt32(lane)))
                                        loadBlock(hPrime(b1In, outLen: 1024), into: mem, base: (lane * laneLength + 1) * qwordsPerBlock)
                                    }

                                    for pass in 0..<passes {
                                        for slice in 0..<syncPoints {
                                            let dataIndependent = (pass == 0 && slice < 2)
                                            for lane in 0..<lanes {
                                                let startIndex = (pass == 0 && slice == 0) ? 2 : 0
                                                var addrCounter: UInt64 = 0
                                                if dataIndependent {
                                                    for i in 0..<128 { inBuf[i] = 0 }
                                                    inBuf[0] = UInt64(pass)
                                                    inBuf[1] = UInt64(lane)
                                                    inBuf[2] = UInt64(slice)
                                                    inBuf[3] = UInt64(memoryBlocks)
                                                    inBuf[4] = UInt64(passes)
                                                    inBuf[5] = UInt64(typeArgon2id)
                                                }
                                                for idx in startIndex..<segmentLength {
                                                    let currOffset = slice * segmentLength + idx
                                                    let prevOffset = currOffset == 0 ? (laneLength - 1) : (currOffset - 1)
                                                    let currBase = (lane * laneLength + currOffset) * qwordsPerBlock
                                                    let prevBase = (lane * laneLength + prevOffset) * qwordsPerBlock

                                                    let pseudoRand: UInt64
                                                    if dataIndependent {
                                                        let posInAddr = idx % qwordsPerBlock
                                                        if idx == startIndex || posInAddr == 0 {
                                                            // Advance counter so block index matches RFC 9106 (1-based)
                                                            addrCounter = UInt64(idx / qwordsPerBlock + 1)
                                                            inBuf[6] = addrCounter
                                                            compressStandalone(zeroBuf, inBuf, rBuf, tmpBuf)
                                                            compressStandalone(zeroBuf, tmpBuf, rBuf, addrBuf)
                                                        }
                                                        pseudoRand = addrBuf[posInAddr]
                                                    } else {
                                                        pseudoRand = mem[prevBase]
                                                    }

                                                    let j1 = UInt64(UInt32(truncatingIfNeeded: pseudoRand))
                                                    let j2 = UInt64(UInt32(truncatingIfNeeded: pseudoRand >> 32))
                                                    let refLane = (pass == 0 && slice == 0) ? lane : Int(j2 % UInt64(lanes))

                                                    let refAreaSize: Int
                                                    if pass == 0 {
                                                        if slice == 0 {
                                                            refAreaSize = idx - 1
                                                        } else if refLane == lane {
                                                            refAreaSize = slice * segmentLength + idx - 1
                                                        } else {
                                                            refAreaSize = slice * segmentLength + (idx == 0 ? -1 : 0)
                                                        }
                                                    } else {
                                                        if refLane == lane {
                                                            refAreaSize = laneLength - segmentLength + idx - 1
                                                        } else {
                                                            refAreaSize = laneLength - segmentLength + (idx == 0 ? -1 : 0)
                                                        }
                                                    }

                                                    var relPos = (j1 &* j1) >> 32
                                                    relPos = UInt64(refAreaSize) &- 1 &- ((UInt64(refAreaSize) &* relPos) >> 32)
                                                    let startPos = (pass != 0 && slice != syncPoints - 1) ? ((slice + 1) * segmentLength) : 0
                                                    let refIndex = (startPos + Int(relPos)) % laneLength
                                                    let refBase = (refLane * laneLength + refIndex) * qwordsPerBlock

                                                    compress(xBase: prevBase, yBase: refBase, mem: mem, r: rBuf, z: zBuf,
                                                             destBase: currBase, xorDest: pass > 0)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Finalize: XOR last block of each lane
        var finalBlock = [UInt64](repeating: 0, count: qwordsPerBlock)
        for lane in 0..<lanes {
            let base = (lane * laneLength + laneLength - 1) * qwordsPerBlock
            for i in 0..<qwordsPerBlock { finalBlock[i] ^= memory[base + i] }
        }
        var finalBytes = [UInt8](repeating: 0, count: 1024)
        for i in 0..<qwordsPerBlock {
            let v = finalBlock[i]
            let o = i * 8
            finalBytes[o]     = UInt8(v & 0xFF)
            finalBytes[o + 1] = UInt8((v >> 8) & 0xFF)
            finalBytes[o + 2] = UInt8((v >> 16) & 0xFF)
            finalBytes[o + 3] = UInt8((v >> 24) & 0xFF)
            finalBytes[o + 4] = UInt8((v >> 32) & 0xFF)
            finalBytes[o + 5] = UInt8((v >> 40) & 0xFF)
            finalBytes[o + 6] = UInt8((v >> 48) & 0xFF)
            finalBytes[o + 7] = UInt8((v >> 56) & 0xFF)
        }
        return hPrime(finalBytes, outLen: tagLength)
    }
}
