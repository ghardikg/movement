import Foundation

/// What stands in front of every piece of a frame.
struct PieceHeader: Equatable {
    static let size = 35, version: UInt8 = 1
    /// A new number for every start of the app, so leftovers of the last one are not mistaken for this one.
    var stream: UInt8
    var isKey = false, codec = VideoCodec.hevc, isParity = false
    var rung: UInt8 = 0
    var frame: UInt32
    /// Counts all pieces ever sent, which is what loss is measured with.
    var sequence: UInt32 = 0
    var index: UInt16, count: UInt16
    var total: UInt32
    var time: Double
    /// Hundredths of a millisecond: spent encoding, and from capture to the first piece leaving.
    var encode: UInt16 = 0, delay: UInt16 = 0
    var back: UInt8 = 1
    /// How many parity pieces the frame has.
    var parity: UInt8 = 0
    /// Frames the sender had to drop, counting round and round.
    var dropped: UInt8 = 0

    func encoded(_ body: Data) -> Data {
        var d = Data(capacity: Self.size + body.count)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(Self.version); put(stream); put(UInt8((isKey ? 1 : 0) | (codec == .h264 ? 2 : 0) | (isParity ? 4 : 0))); put(rung)
        put(frame); put(sequence); put(index); put(count); put(total); put(time.bitPattern); put(encode); put(delay); put(back); put(parity); put(dropped)
        d.append(body)
        return d
    }

    /// Nil unless every number in it makes sense together.
    static func read(_ data: Data) -> (PieceHeader, body: Data)? {
        guard data.count > size else { return nil }
        var at = data.startIndex
        func get<T: FixedWidthInteger>(_: T.Type) -> T {
            var v: T = 0
            for i in 0..<MemoryLayout<T>.size { v |= T(truncatingIfNeeded: data[at + i]) << T(i * 8) }
            at += MemoryLayout<T>.size
            return v
        }
        guard get(UInt8.self) == version else { return nil }
        let stream = get(UInt8.self), flags = get(UInt8.self), rung = get(UInt8.self)
        guard flags < 8 else { return nil }
        let h = PieceHeader(stream: stream, isKey: flags & 1 != 0, codec: flags & 2 != 0 ? .h264 : .hevc, isParity: flags & 4 != 0, rung: rung, frame: get(UInt32.self), sequence: get(UInt32.self),
                            index: get(UInt16.self), count: get(UInt16.self), total: get(UInt32.self), time: Double(bitPattern: get(UInt64.self)),
                            encode: get(UInt16.self), delay: get(UInt16.self), back: get(UInt8.self), parity: get(UInt8.self), dropped: get(UInt8.self))
        let piece = VideoPacketizer.pieceSize, body = data[at...], total = Int(h.total), count = Int(h.count), index = Int(h.index)
        guard h.time.isFinite, h.back > 0, count > 0, count <= VideoPacketizer.maxPieces, Int(h.parity) <= count, total > 0, (total + piece - 1) / piece == count else { return nil }
        if h.isParity { guard index < Int(h.parity), body.count == min(piece, total) else { return nil } } else {
            guard index < count, body.count == (index == count - 1 ? total - index * piece : piece) else { return nil }
        }
        return (h, body)
    }

    func belongs(with o: PieceHeader) -> Bool {
        frame == o.frame && total == o.total && time == o.time && isKey == o.isKey && codec == o.codec && back == o.back && parity == o.parity
    }
}

/// Cuts frames into pieces that fit one network packet each, encryption included.
public struct VideoPacketizer: Sendable {
    /// With all headers still under 1232 bytes, the most that fits any IPv6 path without being cut up again.
    public static let pieceSize = 1150
    static let maxPieces = 900

    private let stream: UInt8
    private var frame: UInt32 = 0, sequence: UInt32 = 0
    public init(stream: UInt8 = .random(in: 0...255)) { self.stream = stream }

    /// `group` is how many pieces share one parity piece, which can stand in for any one of them. 0 sends none.
    /// Empty when the frame is too big to send, and then the next one has to be a keyframe.
    public mutating func split(_ f: EncodedFrame, rung: Int = 0, group: Int = 10, dropped: Int = 0, now: Double) -> [Data] {
        let piece = Self.pieceSize, count = (f.data.count + piece - 1) / piece
        frame &+= 1
        guard count > 0, count <= Self.maxPieces else { return [] }
        let groups = group > 0 ? min(255, (count + group - 1) / group) : 0
        func ticks(_ s: Double) -> UInt16 { UInt16(max(0, min(65_000, s * 100_000))) }
        var h = PieceHeader(stream: stream, isKey: f.isKey, codec: f.codec, rung: UInt8(clamping: rung), frame: frame, index: 0, count: UInt16(count), total: UInt32(f.data.count), time: f.time,
                            encode: ticks(f.encodeTime), delay: ticks(now - f.time), back: f.back, parity: UInt8(groups), dropped: UInt8(truncatingIfNeeded: dropped))
        var out: [Data] = []
        out.reserveCapacity(count + groups)
        func add(_ body: Data) { h.sequence = sequence; sequence &+= 1; out.append(h.encoded(body)) }
        let data = f.data, first = data.startIndex
        for i in 0..<count { h.index = UInt16(i); add(data[(first + i * piece)..<min(first + (i + 1) * piece, data.endIndex)]) }
        h.isParity = true
        for g in 0..<groups {
            // Neighbours are in different groups, so a short burst of loss hits each group only once.
            var sum = Data(count: min(piece, data.count))
            for i in stride(from: g, to: count, by: groups) { data.combine(first + i * piece, into: &sum) }
            h.index = UInt16(g); add(sum)
        }
        return out
    }
}

