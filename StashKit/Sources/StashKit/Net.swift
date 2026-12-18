import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends a request. The app gives URLSession's; tests give their own answers.
public typealias Send = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

/// Why a service didn't do what was asked. Only `signedOut` means the sign-in itself is no good.
public enum ServiceProblem: Error, Equatable, Sendable {
    /// The service no longer takes this sign-in.
    case signedOut
    /// It answered, but not with what was asked for.
    case refused(Int)
    /// An answer in a shape Stash doesn't know.
    case unreadable
}

/// Any JSON, read without knowing its whole shape: a missing step is nil, never a crash.
public enum JSON: Decodable, Equatable, Sendable {
    case object([String: JSON]), array([JSON]), string(String), number(Double), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null } else if let v = try? c.decode(Bool.self) { self = .bool(v) } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) { self = .string(v) } else if let v = try? c.decode([JSON].self) { self = .array(v) } else {
            self = .object(try c.decode([String: JSON].self))
        }
    }

    public init?(_ data: Data) {
        guard let v = try? JSONDecoder().decode(JSON.self, from: data) else { return nil }
        self = v
    }

    public subscript(key: String) -> JSON? { if case .object(let o) = self { o[key] } else { nil } }
    public var array: [JSON]? { if case .array(let a) = self { a } else { nil } }
    /// A string exactly as it came.
    public var string: String? { if case .string(let s) = self { s } else { nil } }
    /// A string with something in it.
    public var text: String? {
        guard case .string(let s) = self else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
    public var number: Double? { if case .number(let n) = self { n } else { nil } }
    public var isTrue: Bool { self == .bool(true) }

    /// Every value stored under one of [keys], at any depth.
    func all(_ keys: Set<String>) -> [JSON] {
        switch self {
        case .object(let o): o.sorted { $0.key < $1.key }.flatMap { keys.contains($0.key) ? [$0.value] : $0.value.all(keys) }
        case .array(let a): a.flatMap { $0.all(keys) }
        default: []
        }
    }
}

extension String {
    func firstMatch(_ pattern: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: pattern),
              let m = r.firstMatch(in: self, range: NSRange(startIndex..., in: self)), let range = Range(m.range(at: 1), in: self) else { return nil }
        return String(self[range])
    }
}

/// SHA-1, which the two sign-ins' request signatures are defined with. Not for anything that must resist tampering.
enum SHA1 {
    static func hash(_ message: [UInt8]) -> [UInt8] {
        var h: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
        var m = message + [0x80]
        while m.count % 64 != 56 { m.append(0) }
        m += bytes(UInt64(message.count) * 8)
        for chunk in stride(from: 0, to: m.count, by: 64) {
            var w = (0..<16).map { i -> UInt32 in
                let at = chunk + i * 4
                return m[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
            }
            for i in 16..<80 { w.append(left(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)) }
            var (a, b, c, d, e) = (h[0], h[1], h[2], h[3], h[4])
            for i in 0..<80 {
                let f: UInt32, k: UInt32
                switch i {
                case 0..<20: f = (b & c) | (~b & d); k = 0x5A82_7999
                case 20..<40: f = b ^ c ^ d; k = 0x6ED9_EBA1
                case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8F1B_BCDC
                default: f = b ^ c ^ d; k = 0xCA62_C1D6
                }
                let next = left(a, 5) &+ f &+ e &+ k &+ w[i]
                (e, d, c, b, a) = (d, c, left(b, 30), a, next)
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e
        }
        return h.flatMap { v in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> UInt32($0)) } }
    }

    static func hmac(key: [UInt8], _ message: [UInt8]) -> [UInt8] {
        var k = key.count > 64 ? hash(key) : key
        k += [UInt8](repeating: 0, count: 64 - k.count)
        return hash(k.map { $0 ^ 0x5C } + hash(k.map { $0 ^ 0x36 } + message))
    }

    static func hex(_ text: String) -> String { hash(Array(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Big end first.
    static func bytes(_ n: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: n >> UInt64(56 - $0 * 8)) } }

    private static func left(_ x: UInt32, _ n: UInt32) -> UInt32 { x << n | x >> (32 - n) }
}
