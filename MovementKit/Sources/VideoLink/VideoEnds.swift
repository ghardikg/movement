import CoreVideo
import Foundation
import MotionCore

/// What the Mac tells the phone about the video, a few times a second and at once when it needs a keyframe.
public struct VideoFeedback: Sendable, Equatable {
    public var needsKey: Bool
    public var loss: Double, queueDelay: Double, roundTrip: Double?
    public init(needsKey: Bool, loss: Double, queueDelay: Double, roundTrip: Double?) {
        self.needsKey = needsKey; self.loss = loss; self.queueDelay = queueDelay; self.roundTrip = roundTrip
    }
    var encoded: Data {
        var d = Data([1, needsKey ? 1 : 0])
        for v in [loss * 10_000, queueDelay * 10_000, (roundTrip ?? 6) * 10_000] { let n = UInt16(max(0, min(65_535, v.rounded()))); d.append(UInt8(n >> 8)); d.append(UInt8(n & 255)) }
        return d
    }
    init?(_ data: Data) {
        let b = [UInt8](data)
        // Longer is fine, so a later version can add to the end.
        guard b.count >= 8, b[0] == 1 else { return nil }
        func get(_ i: Int) -> Double { Double(Int(b[i]) << 8 | Int(b[i + 1])) / 10_000 }
        self.init(needsKey: b[1] & 1 != 0, loss: min(get(2), 1), queueDelay: get(4), roundTrip: get(6) < 6 ? get(6) : nil)
    }
}

/// The phone's end: pictures in, pieces out. Adapts to what the Mac reports.
public final class VideoSender: @unchecked Sendable {
    private let lock = NSLock()
    private let send: @Sendable ([Data]) -> Bool
    private var encoder: VideoEncoder!
    private var packets = VideoPacketizer()
    private var control = VideoQualityController()
    private var group: Int?
    private var isOnNow = false, refused = 0, last = (taken: 0, dropped: 0)
    private let fixed: Bool

    /// `send` says whether the pieces were taken. `rung` holds one step of the ladder, for measuring, and `group` the
    /// pieces per parity piece.
    public init(codec: VideoCodec = .hevc, lowLatency: Bool = true, rung: Int? = nil, group: Int? = nil, send: @escaping @Sendable ([Data]) -> Bool) {
        self.send = send; self.group = group; fixed = rung != nil
        if let rung { control = VideoQualityController(rung: rung) }
        encoder = VideoEncoder(codec: codec, lowLatency: lowLatency) { [weak self] in self?.ship($0) }
        encoder.apply(VideoRung.ladder[control.rung])
    }

    /// Off costs nothing: the encoder is given back.
    public var isOn: Bool {
        get { lock.withLock { isOnNow } }
        set {
            guard lock.withLock({ defer { isOnNow = newValue }; return isOnNow != newValue }) else { return }
            if newValue { encoder.requestKeyframe() } else { encoder.stop() }
        }
    }
    public var rung: Int { lock.withLock { control.rung } }
    public var mode: (codec: VideoCodec, lowLatency: Bool)? { encoder.mode }

