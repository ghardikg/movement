import CryptoKit
import Foundation
import Network

/// The phone streams body positions to the Mac. The Mac advertises itself; the phone finds it, or scans its QR code.
///
/// UDP with nothing resent and nothing queued: a late position is worth less than the next one.
public enum BodyLink {
    public static let service = "_movementbody._udp"

    static var parameters: NWParameters {
        let p = NWParameters.udp
        p.serviceClass = .interactiveVideo
        // Direct device-to-device Wi-Fi makes the radio hop between channels, which adds delay spikes. Both are on
        // the home network anyway.
        p.includePeerToPeer = false
        return p
    }

    // First byte inside an encrypted packet.
    static let ping: UInt8 = 0, pong: UInt8 = 1, message: UInt8 = 2, videoReply: UInt8 = 3
    static let timeout = 2.5
}

public struct LinkQuality: Sendable {
    /// Milliseconds.
    public var roundTrip: Double?
    /// The middle one of the last second. `roundTrip` is the best of the last twelve.
    public var roundTripNow: Double?
    /// The clock comparison can be off by up to this much, in milliseconds.
    public var clockError: Double? { roundTrip.map { $0 / 2 } }
    /// Packets that never arrived over the last seconds, 0...1.
    public var lost = 0.0
    public init() {}
}

// MARK: Mac

public final class BodyHost: @unchecked Sendable {
    public struct Request: Sendable, Equatable { public var name: String; public var code: String; var key: Data }
    public enum State: Sendable, Equatable { case off, waiting, asking(Request), connected(String), failed(String) }

    private final class Peer {
        let connection: NWConnection
        var key: Data, salt: Data, mySalt = randomBytes(16)
        var channel: SecureChannel, video: VideoChannel
        var name: String, verdict = Verdict.waiting, heard: Double
        init(_ c: NWConnection, _ hello: Hello, _ channel: SecureChannel, mySalt: Data, now: Double) {
            connection = c; key = hello.publicKey; salt = hello.salt; self.channel = channel; video = channel.video; name = hello.name; heard = now; self.mySalt = mySalt
        }
    }

    private let queue = DispatchQueue(label: "movement.host", qos: .userInteractive)
    private let me: LinkIdentity
    private let secret = randomBytes(16)
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var trusted: Set<Data>
    private var pings: [(at: Double, rtt: Double, offset: Double)] = []
    private var arrivals: [(at: Double, number: UInt32)] = []
    private var timer: DispatchSourceTimer?
    private var state = State.off { didSet { if state != oldValue { let s = state, f = onState; Task { @MainActor in f?(s) } } } }

    public var onState: (@MainActor @Sendable (State) -> Void)?
    private var isAdvertised = true
    /// False when macOS refused to advertise us, so phones can only join with the QR code.
    public var canBeFound: Bool { queue.sync { isAdvertised } }
    /// Message, arrival time, and what to add to the phone's clock to get ours. Called on the link queue.
    public var onMessage: (@Sendable (Data, Double, Double) -> Void)?
    /// A video piece, arrival time, and the same clock difference. Also on the link queue.
    public var onVideo: (@Sendable (Data, Double, Double) -> Void)?
    public var onTrust: (@Sendable (Set<Data>) -> Void)?
    /// For tests and automation only.
    public var acceptsEveryone = false

    public init(identity: LinkIdentity, trusted: Set<Data> = []) { me = identity; self.trusted = trusted }

    public func start() {
        queue.async { [self] in
            guard listener == nil else { return }
            listen(advertising: true)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 0.2)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    private func listen(advertising: Bool) {
        do {
            let l = try NWListener(using: BodyLink.parameters)
            // The short fingerprint lets a phone recognise a Mac it already knows.
            if advertising { l.service = .init(name: me.name, type: BodyLink.service, txtRecord: NWTXTRecord(["k": Self.fingerprint(me.publicKey)])) }
            l.newConnectionHandler = { [weak self] in self?.accept($0) }
            l.stateUpdateHandler = { [weak self, unowned l] s in
                switch s {
                case .ready: self?.state = .waiting
                // Being refused an entry in the network's directory should not take the QR code down with it.
                case .failed where advertising: l.cancel(); self?.isAdvertised = false; self?.listen(advertising: false)
                case let .failed(e): self?.state = .failed(e.localizedDescription)
                default: break
                }
            }
            l.start(queue: queue)
            listener = l
        } catch { state = .failed(error.localizedDescription) }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            listener?.cancel(); listener = nil
            peers.values.forEach { $0.connection.cancel() }
            peers = [:]; pings = []; arrivals = []
            state = .off
        }
    }

