import Foundation
import Testing
@testable import PoseLink

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}

private func until(_ seconds: Double = 5, _ test: @Sendable () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if test() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return test()
}

@Suite(.serialized) struct SecureLinkTests {
    private let mac = LinkIdentity(name: "Mac"), phone = LinkIdentity(name: "Phone")

    private func channels() throws -> (SecureChannel, SecureChannel) {
        let a = randomBytes(16), b = randomBytes(16)
        return (try #require(SecureChannel(mine: phone, theirs: mac.publicKey, clientSalt: a, hostSalt: b, isHost: false)),
                try #require(SecureChannel(mine: mac, theirs: phone.publicKey, clientSalt: a, hostSalt: b, isHost: true)))
    }

    @Test func sealedPacketsOpenOnceAndCannotBeChanged() throws {
        var (p, m) = try channels()
        #expect(p.code == m.code)
        let body = Data("hello".utf8), sealed = p.seal(body), d = try #require(sealed)
        #expect(d.range(of: body) == nil)
        var forged = d; forged[12] ^= 1
        #expect(m.open(forged) == nil)
        #expect(m.open(d) == body)
        #expect(m.open(d) == nil) // replayed
        let old = p.seal(body)!, new = p.seal(body)!
        #expect(m.open(new) == body && m.open(old) == nil) // overtaken
        #expect(m.open(Data([3])) == nil && m.open(Data()) == nil)
    }

    @Test func videoPiecesMayOvertakeEachOtherButNotRepeat() throws {
        let (p, m) = try channels()
        var up = p.video, down = m.video, sealed = (0..<5000).map { n in up.seal(Data("\(n)".utf8))! }
        #expect(down.open(sealed[1]) == Data("1".utf8) && down.open(sealed[0]) == Data("0".utf8))
        #expect(down.open(sealed[0]) == nil && down.open(sealed[1]) == nil)
        sealed[2][12] ^= 1
        #expect(down.open(sealed[2]) == nil)
        #expect(down.open(sealed[4999]) != nil && down.open(sealed[3]) == nil && down.open(sealed[4000]) != nil && down.open(sealed[4000]) == nil)
        // Its key and its packets are its own: neither channel takes the other's.
        var body = p, other = m
        #expect(down.open(body.seal(Data([1]))!) == nil && other.open(up.seal(Data([1]))!) == nil)
        #expect(down.open(Data()) == nil && down.open(Data([4])) == nil)
    }

    @Test func aStrangerInTheMiddleShowsDifferentCodes() throws {
        let eve = LinkIdentity(name: "Eve"), a = randomBytes(16), b = randomBytes(16)
        let p = try #require(SecureChannel(mine: phone, theirs: eve.publicKey, clientSalt: a, hostSalt: b, isHost: false))
        let m = try #require(SecureChannel(mine: mac, theirs: eve.publicKey, clientSalt: a, hostSalt: b, isHost: true))
        #expect(p.code != m.code)
    }

    @Test func pairingCodeRoundTripsAndStaysLocal() throws {
        let c = PairingCode(name: "Hall & Mac+", addresses: ["192.168.1.4", "10.0.0.2"], port: 50123, publicKey: mac.publicKey, secret: randomBytes(16))
        #expect(PairingCode(c.url) == c)
        var far = c; far.addresses = ["8.8.8.8"]
        #expect(PairingCode(far.url) == nil)
        #expect(PairingCode(URL(string: "movement://pair?n=x")!) == nil)
        #expect(PairingCode(URL(string: "https://pair?n=x")!) == nil)
    }

    /// Real sockets on this machine: scan the code, connect, measure clocks, exchange messages, reconnect without asking.
    @Test func qrPairingConnectsAndStreams() async throws {
        let host = BodyHost(identity: mac), got = Box<[(Data, Double)]>([]), trust = Box<Set<Data>>([])
        host.onMessage = { d, _, offset in got.value.append((d, offset)) }
        host.onTrust = { trust.value = $0 }
        host.start()
        defer { host.stop() }
        #expect(await until { host.pairingCode() != nil })
        var code = try #require(host.pairingCode())
        code.addresses.insert("127.0.0.1", at: 0)
        let client = BodyClient(identity: phone), state = Box(BodyClient.State.idle), back = Box<[Data]>([])
        await MainActor.run { client.onState = { state.value = $0 } }
        client.onMessage = { back.value.append($0) }
        client.start()
        client.connect(with: code)
        #expect(await until { state.value == .connected("Mac") })
        #expect(await until { client.send(Data("body".utf8)); host.send(Data("phase".utf8)); return got.value.count > 5 && !back.value.isEmpty })
        #expect(got.value.last?.0 == Data("body".utf8))
        // Same machine, so the clocks agree and the measured offset has to be almost nothing.
        #expect(abs(got.value.last!.1) < 0.005)
        #expect(trust.value == [phone.publicKey])
        client.stop()
    }

    @Test func anUnknownPhoneWaitsForPermission() async throws {
        let host = BodyHost(identity: mac), hostState = Box(BodyHost.State.off), got = Box(0)
        await MainActor.run { host.onState = { hostState.value = $0 } }
        host.onMessage = { _, _, _ in got.value += 1 }
        host.start()
        defer { host.stop() }
        #expect(await until { host.pairingCode() != nil })
        var code = try #require(host.pairingCode())
        code.addresses = ["127.0.0.1"]; code.secret = randomBytes(16) // Did not see the real code.
        let client = BodyClient(identity: phone), state = Box(BodyClient.State.idle)
        await MainActor.run { client.onState = { state.value = $0 } }
        client.start(); client.connect(with: code)
        defer { client.stop() }
        #expect(await until { if case .asking = hostState.value, case .confirming = state.value { true } else { false } })
        guard case let .asking(r) = hostState.value, case let .confirming(_, shown) = state.value else { return }
        #expect(r.code == shown)
        #expect(!client.send(Data("x".utf8)) && !client.sendVideo([Data("x".utf8)]) && got.value == 0)
        host.answer(r, allow: true)
        #expect(await until { state.value == .connected("Mac") })
    }
}