    /// Call with every camera picture and its capture time. Returns at once.
    public func add(_ buffer: CVPixelBuffer, time: Double) {
        guard isOn else { return }
        let heat = ProcessInfo.processInfo.thermalState
        // The bodies matter more than the picture. A phone about to throttle gives the picture up first.
        if heat == .critical { return }
        if !fixed {
            let side = min(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
            let top = heat == .serious ? 1 : VideoRung.ladder.lastIndex { $0.side <= side } ?? 0
            let new = lock.withLock { if control.top != top { control.top = top }; return control.rung }
            encoder.apply(VideoRung.ladder[new])
        }
        encoder.encode(buffer, time: time)
    }

    public func hear(_ message: Data) {
        guard let f = VideoFeedback(message) else { return }
        if f.needsKey { encoder.requestKeyframe() }
        let now = videoClock(), totals = encoder.totals
        lock.withLock {
            // Reports sent only to ask for a keyframe come in between and cover too little to judge by.
            guard !fixed, totals.taken - last.taken >= 8 else { return }
            let dropped = totals.dropped + refused - last.dropped
            let drops = Double(dropped) / Double(totals.taken - last.taken)
            last = (totals.taken, totals.dropped + refused)
            _ = control.update(.init(loss: f.loss, queueDelay: f.queueDelay, roundTrip: f.roundTrip, drops: drops), now: now)
            recentLoss = max(f.loss, recentLoss * 0.9)
        }
    }
    private var recentLoss = 0.0

    private func ship(_ f: EncodedFrame) {
        let dropped = encoder.totals.dropped
        let ok = lock.withLock {
            guard isOnNow else { return true }
            // More parity while pieces are actually being lost.
            let pieces = packets.split(f, rung: control.rung, group: group ?? (recentLoss > 0.005 ? 5 : 10), dropped: dropped + refused, now: videoClock())
            let ok = !pieces.isEmpty && send(pieces)
            if !ok { refused += 1 }
            return ok
        }
        // The frames after a missing one are useless until the next keyframe.
        if !ok { encoder.requestKeyframe() }
    }
}

/// Numbers for the diagnostics screen, over the last second or so. Times are in milliseconds, middle values.
public struct VideoStats: Sendable, Equatable {
    public var framesPerSecond = 0.0, megabits = 0.0
    public var width = 0, height = 0, rung = 0
    public var codec: VideoCodec?
    public var encode: Double?, decode: Double?
    /// Leaving the phone to the last piece arriving. Compares two clocks, so it is only as good as their match.
    public var network: Double?
    /// Capture to picture and bodies ready together.
    public var total: Double?
    /// How much older the newest picture is than the newest bodies.
    public var pictureAge: Double?
    /// Since connecting: dropped by the phone, never finished, too late for their bodies, and rescued by parity pieces.
    public var dropped = 0, lost = 0, late = 0, repaired = 0
    /// Share of pieces lost, 0...1.
    public var loss = 0.0
    public init() {}
}

/// Bodies ready for the tracker, with their picture when the video kept up.
public struct PairedBodies: Sendable {
    public var sample: BodySample
    public var aspect: Double
    /// Add to the phone's time to get this device's.
    public var offset: Double
    public var picture: VideoPicture?
    /// See `FramePairer.Output`.
    public var pictureAge: Double?
}

/// The Mac's end: pieces and bodies in, pairs out, all on one queue of its own.
public final class VideoReceiver: @unchecked Sendable {
    private struct Waiting: Sendable { var sample: BodySample, aspect: Double, offset: Double }

    private let queue = DispatchQueue(label: "movement.video.receive", qos: .userInteractive)
    private let reply: @Sendable (Data) -> Void
    private let output: @Sendable (PairedBodies) -> Void
    private var frames = VideoReassembler()
    private var pairs = FramePairer<Waiting, VideoPicture>()
    private var decoder: VideoDecoder!
    private var offset = 0.0
    private var reported = 0.0, loss = 0.0, trip: Double?
    /// Network times: the last few, and the best of each of the last ten seconds.
    private var recent: [Double] = [], best: [(second: Int, value: Double)] = []
    private struct Tick { var at: Double, bytes = 0, encode = 0.0, network = 0.0 }
    private var arrivals: [Tick] = [], decodes: [(at: Double, ms: Double)] = [], totals: [(at: Double, ms: Double)] = []
    private var facts = VideoStats()

    /// `reply` gets messages for the phone. Both closures are called on this object's queue.
    public init(reply: @escaping @Sendable (Data) -> Void, output: @escaping @Sendable (PairedBodies) -> Void) {
        self.reply = reply; self.output = output
        decoder = VideoDecoder(onPicture: { [weak self] d in self?.queue.async { [weak self] in self?.show(d) } },
                               onFailure: { [weak self] in self?.queue.async { [weak self] in self?.failed() } })
    }

