import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Stash's own config, as far as the iPhone reads it: the file the phone and desktop apps read too (the desktop's `first_party.rs`).
///
/// Stash publishes one config file with its signature beside it. It names Stash's Tidal source, the key Stash signs its requests with,
/// and the access token in the source's link. None of that is in this code: the config's address and the public key that checks it are
/// given when the app is built, and a build without them downloads from YouTube only.
public struct StashConfig: Equatable, Sendable {
    /// When it was published, in seconds. One older than a config already read is refused, so an old copy can't be served again.
    public var updatedAt: Int
    /// The key Stash signs what its sources count with. Without it, Stash's Tidal is off.
    public var relayKey: String?
    /// Stash's Tidal server, and the access token its link carries.
    public var tidalServer: URL?
    public var tidalToken: String?
    /// The first-party sources it names that are on, in its order: each one's manifest.
    public var firstParty: [URL]

    /// The largest config read (Android's limit too).
    static let largest = 64 * 1024

    /// Nil when [data] isn't a config. What it doesn't know is passed over.
    public init?(_ data: Data) {
        guard let json = JSON(data), case .object = json else { return nil }
        updatedAt = json["updated_at"]?.number.flatMap { Int(exactly: $0) } ?? 0
        relayKey = json["relay_key"]?.text
        tidalToken = json["tidal_relay_token"]?.text
        // A server has no query, and no slash at its end.
        tidalServer = json["tidal_relay_url"]?.text.flatMap { text in
            Self.address(text).flatMap { $0.query == nil && $0.fragment == nil ? URL(string: String($0.absoluteString.reversed().drop { $0 == "/" }.reversed())) : nil }
        }
        firstParty = (json["default_addons"]?.array ?? []).prefix(16).compactMap { entry in
            func flag(_ name: String, _ usual: Bool) -> Bool? {
                switch entry[name] {
                case nil: usual
                case .bool(let b): b
                default: nil
                }
            }
            guard case .object = entry, flag("enabled", true) == true, flag("first_party", false) == true else { return nil }
            return entry["manifest"]?.text.flatMap(Self.address)
        }
    }

    /// An address a config may give: https (or http on this device, for a test), with no user name in it.
    static func address(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        switch url.scheme?.lowercased() {
        case "https": return url
        case "http": return ["127.0.0.1", "localhost"].contains(host) ? url : nil
        default: return nil
        }
    }

    /// Where Stash's Tidal source may be, in the order to try: each first-party source the config names, then the source face of its
    /// Tidal server. Empty when the config switches Stash's Tidal off (no key to sign with).
    public var tidalLinks: [URL] {
        guard relayKey != nil else { return [] }
        var links = firstParty
        if let tidalServer, let tidalToken {
            let link = tidalServer.appendingPathComponent("v1").appendingPathComponent(tidalToken).appendingPathComponent("manifest.json")
            if !links.contains(link) { links.append(link) }
        }
        return links
    }

    // MARK: Reading it from Stash's servers

    /// Whether a signature (ECDSA P-256 over SHA-256, as ASN.1) is the key's (its 65-byte point) over exactly these bytes. The phone gives
    /// CryptoKit's; Linux has none, so tests give their own.
    public typealias Verify = @Sendable (_ bytes: Data, _ signature: Data, _ point: Data) -> Bool

    /// Why the config couldn't be read. The words never name its address.
    public enum Problem: Error, Equatable, Sendable {
        case refused(Int), tooLarge, notSigned, unreadable
        /// Older than the one this phone has.
        case old
    }

    /// The start of a P-256 public key as it is published (`SubjectPublicKeyInfo`); the 65-byte point follows it.
    private static let keyStart: [UInt8] = [0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A,
                                            0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00]

    static func isSigned(_ bytes: Data, by signature: Data, key: String, _ verify: Verify) -> Bool {
        guard let key = Data(base64Encoded: key.trimmingCharacters(in: .whitespacesAndNewlines)), key.count == keyStart.count + 65, key.starts(with: keyStart),
              let signature = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return verify(bytes, signature, Data(key.dropFirst(keyStart.count)))
    }

    /// Reads the config at [url] and its signature beside it (`<url>.sig`), and checks it with [key]. Refused when the signature isn't
    /// right, or when it is older than [floor], the `updatedAt` of the one read before. Gives its bytes as they came, to keep.
    public static func fetch(from url: URL, key: String, floor: Int, agent: String, send: Send, verify: Verify) async throws -> (Data, StashConfig) {
        func get(_ url: URL) async throws -> Data {
            var r = URLRequest(url: url, timeoutInterval: 20)
            r.setValue(agent, forHTTPHeaderField: "User-Agent")
            r.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await send(r)
            guard response.statusCode == 200 else { throw Problem.refused(response.statusCode) }
            guard data.count <= largest else { throw Problem.tooLarge }
            return data
        }
        guard let beside = URL(string: url.absoluteString + ".sig") else { throw Problem.unreadable }
        let bytes = try await get(url), signature = try await get(beside)
        // Checked over the bytes exactly as they came.
        guard isSigned(bytes, by: signature, key: key, verify) else { throw Problem.notSigned }
        guard let config = StashConfig(bytes) else { throw Problem.unreadable }
        guard config.updatedAt >= floor else { throw Problem.old }
        return (bytes, config)
    }
}

/// SHA-256, for the signature on what Stash's sources count (the phone's CryptoKit isn't on Linux, where this is tested).
enum SHA256 {
    private static let k: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
        0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
        0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3, 0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
        0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19]
        var m = message + [0x80]
        while m.count % 64 != 56 { m.append(0) }
        m += SHA1.bytes(UInt64(message.count) * 8)
        func right(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
        for chunk in stride(from: 0, to: m.count, by: 64) {
            var w = (0..<16).map { i -> UInt32 in
                let at = chunk + i * 4
                return m[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
            }
            for i in 16..<64 {
                let s0 = right(w[i - 15], 7) ^ right(w[i - 15], 18) ^ (w[i - 15] >> 3), s1 = right(w[i - 2], 17) ^ right(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w.append(w[i - 16] &+ s0 &+ w[i - 7] &+ s1)
            }
            var v = h
            for i in 0..<64 {
                let s1 = right(v[4], 6) ^ right(v[4], 11) ^ right(v[4], 25), choice = (v[4] & v[5]) ^ (~v[4] & v[6])
                let one = v[7] &+ s1 &+ choice &+ k[i] &+ w[i]
                let s0 = right(v[0], 2) ^ right(v[0], 13) ^ right(v[0], 22), most = (v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2])
                v = [one &+ s0 &+ most, v[0], v[1], v[2], v[3] &+ one, v[4], v[5], v[6]]
            }
            for i in 0..<8 { h[i] &+= v[i] }
        }
        return h.flatMap { x in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: x >> UInt32($0)) } }
    }

    static func hmac(key: [UInt8], _ message: [UInt8]) -> [UInt8] {
        var k = key.count > 64 ? hash(key) : key
        k += [UInt8](repeating: 0, count: 64 - k.count)
        return hash(k.map { $0 ^ 0x5C } + hash(k.map { $0 ^ 0x36 } + message))
    }
}
