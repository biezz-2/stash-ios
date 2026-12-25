import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Something did not decrypt, decode, or match its bounds.
public enum SyncCryptoError: Error, Equatable, Sendable {
    case badBase64URL
    case badKeyLength
    case badNonceLength
    case badLength
    case encryptFailed
    case decryptFailed
}

/// Wire envelope carried by `sync.stashfm.app`: epoch, nonce, ciphertext+tag; key envelopes add `p` (sender ephemeral P-256 pub).
public struct SyncEnvelope: Codable, Equatable, Sendable {
    public var e: Int
    public var n: String
    public var c: String
    public var p: String?

    public init(e: Int, n: String, c: String, p: String? = nil) {
        self.e = e
        self.n = n
        self.c = c
        self.p = p
    }
}

/// AAD place strings matching `sync-v1` §3.2 and `crates/stash-core/src/link/crypto.rs`.
public enum SyncPlace {
    public static let log = "log"
    public static let config = "config"
    public static func now(_ device: String) -> String { "now:\(device)" }
    public static func queue(_ device: String) -> String { "queue:\(device)" }
    public static func label(_ device: String) -> String { "label:\(device)" }
    public static func key(_ device: String) -> String { "key:\(device)" }
    public static func pairAnswer(_ pairId: String) -> String { "answer:\(pairId)" }
    public static func pairReply(_ pairId: String) -> String { "reply:\(pairId)" }
    public static func remote(_ device: String) -> String { "remote:\(device)" }
    public static func remoteCmd(from: String, to: String) -> String { "remote-cmd:\(from):\(to)" }
    public static func cover(_ cid: String) -> String { "cover:\(cid)" }
    public static func snapshot(uptoSeq: Int, part: Int, count: Int) -> String { "snapshot:\(uptoSeq):\(part)/\(count)" }
}

/// Core `sync-v1` cryptographic primitives, byte-for-byte compatible with Android `SyncCrypto.kt` and Desktop `link/crypto.rs`.
public enum SyncCrypto {
    public static let aadPrefix = "stash-sync/1"
    public static let infoData = "stash-sync v1 data"
    public static let nonceBytes = 12
    public static let keyBytes = 32
    public static let tagBytes = 16

    public static func aad(spaceId: String, epoch: Int, place: String) -> String {
        "\(aadPrefix)|\(spaceId)|\(epoch)|\(place)"
    }

    // MARK: - Strict base64url (no padding)