    public func answer(_ request: Request, allow: Bool) {
        queue.async { [self] in
            // The code ties the answer to exactly the connection that was on screen.
            guard let p = peers.values.first(where: { $0.key == request.key && $0.channel.code == request.code }) else { return }
            if allow { trust(p.key); admit(p) } else { p.verdict = .refused; welcome(p); refresh() }
        }
    }

    public func forgetEveryone() {
        queue.async { [self] in
            trusted = []; onTrust?([])
            peers.values.forEach { $0.connection.cancel() }
            peers = [:]; refresh()
        }
    }

    public func pairingCode() -> PairingCode? {
        queue.sync {
            guard let port = listener?.port?.rawValue, port > 0 else { return nil }
            let a = Self.addresses()
            return a.isEmpty ? nil : PairingCode(name: me.name, addresses: a, port: port, publicKey: me.publicKey, secret: secret)
        }
    }

    public func send(_ message: Data) {
        queue.async { [self] in if let p = active { transmit(p, Data([BodyLink.message]) + message) } }
    }

    /// Tells the phone how its video arrives. An older phone ignores it.
    public func sendVideoReply(_ message: Data) {
        queue.async { [self] in if let p = active { transmit(p, Data([BodyLink.videoReply]) + message) } }
    }

    public func quality() -> LinkQuality {
        queue.sync {
            var q = LinkQuality()
            q.roundTrip = pings.map(\.rtt).min().map { $0 * 1000 }
            let latest = pings.suffix(5).map(\.rtt).sorted()
            q.roundTripNow = latest.isEmpty ? nil : latest[latest.count / 2] * 1000
            let now = linkClock(), recent = arrivals.filter { now - $0.at < 3 }
            if let a = recent.first, let b = recent.last, b.number > a.number { q.lost = max(0, 1 - Double(recent.count - 1) / Double(b.number - a.number)) }
            return q
        }
    }

    public static func fingerprint(_ key: Data) -> String { Data(SHA256.hash(data: key).prefix(9)).base64EncodedString() }

