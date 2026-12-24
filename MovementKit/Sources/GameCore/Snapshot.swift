import Foundation
import MotionCore

/// Everything a screen needs to draw one frame. The phone draws from it, and a TV app gets the same thing over the network.
public struct Snapshot: Sendable, Equatable {
    public enum Phase: UInt8, Sendable { case waiting, calibrating, playing, paused, results }

    public struct Player: Sendable, Equatable {
        public var id: UInt8 = 0
        public var isVisible = false
        /// Skeleton relative to the standing shoulder centre, in torsos, x right, y up.
        public var joints: [Vec?] = Array(repeating: nil, count: Joint.count)
        public var score = 0
        public var combo = 0
        public var bestCombo = 0
        public var stars = 0
        /// Where the game thinks each fist is, left then right.
        public var fists: [Vec?] = [nil, nil]
        public var reach = Reach.typical
        /// Calibration progress, 0...1.
        public var ready = 0.0
        public var recent: [Judged] = []
        public init() {}
        public subscript(_ j: Joint) -> Vec? { joints[j.rawValue] }
    }

    public var phase: Phase = .waiting
    /// Host time on the phone when this was made.
    public var sentAt = 0.0
    /// Host time of the camera frame behind the skeletons.
    public var capturedAt = 0.0
    public var songTime = 0.0
    public var seed: UInt32 = 0
    public var difficulty: Difficulty = .normal
    public var players: [Player] = []
    /// The hit rules that matter for drawing: orbs wait at the player for exactly as long as they can be hit.
    public var hitRadius = HitRules.standard.radius, early = HitRules.standard.early, late = HitRules.standard.late

    public init() {}
}

extension Snapshot {
    private static let version: UInt8 = 2

    /// About 100 bytes per player, so a frame always fits in one network packet.
    public func encoded() -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func small(_ v: Double) -> Int16 { Int16(max(-32000, min(32000, (v * 4000).rounded()))) }
        put(Self.version); put(phase.rawValue); put(difficulty.rawValue); put(UInt8(players.count))
        put(seed); put(sentAt.bitPattern); put(capturedAt.bitPattern); put(songTime.bitPattern)
        put(small(hitRadius)); put(small(early)); put(small(late))
        for p in players {
            put(p.id); put(UInt8(p.isVisible ? 1 : 0)); put(UInt8(max(0, min(5, p.stars)))); put(UInt8(max(0, min(1, p.ready)) * 255))
            put(UInt32(max(0, p.score))); put(UInt16(clamping: p.combo)); put(UInt16(clamping: p.bestCombo))
            var mask: UInt16 = 0
            for (i, j) in p.joints.enumerated() where j != nil { mask |= 1 << UInt16(i) }
            put(mask)
            for case let j? in p.joints { put(small(j.x)); put(small(j.y)) }
            put(small(p.reach.shoulder)); put(small(p.reach.arm))
            put(UInt8((p.fists[0] == nil ? 0 : 1) | (p.fists[1] == nil ? 0 : 2)))
            for case let f? in p.fists { put(small(f.x)); put(small(f.y)) }
            let recent = p.recent.suffix(16)
            put(UInt8(recent.count))
            for r in recent { put(r.note); put(r.result.rawValue) }
        }
        return d
    }

    /// Nil for anything malformed: packets come from the network and are not trusted.
    public init?(_ data: Data) {
        var bytes = data[...]
        func get<T: FixedWidthInteger>(_: T.Type) -> T? {
            let n = MemoryLayout<T>.size
            guard bytes.count >= n else { return nil }
            var v: T = 0
            withUnsafeMutableBytes(of: &v) { $0.copyBytes(from: bytes.prefix(n)) }
            bytes = bytes.dropFirst(n)
            return T(littleEndian: v)
        }
        func real() -> Double? {
            guard let v = get(UInt64.self).map(Double.init(bitPattern:)), v.isFinite else { return nil }
            return v
        }
        guard get(UInt8.self) == Self.version, let phase = get(UInt8.self).flatMap(Phase.init),
              let difficulty = get(UInt8.self).flatMap(Difficulty.init), let count = get(UInt8.self), count <= 4,
              let seed = get(UInt32.self), let sent = real(), let captured = real(), let song = real(),
              let radius = get(Int16.self), let early = get(Int16.self), let late = get(Int16.self), radius > 0, early >= 0, late >= 0 else { return nil }
        self.init()
        self.phase = phase; self.difficulty = difficulty; self.seed = seed
        sentAt = sent; capturedAt = captured; songTime = song
        hitRadius = Double(radius) / 4000; self.early = Double(early) / 4000; self.late = Double(late) / 4000
        for _ in 0..<count {
            var p = Player()
            guard let id = get(UInt8.self), let visible = get(UInt8.self), let stars = get(UInt8.self), let ready = get(UInt8.self),
                  let score = get(UInt32.self), let combo = get(UInt16.self), let best = get(UInt16.self),
                  let mask = get(UInt16.self) else { return nil }
            p.id = id; p.isVisible = visible == 1; p.stars = Int(min(stars, 5)); p.ready = Double(ready) / 255
            p.score = Int(score); p.combo = Int(combo); p.bestCombo = Int(best)
            for i in 0..<Joint.count where mask & (1 << UInt16(i)) != 0 {
                guard let x = get(Int16.self), let y = get(Int16.self) else { return nil }
                p.joints[i] = Vec(Double(x) / 4000, Double(y) / 4000)
            }
            guard let shoulder = get(Int16.self), let arm = get(Int16.self), let hands = get(UInt8.self) else { return nil }
            p.reach = Reach(shoulder: Double(shoulder) / 4000, arm: Double(arm) / 4000)
            for i in 0..<2 where hands & (1 << UInt8(i)) != 0 {
                guard let x = get(Int16.self), let y = get(Int16.self) else { return nil }
                p.fists[i] = Vec(Double(x) / 4000, Double(y) / 4000)
            }
            guard let n = get(UInt8.self), n <= 16 else { return nil }
            for _ in 0..<n {
                guard let note = get(UInt16.self), let r = get(UInt8.self).flatMap(Judgement.init) else { return nil }
                p.recent.append(Judged(note: note, result: r))
            }
            players.append(p)
        }
    }
}