private extension Data {
    /// XORs what starts at `from` onto `sum`. Missing bytes at the end count as zero.
    func combine(_ from: Int, into sum: inout Data) {
        let n = Swift.min(sum.count, endIndex - from), offset = from - startIndex
        guard n > 0 else { return }
        // Eight bytes at a time, which matters in debug builds.
        withUnsafeBytes { a in
            sum.withUnsafeMutableBytes { b in
                var i = 0
                while i + 8 <= n {
                    b.storeBytes(of: b.loadUnaligned(fromByteOffset: i, as: UInt64.self) ^ a.loadUnaligned(fromByteOffset: offset + i, as: UInt64.self), toByteOffset: i, as: UInt64.self)
                    i += 8
                }
                while i < n { b[i] ^= a[offset + i]; i += 1 }
            }
        }
    }
}

public struct ReceivedFrame: Sendable {
    public var frame: EncodedFrame
    public var rung: Int
    /// Arrival of its last piece, on this device's clock, and capture to sending on the other's.
    public var arrived: Double, sendDelay: Double
}

/// Puts frames back together. Holds at most three unfinished ones and never waits long for any.
public struct VideoReassembler: Sendable {
    public struct Counts: Sendable, Equatable {
        public var complete = 0, repaired = 0, lost = 0, latePieces = 0, malformed = 0, droppedBySender = 0
    }
    private struct Partial {
        var header: PieceHeader, data: Data, have: [Bool], missing: Int
        var parity: [Int: Data] = [:]
        var touched: Double, finished: Double? = nil
    }
    static let limit = 3
    /// How long a finished frame waits for the one it builds on, on networks where packets overtake each other. On all
    /// others, a gap is a loss, and waiting would only make it longer.
    static let grace = 0.02

    public private(set) var counts = Counts()
    /// True until a keyframe arrives, and again whenever a frame that others build on is lost.
    public private(set) var needsKey = true
    private var stream: UInt8?, lastStream: UInt8?
    private var inFlight: [Partial] = []
    private var delivered: [UInt32] = []
    private var givenUp: UInt32 = 0
    private var lastAsked = -Double.infinity, overtaken = -Double.infinity
    private var lastDropped: UInt8?
    private var highest: UInt32?, reported: UInt32 = 0, got = 0
    public init() {}

    /// Finished frames in the order the decoder needs them. Bad or stale input gives none.
    public mutating func add(_ piece: Data, now: Double) -> [ReceivedFrame] {
        guard let (h, body) = PieceHeader.read(piece) else { counts.malformed += 1; return [] }
        if h.stream != stream {
            guard h.stream != lastStream || stream == nil else { counts.latePieces += 1; return [] }
            lastStream = stream; stream = h.stream
            inFlight = []; delivered = []; givenUp = 0; needsKey = true; lastAsked = -.infinity; lastDropped = nil; highest = nil
        }
        count(h, now)
        if let last = delivered.last, h.frame <= last {
            // Parity usually comes after its frame is already done, and that is not late.
            if !delivered.contains(h.frame) { counts.latePieces += 1 }
            return []
        }
        var i = inFlight.firstIndex { $0.header.frame == h.frame }
        if i == nil {
            // Without the keyframe before it, a frame is of no use to anyone.
            if needsKey, !h.isKey, !inFlight.contains(where: { $0.header.isKey && $0.header.frame < h.frame }) { return [] }
            if inFlight.count == Self.limit {
                guard h.frame > inFlight[0].header.frame else { counts.latePieces += 1; return [] }
                let old = inFlight.removeFirst().header
                givenUp = old.frame
                if old.isKey { needsKey = true; inFlight.removeAll { !$0.header.isKey } }
                if needsKey, !h.isKey, !inFlight.contains(where: \.header.isKey) { return [] }
            }
            inFlight.append(Partial(header: h, data: Data(count: Int(h.total)), have: Array(repeating: false, count: Int(h.count)), missing: Int(h.count), touched: now))
            inFlight.sort { $0.header.frame < $1.header.frame }
            i = inFlight.firstIndex { $0.header.frame == h.frame }
        }
        guard let i, inFlight[i].header.belongs(with: h) else { counts.malformed += 1; return [] }
        store(body, h, at: i, now)
        return drain(now)
    }