    private var active: Peer? { peers.values.first { $0.verdict == .accepted } }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        receive(c)
        // A connection that never says anything useful does not stay.
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in if self?.peers[ObjectIdentifier(c)] == nil { c.cancel() } }
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if error != nil { c.cancel(); self.peers[ObjectIdentifier(c)] = nil; self.refresh(); return }
            if let data, let kind = data.first.flatMap(Wire.init) {
                switch kind {
                case .hello: if let h = Hello(data) { self.greet(c, h) }
                case .sealed: if let p = self.peers[ObjectIdentifier(c)], let body = p.channel.open(data) { self.handle(p, body) }
                case .video: self.watch(c, data)
                case .welcome: break
                }
            }
            self.receive(c)
        }
    }

    private func watch(_ c: NWConnection, _ data: Data) {
        guard let p = peers[ObjectIdentifier(c)], p.verdict == .accepted, let piece = p.video.open(data) else { return }
        p.heard = linkClock()
        if let offset = pings.min(by: { $0.rtt < $1.rtt })?.offset { onVideo?(piece, p.heard, offset) }
    }

    private func greet(_ c: NWConnection, _ h: Hello) {
        let id = ObjectIdentifier(c)
        if let p = peers[id], p.key == h.publicKey, p.salt == h.salt { p.heard = max(p.heard, p.verdict == .accepted ? 0 : linkClock()); welcome(p); return }
        guard peers[id] == nil, peers.count < 6 else { return }
        let salt = randomBytes(16)
        guard let channel = SecureChannel(mine: me, theirs: h.publicKey, clientSalt: h.salt, hostSalt: salt, isHost: true) else { return }
        let p = Peer(c, h, channel, mySalt: salt, now: linkClock())
        peers[id] = p
        let scanned = h.proof == Hello.prove(h.publicKey, h.salt, secret)
        if scanned { trust(h.publicKey) }
        if let a = active, a.key != h.publicKey { p.verdict = .busy; welcome(p); return }
        if trusted.contains(h.publicKey) || acceptsEveryone { admit(p) } else { welcome(p); refresh() }
    }

    private func trust(_ key: Data) { if trusted.insert(key).inserted { onTrust?(trusted) } }

    private func admit(_ p: Peer) {
        // The same phone reconnecting replaces its old connection.
        for (id, old) in peers where old !== p && old.key == p.key { old.connection.cancel(); peers[id] = nil }
        p.verdict = .accepted; p.heard = linkClock()
        pings = []; arrivals = []
        welcome(p); refresh()
    }

    private func welcome(_ p: Peer) {
        p.connection.send(content: Welcome(publicKey: me.publicKey, salt: p.mySalt, verdict: p.verdict, name: me.name).encoded, completion: .idempotent)
    }

    private func transmit(_ p: Peer, _ body: Data) {
        if let d = p.channel.seal(body) { p.connection.send(content: d, completion: .idempotent) }
    }

    private func tick() {
        let now = linkClock()
        for (id, p) in peers where now - p.heard > BodyLink.timeout { p.connection.cancel(); peers[id] = nil }
        if let p = active { transmit(p, Data([BodyLink.ping]) + PoseLink.bytes(now)) }
        refresh()
    }

    private func refresh() {
        guard listener != nil else { return }
        if case .failed = state { return }
        if let a = active { state = .connected(a.name) } else if let w = peers.values.filter({ $0.verdict == .waiting }).min(by: { $0.name < $1.name }) {
            state = .asking(Request(name: w.name, code: w.channel.code, key: w.key))
        } else if state != .off { state = .waiting }
    }

    private func handle(_ p: Peer, _ body: Data) {
        guard p.verdict == .accepted, let kind = body.first else { return }
        let now = linkClock()
        p.heard = now
        if kind == BodyLink.pong, let mine = PoseLink.seconds(body, at: 1), let theirs = PoseLink.seconds(body, at: 9) {
            let rtt = now - mine
            guard rtt >= 0, rtt < 2 else { return }
            pings.append((now, rtt, (mine + now) / 2 - theirs))
            // Clocks drift apart slowly, so old measurements go.
            pings.removeAll { now - $0.at > 12 }
        } else if kind == BodyLink.message, body.count > 5 {
            let number = body.dropFirst().prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            arrivals.append((now, number))
            if arrivals.count > 400 { arrivals.removeFirst(100) }
            // The quickest round trip gives the most trustworthy clock offset.
            guard let offset = pings.min(by: { $0.rtt < $1.rtt })?.offset else { return }
            onMessage?(Data(body.dropFirst(5)), now, offset)
        }
    }

    /// This Mac's addresses on local networks.
    static func addresses() -> [String] {
        var out: [String] = [], list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var i = list
        while let a = i {
            defer { i = a.pointee.ifa_next }
            guard let s = a.pointee.ifa_addr, s.pointee.sa_family == UInt8(AF_INET), a.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: a.pointee.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(s, socklen_t(s.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if PairingCode.isLocal(text), !text.hasPrefix("169.254") { out.append(text) }
        }
        return out
    }
}

// MARK: Phone

public final class BodyClient: @unchecked Sendable {
    public struct Host: Sendable, Identifiable, Equatable { public var id: String { name }; public var name: String; public var isKnown: Bool; let fingerprint: String }
    public enum State: Sendable, Equatable { case idle, searching, connecting(String), confirming(String, code: String), connected(String), refused(String), busy(String), lost(String) }

    private enum Target { case found(NWEndpoint, String), scanned(PairingCode) }

    private let queue = DispatchQueue(label: "movement.client", qos: .userInteractive)
    private let me: LinkIdentity
    private var browser: NWBrowser?
    private var timer: DispatchSourceTimer?
    private var target: Target?
    private var address = 0
    private var connection: NWConnection?
    private var salt = Data()
    private var channel: SecureChannel?
    private let lane = VideoLane()
    private var hostKey: Data?
    private var isAccepted = false
    private var heard = 0.0, tried = 0.0
    private var number: UInt32 = 0
    private var inFlight = 0
    private var known: Set<Data>
    private var pausesAutomatic = false
    private var endpoints: [(host: Host, endpoint: NWEndpoint)] = []
    private var state = State.idle { didSet { if state != oldValue { let s = state, f = onState; Task { @MainActor in f?(s) } } } }

    public var onState: (@MainActor @Sendable (State) -> Void)?
    public var onHosts: (@MainActor @Sendable ([Host]) -> Void)?
    public var onMessage: (@Sendable (Data) -> Void)?
    /// What the Mac says about the video.
    public var onVideoReply: (@Sendable (Data) -> Void)?
    public var onTrust: (@Sendable (Set<Data>) -> Void)?

    public init(identity: LinkIdentity, trusted: Set<Data> = []) { me = identity; known = trusted }

    /// Looks for Macs, and joins one it already knows by itself.
    public func start() {
        queue.async { [self] in
            guard browser == nil else { return }
            pausesAutomatic = false
            state = .searching
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: BodyLink.service, domain: nil), using: BodyLink.parameters)
            b.browseResultsChangedHandler = { [weak self] found, _ in self?.update(found) }
            b.start(queue: queue)
            browser = b
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.2, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil; browser?.cancel(); browser = nil
            drop(); target = nil; state = .idle
        }
    }

    public func connect(to host: Host) {
        queue.async { [self] in if let e = endpoints.first(where: { $0.host == host }) { begin(.found(e.endpoint, host.name)) } }
    }
    public func connect(with code: PairingCode) { queue.async { [self] in begin(.scanned(code)) } }

    public func disconnect() {
        queue.async { [self] in drop(); target = nil; pausesAutomatic = true; if browser != nil { state = .searching } }
    }

    /// Drops the message when the network is behind, because the next one is newer anyway. False if dropped.
    @discardableResult
    public func send(_ message: Data) -> Bool {
        queue.sync {
            guard isAccepted, let c = connection, inFlight < 2 else { return false }
            number &+= 1
            let body = Data([BodyLink.message]) + withUnsafeBytes(of: number.bigEndian) { Data($0) } + message
            guard let d = channel?.seal(body) else { return false }
            inFlight += 1
            c.send(content: d, completion: .contentProcessed { [weak self] _ in
                guard let self, self.connection === c else { return }
                self.inFlight -= 1
            })
            return true
        }
    }

    /// The pieces of one video frame, at most about 1200 bytes each. They leave over a few milliseconds and never hold up
    /// `send`. False when the network is behind and the frame, with any before it still waiting, was dropped.
    @discardableResult
    public func sendVideo(_ pieces: [Data]) -> Bool { lane.send(pieces) }

    private func update(_ found: Set<NWBrowser.Result>) {
        endpoints = found.compactMap { r in
            guard case let .service(name, _, _, _) = r.endpoint else { return nil }
            var print = ""
            if case let .bonjour(txt) = r.metadata { print = txt["k"] ?? "" }
            let isKnown = known.contains { BodyHost.fingerprint($0) == print }
            return (Host(name: name, isKnown: isKnown, fingerprint: print), r.endpoint)
        }.sorted { $0.0.name < $1.0.name }
        let list = endpoints.map(\.host), f = onHosts
        Task { @MainActor in f?(list) }
        autoJoin()
    }

    private func autoJoin() {
        guard target == nil, !pausesAutomatic, let k = endpoints.first(where: \.host.isKnown) else { return }
        begin(.found(k.endpoint, k.host.name))
    }

    private var targetName: String {
        switch target { case let .found(_, n): n; case let .scanned(c): c.name; case nil: "" }
    }

    private func begin(_ t: Target) {
        drop()
        target = t; address = 0; pausesAutomatic = false
        state = .connecting(targetName)
        open()
    }

    private func open() {
        drop()
        let endpoint: NWEndpoint
        switch target {
        case let .found(e, _): endpoint = e
        case let .scanned(c): endpoint = .hostPort(host: .init(c.addresses[address % c.addresses.count]), port: .init(rawValue: c.port)!)
        case nil: return
        }
        let c = NWConnection(to: endpoint, using: BodyLink.parameters)
        connection = c
        salt = randomBytes(16)
        tried = linkClock()
        c.start(queue: queue)
        receive(c)
        hello()
    }

    private func drop() {
        lane.close()
        connection?.cancel(); connection = nil
        channel = nil; hostKey = nil; isAccepted = false; inFlight = 0; heard = 0
    }

    private func hello() {
        var secret: Data?
        if case let .scanned(c) = target { secret = c.secret }
        connection?.send(content: Hello(identity: me, salt: salt, secret: secret).encoded, completion: .idempotent)
    }

    private func tick() {
        guard target != nil else { autoJoin(); return }
        let now = linkClock()
        if isAccepted {
            if now - heard > BodyLink.timeout { state = .lost(targetName); open() }
            return
        }
        if connection == nil { if now - tried > 1 { open() }; return }
        if heard == 0, now - tried > 1.5 { address += 1; open(); return }
        if heard > 0, now - heard > BodyLink.timeout { open(); return }
        hello()
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.connection === c else { return }
            if error != nil { c.cancel(); self.connection = nil; self.isAccepted = false; self.lane.close(); return }
            if let data, let kind = data.first.flatMap(Wire.init) {
                switch kind {
                case .welcome: if let w = Welcome(data) { self.greeted(w) }
                case .sealed: if let body = self.channel?.open(data) { self.handle(body) }
                case .hello, .video: break
                }
            }
            self.receive(c)
        }
    }

    private func greeted(_ w: Welcome) {
        // The Mac has to be the one on the QR code, or the one recognised from before.
        switch target {
        case let .scanned(c): guard w.publicKey == c.publicKey else { return }
        case let .found(_, name):
            if let h = endpoints.first(where: { $0.host.name == name })?.host, h.isKnown {
                guard known.contains(w.publicKey) else { return }
            }
        case nil: return
        }
        if channel == nil {
            guard let ch = SecureChannel(mine: me, theirs: w.publicKey, clientSalt: salt, hostSalt: w.salt, isHost: false) else { return }
            channel = ch; hostKey = w.publicKey
        } else if hostKey != w.publicKey { return }
        heard = linkClock()
        guard !isAccepted else { return }
        switch w.verdict {
        case .waiting: state = .confirming(targetName, code: channel!.code)
        case .refused: state = .refused(targetName); drop(); target = nil; pausesAutomatic = true
        case .busy: state = .busy(targetName); drop(); target = nil; pausesAutomatic = true
        // A plain welcome could be faked. The first packet that decrypts, a ping, is what proves it.
        case .accepted: break
        }
    }

    private func handle(_ body: Data) {
        guard let kind = body.first, let key = hostKey else { return }
        heard = linkClock()
        if !isAccepted {
            isAccepted = true
            if let c = connection, let v = channel?.video { lane.open(c, v) }
            if known.insert(key).inserted { onTrust?(known) }
            state = .connected(targetName)
        }
        if kind == BodyLink.ping, let t = PoseLink.seconds(body, at: 1) {
            if let d = channel?.seal(Data([BodyLink.pong]) + PoseLink.bytes(t) + PoseLink.bytes(linkClock())) { connection?.send(content: d, completion: .idempotent) }
        } else if kind == BodyLink.message { onMessage?(Data(body.dropFirst())) } else if kind == BodyLink.videoReply { onVideoReply?(Data(body.dropFirst())) }
    }
}