    /// The link's latest round trip in seconds, passed on to the phone.
    public func setRoundTrip(_ r: Double?) { queue.async { [self] in trip = r } }
    /// Another phone, with another clock.
    public func reset() {
        queue.async { [self] in
            pairs.reset(); frames = VideoReassembler(); facts = VideoStats(); arrivals = []; decodes = []; totals = []; recent = []; best = []; reported = 0
        }
    }

    public func take(_ sample: BodySample, aspect: Double, offset: Double, at now: Double) {
        queue.async { [self] in hand(pairs.add(body: Waiting(sample: sample, aspect: aspect, offset: offset), time: sample.time, now: now)) }
    }

    public func take(piece: Data, offset: Double, at now: Double) {
        queue.async { [self] in
            self.offset = offset
            for f in frames.add(piece, now: now) {
                // The best case is what the distance costs. Anything above it is waiting in a queue somewhere.
                let network = f.arrived - (f.frame.time + f.sendDelay + offset)
                recent.append(network)
                let second = Int(now)
                if best.last?.second == second { best[best.count - 1].value = min(best[best.count - 1].value, network) } else { best.append((second, network)) }
                best.removeAll { $0.second < second - 10 }
                arrivals.append(Tick(at: now, bytes: f.frame.data.count, encode: f.frame.encodeTime * 1000, network: network * 1000))
                facts.rung = f.rung; facts.codec = f.frame.codec
                decoder.decode(f.frame)
            }
            report(now)
        }
    }

    public func stats() -> VideoStats {
        queue.sync {
            let now = videoClock()
            arrivals.removeAll { now - $0.at > 1.5 }; decodes.removeAll { now - $0.at > 1.5 }; totals.removeAll { now - $0.at > 1.5 }
            func middle(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.sorted()[v.count / 2] }
            var s = facts
            s.framesPerSecond = Double(decodes.count) / 1.5
            s.megabits = Double(arrivals.reduce(0) { $0 + $1.bytes }) * 8 / 1.5 / 1_000_000
            s.encode = middle(arrivals.map(\.encode)); s.network = middle(arrivals.map(\.network))
            s.decode = middle(decodes.map(\.ms)); s.total = middle(totals.map(\.ms))
            s.dropped = frames.counts.droppedBySender; s.lost = frames.counts.lost; s.late = pairs.stalePictures; s.repaired = frames.counts.repaired
            s.loss = loss
            return s
        }
    }

    private func report(_ now: Double) {
        let isAsking = frames.shouldAsk(now: now)
        guard isAsking || now - reported > 0.2 else { return }
        if now - reported > 0.2 { loss = frames.takeLoss(); reported = now }
        let queued = recent.isEmpty ? 0 : max(0, recent.sorted()[recent.count / 2] - (best.map(\.value).min() ?? 0))
        if recent.count >= 12 { recent.removeFirst(recent.count - 6) }
        reply(VideoFeedback(needsKey: isAsking, loss: loss, queueDelay: queued, roundTrip: trip).encoded)
    }

    private func failed() {
        frames.startOver()
        report(videoClock())
    }

    private func show(_ d: VideoDecoder.Decoded) {
        let now = videoClock()
        facts.width = d.picture.width; facts.height = d.picture.height
        decodes.append((now, d.decodeTime * 1000))
        hand(pairs.add(picture: d.picture, time: d.time, now: now))
    }

    private func hand(_ out: [FramePairer<Waiting, VideoPicture>.Output]) {
        for o in out {
            facts.pictureAge = o.pictureAge.map { $0 * 1000 }
            if o.picture != nil { let now = videoClock(); totals.append((now, (now - o.body.sample.time - o.body.offset) * 1000)) }
            output(PairedBodies(sample: o.body.sample, aspect: o.body.aspect, offset: o.body.offset, picture: o.picture, pictureAge: o.pictureAge))
        }
    }
}