    private static let b64Alphabet: [UInt8] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    public static func b64u(_ bytes: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity((bytes.count * 4 + 2) / 3)
        var i = 0
        while i + 3 <= bytes.count {
            let v = (UInt32(bytes[i]) << 16) | (UInt32(bytes[i + 1]) << 8) | UInt32(bytes[i + 2])
            out.append(b64Alphabet[Int((v >> 18) & 0x3F)])
            out.append(b64Alphabet[Int((v >> 12) & 0x3F)])
            out.append(b64Alphabet[Int((v >> 6) & 0x3F)])
            out.append(b64Alphabet[Int(v & 0x3F)])
            i += 3
        }
        let rem = bytes.count - i
        if rem == 1 {
            let v = UInt32(bytes[i])
            out.append(b64Alphabet[Int(v >> 2)])
            out.append(b64Alphabet[Int((v & 0x03) << 4)])
        } else if rem == 2 {
            let v = (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
            out.append(b64Alphabet[Int(v >> 10)])
            out.append(b64Alphabet[Int((v >> 4) & 0x3F)])
            out.append(b64Alphabet[Int((v & 0x0F) << 2)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Strict base64url decoding: rejects padding, whitespace, `+`, `/`, length `4n+1`, and non-zero trailing bits.
    public static func unb64(_ s: String) throws -> [UInt8] {
        let ascii = Array(s.utf8)
        let rem = ascii.count % 4
        if rem == 1 { throw SyncCryptoError.badBase64URL }

        func val(_ b: UInt8) -> UInt8? {
            switch b {
            case 65...90: return b - 65          // A-Z
            case 97...122: return b - 97 + 26    // a-z
            case 48...57: return b - 48 + 52     // 0-9
            case 45: return 62                   // -
            case 95: return 63                   // _
            default: return nil
            }
        }

        var out: [UInt8] = []
        out.reserveCapacity((ascii.count * 3) / 4)
        var i = 0
        while i + 4 <= ascii.count {
            guard let a = val(ascii[i]), let b = val(ascii[i + 1]),
                  let c = val(ascii[i + 2]), let d = val(ascii[i + 3]) else {
                throw SyncCryptoError.badBase64URL
            }
            let v = (UInt32(a) << 18) | (UInt32(b) << 12) | (UInt32(c) << 6) | UInt32(d)
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8(v & 0xFF))
            i += 4
        }
        if rem == 2 {
            guard let a = val(ascii[i]), let b = val(ascii[i + 1]) else {
                throw SyncCryptoError.badBase64URL
            }
            if (b & 0x0F) != 0 { throw SyncCryptoError.badBase64URL }
            out.append((a << 2) | (b >> 4))
        } else if rem == 3 {
            guard let a = val(ascii[i]), let b = val(ascii[i + 1]), let c = val(ascii[i + 2]) else {
                throw SyncCryptoError.badBase64URL
            }
            if (c & 0x03) != 0 { throw SyncCryptoError.badBase64URL }
            let v = (UInt32(a) << 12) | (UInt32(b) << 6) | UInt32(c)
            out.append(UInt8((v >> 10) & 0xFF))
            out.append(UInt8((v >> 2) & 0xFF))
        }
        return out
    }

    // MARK: - SHA-256, HMAC-SHA256, HKDF-SHA256

    public static func sha256(_ bytes: [UInt8]) -> [UInt8] {
        SHA256.hash(bytes)
    }

    public static func hmacSHA256(key: [UInt8], data: [UInt8]) -> [UInt8] {
        SHA256.hmac(key: key, data)
    }

    /// HKDF-SHA256 (RFC 5869). Empty salt is treated as 32 zero bytes.
    public static func hkdfSHA256(ikm: [UInt8], salt: [UInt8], info: [UInt8], length: Int) throws -> [UInt8] {
        guard length >= 0, length <= 255 * 32 else { throw SyncCryptoError.badLength }
        let actualSalt = salt.isEmpty ? [UInt8](repeating: 0, count: 32) : salt
        let prk = hmacSHA256(key: actualSalt, data: ikm)
        var out: [UInt8] = []
        out.reserveCapacity(length)
        var t: [UInt8] = []
        var counter: UInt8 = 1
        while out.count < length {
            var block: [UInt8] = []
            block.reserveCapacity(t.count + info.count + 1)
            block.append(contentsOf: t)
            block.append(contentsOf: info)
            block.append(counter)
            t = hmacSHA256(key: prk, data: block)
            out.append(contentsOf: t)
            counter &+= 1
        }
        if out.count > length { out.removeLast(out.count - length) }
        return out
    }

    /// Constant-time comparison.
    public static func sameBytes(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    // MARK: - AES-256-GCM (ciphertext || 16-byte tag)

    public static func aesSeal(key: [UInt8], nonce: [UInt8], aad: [UInt8], plaintext: [UInt8]) throws -> [UInt8] {
        guard key.count == keyBytes else { throw SyncCryptoError.badKeyLength }
        guard nonce.count == nonceBytes else { throw SyncCryptoError.badNonceLength }
        #if canImport(CryptoKit)
        do {
            let symKey = SymmetricKey(data: key)
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            let box = try AES.GCM.seal(plaintext, using: symKey, nonce: gcmNonce, authenticating: aad)
            var out = [UInt8]()
            out.reserveCapacity(box.ciphertext.count + box.tag.count)
            out.append(contentsOf: box.ciphertext)
            out.append(contentsOf: box.tag)
            return out
        } catch {
            throw SyncCryptoError.encryptFailed
        }
        #else
        return PureAES256GCM.seal(key: key, nonce: nonce, aad: aad, plaintext: plaintext)
        #endif
    }

    public static func aesOpen(key: [UInt8], nonce: [UInt8], aad: [UInt8], sealed: [UInt8]) throws -> [UInt8] {
        guard key.count == keyBytes else { throw SyncCryptoError.badKeyLength }
        guard nonce.count == nonceBytes else { throw SyncCryptoError.badNonceLength }
        guard sealed.count >= tagBytes else { throw SyncCryptoError.decryptFailed }
        #if canImport(CryptoKit)
        do {
            let symKey = SymmetricKey(data: key)
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            let ct = sealed.prefix(sealed.count - tagBytes)
            let tag = sealed.suffix(tagBytes)
            let box = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ct, tag: tag)
            return Array(try AES.GCM.open(box, using: symKey, authenticating: aad))
        } catch {
            throw SyncCryptoError.decryptFailed
        }
        #else
        return try PureAES256GCM.open(key: key, nonce: nonce, aad: aad, sealed: sealed)
        #endif
    }
}

#if !canImport(CryptoKit)
/// Pure-Swift AES-256-GCM (NIST SP 800-38D) for Linux CI where Apple's CryptoKit is unavailable.
enum PureAES256GCM {
    private static let sbox: [UInt8] = [
        0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
        0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
        0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
        0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
        0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
        0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
        0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
        0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
        0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
        0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
        0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
        0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
        0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
        0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
        0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
        0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
    ]

    private static let rcon: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40]

    private static func expandKey(_ key: [UInt8]) -> [UInt32] {
        var w = [UInt32](repeating: 0, count: 60)
        for i in 0..<8 {
            w[i] = (UInt32(key[4 * i]) << 24) | (UInt32(key[4 * i + 1]) << 16) |
                   (UInt32(key[4 * i + 2]) << 8) | UInt32(key[4 * i + 3])
        }
        func subWord(_ x: UInt32) -> UInt32 {
            (UInt32(sbox[Int((x >> 24) & 0xFF)]) << 24) |
            (UInt32(sbox[Int((x >> 16) & 0xFF)]) << 16) |
            (UInt32(sbox[Int((x >> 8) & 0xFF)]) << 8) |
            UInt32(sbox[Int(x & 0xFF)])
        }
        for i in 8..<60 {
            var temp = w[i - 1]
            if i % 8 == 0 {
                let rot = (temp << 8) | (temp >> 24)
                temp = subWord(rot) ^ (UInt32(rcon[i / 8 - 1]) << 24)
            } else if i % 8 == 4 {
                temp = subWord(temp)
            }
            w[i] = w[i - 8] ^ temp
        }
        return w
    }

    private static func xtime(_ a: UInt8) -> UInt8 {
        (a << 1) ^ ((a & 0x80) != 0 ? 0x1b : 0x00)
    }

    private static func encryptBlock(_ input: [UInt8], _ rk: [UInt32]) -> [UInt8] {
        var s = input
        func addRoundKey(_ round: Int) {
            for c in 0..<4 {
                let k = rk[round * 4 + c]
                s[4 * c]     ^= UInt8((k >> 24) & 0xFF)
                s[4 * c + 1] ^= UInt8((k >> 16) & 0xFF)
                s[4 * c + 2] ^= UInt8((k >> 8) & 0xFF)
                s[4 * c + 3] ^= UInt8(k & 0xFF)
            }
        }
        addRoundKey(0)
        for round in 1...14 {
            // SubBytes
            for i in 0..<16 { s[i] = sbox[Int(s[i])] }
            // ShiftRows (column-major layout)
            let t1 = s[1]; s[1] = s[5]; s[5] = s[9]; s[9] = s[13]; s[13] = t1
            let t2 = s[2]; s[2] = s[10]; s[10] = t2
            let t6 = s[6]; s[6] = s[14]; s[14] = t6
            let t15 = s[15]; s[15] = s[11]; s[11] = s[7]; s[7] = s[3]; s[3] = t15
            // MixColumns (skip on final round)
            if round < 14 {
                for c in 0..<4 {
                    let i = 4 * c
                    let a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3]
                    let t = a0 ^ a1 ^ a2 ^ a3
                    s[i]     = a0 ^ t ^ xtime(a0 ^ a1)
                    s[i + 1] = a1 ^ t ^ xtime(a1 ^ a2)
                    s[i + 2] = a2 ^ t ^ xtime(a2 ^ a3)
                    s[i + 3] = a3 ^ t ^ xtime(a3 ^ a0)
                }
            }
            addRoundKey(round)
        }
        return s
    }

    private static func gfMul(_ x: (UInt64, UInt64), _ y: (UInt64, UInt64)) -> (UInt64, UInt64) {
        var zHi: UInt64 = 0, zLo: UInt64 = 0
        var vHi = y.0, vLo = y.1
        for i in 0..<128 {
            let bit: UInt64 = i < 64 ? ((x.0 >> (63 - i)) & 1) : ((x.1 >> (127 - i)) & 1)
            if bit != 0 {
                zHi ^= vHi
                zLo ^= vLo
            }
            let lsb = vLo & 1
            vLo = (vLo >> 1) | (vHi << 63)
            vHi >>= 1
            if lsb != 0 {
                vHi ^= 0xE100_0000_0000_0000
            }
        }
        return (zHi, zLo)
    }

    private static func toU64Pair(_ b: [UInt8], offset: Int = 0) -> (UInt64, UInt64) {
        var hi: UInt64 = 0, lo: UInt64 = 0
        for i in 0..<8 { hi = (hi << 8) | UInt64(b[offset + i]) }
        for i in 0..<8 { lo = (lo << 8) | UInt64(b[offset + 8 + i]) }
        return (hi, lo)
    }

    private static func fromU64Pair(_ p: (UInt64, UInt64)) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { out[i] = UInt8((p.0 >> (56 - i * 8)) & 0xFF) }
        for i in 0..<8 { out[8 + i] = UInt8((p.1 >> (56 - i * 8)) & 0xFF) }
        return out
    }

    private static func ghash(h: (UInt64, UInt64), aad: [UInt8], ct: [UInt8]) -> [UInt8] {
        var y: (UInt64, UInt64) = (0, 0)
        func absorb(_ data: [UInt8]) {
            var i = 0
            while i < data.count {
                var block = [UInt8](repeating: 0, count: 16)
                let n = min(16, data.count - i)
                for j in 0..<n { block[j] = data[i + j] }
                let x = toU64Pair(block)
                y = gfMul((y.0 ^ x.0, y.1 ^ x.1), h)
                i += 16
            }
        }
        absorb(aad)
        absorb(ct)
        let lenPair: (UInt64, UInt64) = (UInt64(aad.count) &* 8, UInt64(ct.count) &* 8)
        y = gfMul((y.0 ^ lenPair.0, y.1 ^ lenPair.1), h)
        return fromU64Pair(y)
    }

    private static func inc32(_ counter: inout [UInt8]) {
        var c = (UInt32(counter[12]) << 24) | (UInt32(counter[13]) << 16) |
                (UInt32(counter[14]) << 8) | UInt32(counter[15])
        c &+= 1
        counter[12] = UInt8((c >> 24) & 0xFF)
        counter[13] = UInt8((c >> 16) & 0xFF)
        counter[14] = UInt8((c >> 8) & 0xFF)
        counter[15] = UInt8(c & 0xFF)
    }

    private static func gctr(_ rk: [UInt32], icb: [UInt8], input: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count)
        var cb = icb
        var i = 0
        while i < input.count {
            let ks = encryptBlock(cb, rk)
            let n = min(16, input.count - i)
            for j in 0..<n { out[i + j] = input[i + j] ^ ks[j] }
            inc32(&cb)
            i += 16
        }
        return out
    }

