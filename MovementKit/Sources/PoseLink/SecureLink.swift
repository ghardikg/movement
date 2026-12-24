import CryptoKit
import Foundation

// Phone and Mac agree on a secret key when they connect (Curve25519), and every packet after that is encrypted and
// signed (ChaCha20-Poly1305). A stranger on the same Wi-Fi can neither watch the player's movements nor fake them.

/// This device's own key, made once and kept.
public struct LinkIdentity: Sendable {
    let key: Curve25519.KeyAgreement.PrivateKey
    public let name: String
    public var publicKey: Data { key.publicKey.rawRepresentation }

    public init(name: String, key: Curve25519.KeyAgreement.PrivateKey = .init()) { self.name = name; self.key = key }

    /// It only protects a skeleton stream between two of the owner's devices, so app preferences are a fair place for it.
    public static func load(name: String, from store: UserDefaults = .standard) -> LinkIdentity {
        if let d = store.data(forKey: "linkKey"), let k = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: d) { return .init(name: name, key: k) }
        let fresh = LinkIdentity(name: name)
        store.set(fresh.key.rawRepresentation, forKey: "linkKey")
        return fresh
    }
}

/// What the QR code on the Mac says.
public struct PairingCode: Sendable, Equatable {
    public var name: String
    public var addresses: [String]
    public var port: UInt16
    public var publicKey: Data
    public var secret: Data

    public init(name: String, addresses: [String], port: UInt16, publicKey: Data, secret: Data) {
        self.name = name; self.addresses = addresses; self.port = port; self.publicKey = publicKey; self.secret = secret
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = "movement"; c.host = "pair"
        c.queryItems = [.init(name: "n", value: name), .init(name: "a", value: addresses.joined(separator: ",")), .init(name: "p", value: "\(port)"),
                        .init(name: "k", value: publicKey.base64EncodedString()), .init(name: "s", value: secret.base64EncodedString())]
        // "+" is legal in a query but often read as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    public init?(_ url: URL) {
        guard url.scheme == "movement", url.host == "pair", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func get(_ k: String) -> String? { items.first { $0.name == k }?.value }
        guard let n = get("n"), let a = get("a"), let p = get("p").flatMap(UInt16.init), p > 0,
              let k = get("k").flatMap({ Data(base64Encoded: $0) }), k.count == 32,
              let s = get("s").flatMap({ Data(base64Encoded: $0) }), s.count == 16 else { return nil }
        // Local networks only. A code that points somewhere on the internet is not one of ours.
        let local = a.split(separator: ",").map(String.init).filter(Self.isLocal)
        guard !local.isEmpty else { return nil }
        self.init(name: String(n.prefix(60)), addresses: Array(local.prefix(4)), port: p, publicKey: k, secret: s)
    }

    static func isLocal(_ address: String) -> Bool {
        let p = address.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }
}

/// `video` is newer than the rest. An app that does not know it ignores those packets.
enum Wire: UInt8 { case hello = 1, welcome, sealed, video }
enum Verdict: UInt8 { case waiting, accepted, refused, busy }

struct Hello {
    var publicKey: Data, salt: Data, proof: Data, name: String

    init(identity: LinkIdentity, salt: Data, secret: Data?) {
        let key = identity.publicKey
        publicKey = key; self.salt = salt; name = identity.name
        proof = secret.map { Self.prove(key, salt, $0) } ?? Data(count: 16)
    }
    /// Shows the phone has seen the QR code, without sending what was in it.
    static func prove(_ key: Data, _ salt: Data, _ secret: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: key + salt, using: SymmetricKey(data: secret)).prefix(16))
    }
    var encoded: Data { Data([Wire.hello.rawValue]) + publicKey + salt + proof + Data(name.utf8.prefix(60)) }
    init?(_ d: Data) {
        let b = Data(d)
        guard b.count >= 65, b.count <= 130, b[0] == Wire.hello.rawValue else { return nil }
        publicKey = Data(b[1..<33]); salt = Data(b[33..<49]); proof = Data(b[49..<65])
        name = Self.clean(b[65...])
    }
    static func clean(_ d: Data) -> String {
        let s = String(String(decoding: d, as: UTF8.self).unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        return s.isEmpty ? "iPhone" : s
    }
}