    /// True when it is time to ask for a keyframe. Asking again waits a tenth of a second.
    public mutating func shouldAsk(now: Double) -> Bool {
        guard needsKey, stream != nil, now - lastAsked > 0.1 else { return false }
        // One is already coming in.
        if inFlight.contains(where: { $0.header.isKey && now - $0.touched < 0.03 }) { return false }
        lastAsked = now
        return true
    }

    /// The decoder could not use what it got.
    public mutating func startOver() { needsKey = true; inFlight.removeAll { !$0.header.isKey } }

    /// Share of pieces lost since the last call, before any repair.
    public mutating func takeLoss() -> Double {
        guard let highest, highest > reported else { got = 0; return 0 }
        let loss = 1 - Double(got) / Double(highest - reported)
        reported = highest; got = 0
        return min(max(loss, 0), 1)
    }

    private mutating func count(_ h: PieceHeader, _ now: Double) {
        if let top = highest, h.sequence < top { overtaken = now }
        if let top = highest { highest = max(top, h.sequence); got += 1 } else { highest = h.sequence; reported = h.sequence; got = 0 }
        if let last = lastDropped {
            // Late pieces carry an older count, which would read as nearly a full round.
            let new = h.dropped &- last
            if new < 128 { counts.droppedBySender += Int(new); lastDropped = h.dropped }
        } else { lastDropped = h.dropped }
    }

    private mutating func store(_ body: Data, _ h: PieceHeader, at i: Int, _ now: Double) {
        let size = VideoPacketizer.pieceSize, index = Int(h.index), groups = Int(h.parity)
        inFlight[i].touched = now
        guard inFlight[i].finished == nil else { return }
        if h.isParity { inFlight[i].parity[index] = Data(body) } else {
            guard !inFlight[i].have[index] else { return }
            inFlight[i].data.replaceSubrange(index * size..<index * size + body.count, with: body)
            inFlight[i].have[index] = true; inFlight[i].missing -= 1
        }
        if inFlight[i].missing > 0, groups > 0 {
            // One missing piece in a group is everything the others and the parity do not explain.
            let g = h.isParity ? index : index % groups, members = stride(from: g, to: Int(h.count), by: groups)
            let gone = members.filter { !inFlight[i].have[$0] }
            if gone.count == 1, var sum = inFlight[i].parity[g] {
                for m in members where m != gone[0] { inFlight[i].data.combine(m * size, into: &sum) }
                let start = gone[0] * size, end = min(start + size, Int(h.total))
                inFlight[i].data.replaceSubrange(start..<end, with: sum.prefix(end - start))
                inFlight[i].have[gone[0]] = true; inFlight[i].missing -= 1
                counts.repaired += 1
            }
        }
        if inFlight[i].missing == 0 { inFlight[i].finished = now }
    }

    private mutating func drain(_ now: Double) -> [ReceivedFrame] {
        var out: [ReceivedFrame] = []
        while true {
            // A finished keyframe makes everything before it pointless. Otherwise a frame needs the one it builds on.
            let next = inFlight.lastIndex { $0.finished != nil && $0.header.isKey }
                ?? (needsKey ? nil : inFlight.firstIndex { $0.finished != nil && delivered.contains($0.header.frame &- UInt32($0.header.back)) })
            guard let next else { break }
            let p = inFlight[next], h = p.header
            counts.lost += h.isKey && delivered.isEmpty ? 0 : max(0, Int(h.frame) - Int(delivered.last ?? h.frame) - 1)
            counts.complete += 1
            inFlight.removeSubrange(0...next)
            if h.isKey { needsKey = false; delivered = [] }
            delivered.append(h.frame)
            if delivered.count > 8 { delivered.removeFirst() }
            out.append(ReceivedFrame(frame: EncodedFrame(time: h.time, codec: h.codec, isKey: h.isKey, back: h.back, data: p.data, encodeTime: Double(h.encode) / 100_000),
                                     rung: Int(h.rung), arrived: now, sendDelay: Double(h.delay) / 100_000))
        }
        // Something finished builds on a frame that was given up, or has waited too long for it.
        let grace = now - overtaken < 5 ? Self.grace : 0
        if !needsKey, inFlight.contains(where: { p in p.finished.map { now - $0 >= grace || p.header.frame &- UInt32(p.header.back) <= givenUp } ?? false }) {
            needsKey = true
            inFlight.removeAll { !$0.header.isKey }
        }
        return out
    }
}
