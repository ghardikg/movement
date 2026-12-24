import Foundation
import Network

/// How the phone and a TV app talk: small UDP packets on the local network, found over Bonjour.
///
/// Every packet holds the complete picture, so a lost one is simply replaced by the next. Nothing is resent
/// and nothing queues up, which is what keeps the delay low.
public enum PoseLink {
    public static let service = "_movementlink._udp"

    static var parameters: NWParameters {
        let p = NWParameters.udp
        p.includePeerToPeer = true
        p.serviceClass = .interactiveVideo
        return p
    }

    enum Kind: UInt8 { case frame = 1, ping, pong }

    static func packet(_ kind: Kind, _ body: Data = Data()) -> Data { Data([kind.rawValue]) + body }
    static func seconds(_ data: Data, at offset: Int) -> Double? {
        let s = data.dropFirst(offset).prefix(8)
        guard s.count == 8 else { return nil }
        let v = Double(bitPattern: s.reduce(0) { $0 << 8 | UInt64($1) })
        return v.isFinite ? v : nil
    }
    static func bytes(_ v: Double) -> Data { withUnsafeBytes(of: v.bitPattern.bigEndian) { Data($0) } }
}

/// Seconds on this device's monotonic clock, the same clock the camera uses.
func linkClock() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// Phone side: advertises itself and sends the newest frame to every TV that joined.
public final class LinkSender: @unchecked Sendable {
    private let queue = DispatchQueue(label: "movement.link.send", qos: .userInteractive)
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: (connection: NWConnection, heard: Double)] = [:]
    /// Number of connected TVs. Called on the main queue.
    public var onPeers: (@MainActor (Int) -> Void)?
    private var reported = 0

    public init() {}

    public func start(name: String) throws {
        let l = try NWListener(using: PoseLink.parameters)
        l.service = NWListener.Service(name: name, type: PoseLink.service)
        l.newConnectionHandler = { [weak self] in self?.accept($0) }
        l.start(queue: queue)
        listener = l
    }

    public func stop() {
        queue.async { [self] in
            listener?.cancel(); listener = nil
            peers.values.forEach { $0.connection.cancel() }
            peers = [:]
            report()
        }
    }

    public func send(_ frame: Data) {
        queue.async { [self] in
            let now = linkClock()
            for (id, p) in peers where now - p.heard > 4 { p.connection.cancel(); peers[id] = nil }
            report()
            for p in peers.values { p.connection.send(content: PoseLink.packet(.frame, frame), completion: .idempotent) }
        }
    }

    private func accept(_ c: NWConnection) {
        guard peers.count < 4 else { c.cancel(); return }
        c.start(queue: queue)
        receive(c)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if error != nil { c.cancel(); self.peers[ObjectIdentifier(c)] = nil; self.report(); return }
            if let data, let kind = data.first.flatMap(PoseLink.Kind.init) {
                self.peers[ObjectIdentifier(c)] = (c, linkClock())
                self.report()
                // Echo the TV's clock with ours, so the TV can work out the offset between them.
                if kind == .ping, let t = PoseLink.seconds(data, at: 1) {
                    c.send(content: PoseLink.packet(.pong, PoseLink.bytes(t) + PoseLink.bytes(linkClock())), completion: .idempotent)
                }
            }
            self.receive(c)
        }
    }

    private func report() {
        guard peers.count != reported else { return }
        reported = peers.count
        let n = reported, call = onPeers
        Task { @MainActor in call?(n) }
    }
}

public struct LinkStats: Sendable {
    /// Network round trip, milliseconds.
    public var roundTrip: Double?
    /// Packet made on the phone to packet received here, milliseconds.
    public var oneWayMedian: Double?, oneWayWorst: Double?
    public var packetsPerSecond = 0.0
    public init() {}
}

/// TV side: finds a phone, joins it and delivers frames.
public final class LinkReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "movement.link.receive", qos: .userInteractive)
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var timer: DispatchSourceTimer?
    private var lastHeard = 0.0
    private var pings: [(rtt: Double, offset: Double)] = []
    private var ages: [(at: Double, age: Double)] = []
    /// Frame, plus how to turn phone time into local time (nil until measured). Called on the link queue.
    public var onFrame: (@Sendable (Data, Double?) -> Void)?
    /// Reads the send time out of a frame, so the link can report delay without knowing the format.
    public var sentAt: (@Sendable (Data) -> Double?)?

    public init() {}

    public func start() {
        let b = NWBrowser(for: .bonjour(type: PoseLink.service, domain: nil), using: PoseLink.parameters)
        b.browseResultsChangedHandler = { [weak self] _, _ in self?.joinIfNeeded() }
        b.start(queue: queue)
        browser = b
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 0.25)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    public func stop() {
        queue.async { [self] in timer?.cancel(); browser?.cancel(); connection?.cancel(); timer = nil; browser = nil; connection = nil }
    }

    public func stats() -> LinkStats {
        queue.sync {
            var s = LinkStats()
            s.roundTrip = pings.map(\.rtt).min().map { $0 * 1000 }
            let now = linkClock()
            let recent = ages.filter { now - $0.at < 3 }.map(\.age).sorted()
            if !recent.isEmpty {
                s.oneWayMedian = recent[recent.count / 2] * 1000
                s.oneWayWorst = recent[recent.count * 95 / 100] * 1000
            }
            s.packetsPerSecond = Double(recent.count) / 3
            return s
        }
    }

    private func joinIfNeeded() {
        guard connection == nil, let found = browser?.browseResults.first else { return }
        let c = NWConnection(to: found.endpoint, using: PoseLink.parameters)
        connection = c
        lastHeard = linkClock()
        pings = []
        c.start(queue: queue)
        receive(c)
        tick()
    }

    private func tick() {
        guard let c = connection else { joinIfNeeded(); return }
        if linkClock() - lastHeard > 3 { c.cancel(); connection = nil; return }
        c.send(content: PoseLink.packet(.ping, PoseLink.bytes(linkClock())), completion: .idempotent)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.connection === c else { return }
            if error != nil { c.cancel(); self.connection = nil; return }
            if let data, let kind = data.first.flatMap(PoseLink.Kind.init) { self.handle(kind, data) }
            self.receive(c)
        }
    }

    private func handle(_ kind: PoseLink.Kind, _ data: Data) {
        let now = linkClock()
        lastHeard = now
        switch kind {
        case .pong:
            guard let mine = PoseLink.seconds(data, at: 1), let theirs = PoseLink.seconds(data, at: 9) else { return }
            let rtt = now - mine
            guard rtt >= 0, rtt < 2 else { return }
            pings.append((rtt, (mine + now) / 2 - theirs))
            if pings.count > 40 { pings.removeFirst() }
        case .frame:
            let body = Data(data.dropFirst())
            // The quickest round trip gives the most trustworthy clock offset.
            let offset = pings.min { $0.rtt < $1.rtt }?.offset
            if let offset, let sent = sentAt?(body) {
                ages.append((now, now - (sent + offset)))
                if ages.count > 400 { ages.removeFirst() }
            }
            onFrame?(body, offset)
        case .ping: break
        }
    }
}