struct Welcome {
    var publicKey: Data, salt: Data, verdict: Verdict, name: String
    var encoded: Data { Data([Wire.welcome.rawValue]) + publicKey + salt + Data([verdict.rawValue]) + Data(name.utf8.prefix(60)) }
    init(publicKey: Data, salt: Data, verdict: Verdict, name: String) { self.publicKey = publicKey; self.salt = salt; self.verdict = verdict; self.name = name }
    init?(_ d: Data) {
        let b = Data(d)
        guard b.count >= 50, b.count <= 115, b[0] == Wire.welcome.rawValue, let v = Verdict(rawValue: b[49]) else { return nil }
        publicKey = Data(b[1..<33]); salt = Data(b[33..<49]); verdict = v; name = Hello.clean(b[50...])
    }
}

/// The encrypted channel between two devices.
struct SecureChannel {
    private let out: SymmetricKey, into: SymmetricKey
    private var sent: UInt64 = 0
    private var newest: UInt64 = 0
    /// Six digits both screens show. Equal digits mean nobody sits in between.
    let code: String
    /// The same agreement gives video a key of its own.
    let video: VideoChannel

    init?(mine: LinkIdentity, theirs: Data, clientSalt: Data, hostSalt: Data, isHost: Bool) {
        guard let their = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs),
              let shared = try? mine.key.sharedSecretFromKeyAgreement(with: their) else { return nil }
        let client = isHost ? theirs : mine.publicKey, host = isHost ? mine.publicKey : theirs
        func key(_ info: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: clientSalt + hostSalt, sharedInfo: Data(info.utf8) + client + host, outputByteCount: 32)
        }
        let up = key("movement phone to mac"), down = key("movement mac to phone")
        out = isHost ? down : up; into = isHost ? up : down
        video = VideoChannel(key: key("movement video phone to mac"))
        let digits = key("movement code").withUnsafeBytes { $0.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } } % 1_000_000
        code = String(format: "%03d %03d", digits / 1000, digits % 1000)
    }

    fileprivate static func nonce(_ n: UInt64) -> ChaChaPoly.Nonce {
        try! ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: n.bigEndian) { Data($0) })
    }

    mutating func seal(_ body: Data) -> Data? {
        sent += 1
        let head = Data([Wire.sealed.rawValue]) + withUnsafeBytes(of: sent.bigEndian) { Data($0) }
        guard let box = try? ChaChaPoly.seal(body, using: out, nonce: Self.nonce(sent), authenticating: head) else { return nil }
        return head + box.ciphertext + box.tag
    }

    /// Nil for anything forged, repeated or overtaken by a newer packet.
    mutating func open(_ packet: Data) -> Data? {
        let b = Data(packet)
        guard b.count >= 25, b[0] == Wire.sealed.rawValue else { return nil }
        let n = b[1..<9].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard n > newest, let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(n), ciphertext: b[9..<(b.count - 16)], tag: b.suffix(16)),
              let body = try? ChaChaPoly.open(box, using: into, authenticating: b.prefix(9)) else { return nil }
        newest = n
        return body
    }
}

/// Video pieces, phone to Mac only. They have their own key and count, because a body packet overtaken by a video piece
/// would otherwise be thrown away as old. Pieces may also overtake each other, which here does no harm.
struct VideoChannel {
    private static let window: UInt64 = 2048
    let key: SymmetricKey
    private var sent: UInt64 = 0, newest: UInt64 = 0
    /// The last count seen in each slot, so nothing is accepted twice.
    private var seen = [UInt64](repeating: 0, count: Int(Self.window))
    init(key: SymmetricKey) { self.key = key }

    mutating func seal(_ body: Data) -> Data? {
        sent += 1
        let head = Data([Wire.video.rawValue]) + withUnsafeBytes(of: sent.bigEndian) { Data($0) }
        guard let box = try? ChaChaPoly.seal(body, using: key, nonce: SecureChannel.nonce(sent), authenticating: head) else { return nil }
        return head + box.ciphertext + box.tag
    }

    /// Nil for anything forged, repeated or very old.
    mutating func open(_ packet: Data) -> Data? {
        let b = Data(packet)
        guard b.count >= 25, b[0] == Wire.video.rawValue else { return nil }
        let n = b[1..<9].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, slot = Int(n % Self.window)
        guard n > 0, n > newest || newest - n < Self.window, seen[slot] != n,
              let box = try? ChaChaPoly.SealedBox(nonce: SecureChannel.nonce(n), ciphertext: b[9..<(b.count - 16)], tag: b.suffix(16)),
              let body = try? ChaChaPoly.open(box, using: key, authenticating: b.prefix(9)) else { return nil }
        seen[slot] = n; newest = max(newest, n)
        return body
    }
}

func randomBytes(_ n: Int) -> Data { SymmetricKey(size: .init(bitCount: n * 8)).withUnsafeBytes { Data($0) } }