    static func seal(key: [UInt8], nonce: [UInt8], aad: [UInt8], plaintext: [UInt8]) -> [UInt8] {
        let rk = expandKey(key)
        let h = toU64Pair(encryptBlock([UInt8](repeating: 0, count: 16), rk))
        var j0 = [UInt8](repeating: 0, count: 16)
        for i in 0..<12 { j0[i] = nonce[i] }
        j0[15] = 1
        var icb = j0
        inc32(&icb)
        let ct = gctr(rk, icb: icb, input: plaintext)
        let s = ghash(h: h, aad: aad, ct: ct)
        let tag = gctr(rk, icb: j0, input: s)
        return ct + tag
    }

    static func open(key: [UInt8], nonce: [UInt8], aad: [UInt8], sealed: [UInt8]) throws -> [UInt8] {
        let ct = Array(sealed.prefix(sealed.count - 16))
        let tag = Array(sealed.suffix(16))
        let rk = expandKey(key)
        let h = toU64Pair(encryptBlock([UInt8](repeating: 0, count: 16), rk))
        var j0 = [UInt8](repeating: 0, count: 16)
        for i in 0..<12 { j0[i] = nonce[i] }
        j0[15] = 1
        let s = ghash(h: h, aad: aad, ct: ct)
        let expectedTag = gctr(rk, icb: j0, input: s)
        guard SyncCrypto.sameBytes(tag, expectedTag) else {
            throw SyncCryptoError.decryptFailed
        }
        var icb = j0
        inc32(&icb)
        return gctr(rk, icb: icb, input: ct)
    }
}
#endif