/// Lets video out in small bursts on a queue of its own, so a body packet never has more than two bursts in front of it.
private final class VideoLane: @unchecked Sendable {
    /// About 150 Mbit/s while sending: fast enough that a normal frame takes 1 or 2 ms, slow enough not to flood a router.
    private static let burst = 16, gap = DispatchTimeInterval.milliseconds(1)

    private let queue = DispatchQueue(label: "movement.client.video", qos: .userInteractive)
    private var connection: NWConnection?
    private var channel: VideoChannel?
    private var waiting: [ArraySlice<Data>] = []
    private var onWire = 0, isPacing = false
    /// Strict, because the system may otherwise save power by calling several milliseconds late.
    private let timer: DispatchSourceTimer

    init() {
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.setEventHandler { [weak self] in self?.next() }
        timer.activate()
    }
    deinit { timer.cancel() }

    func open(_ c: NWConnection, _ v: VideoChannel) { queue.async { [self] in connection = c; channel = v; waiting = []; onWire = 0 } }
    func close() { queue.async { [self] in connection = nil; channel = nil; waiting = [] } }

    func send(_ pieces: [Data]) -> Bool {
        queue.sync {
            guard connection != nil else { return false }
            // Two older frames still here means the network cannot keep up. Old pictures are worth nothing.
            guard waiting.count < 2 else { waiting = []; return false }
            waiting.append(pieces[...])
            if !isPacing { next() }
            return true
        }
    }

    private func next() {
        isPacing = false
        // When two bursts have not even left this device, their completion calls again.
        guard let c = connection, onWire < 2, !waiting.isEmpty else { return }
        var out: [Data] = []
        while out.count < Self.burst, let piece = waiting.first?.first {
            waiting[0].removeFirst()
            if waiting[0].isEmpty { waiting.removeFirst() }
            if let d = channel?.seal(piece) { out.append(d) }
        }
        guard !out.isEmpty else { return }
        onWire += 1
        c.batch {
            for (i, d) in out.enumerated() {
                c.send(content: d, completion: i < out.count - 1 ? .idempotent : .contentProcessed { [weak self] _ in
                    self?.queue.async { [weak self] in
                        guard let self, self.connection === c else { return }
                        self.onWire -= 1
                        if !self.isPacing { self.next() }
                    }
                })
            }
        }
        isPacing = true
        timer.schedule(deadline: .now() + Self.gap, leeway: .nanoseconds(0))
    }
}
