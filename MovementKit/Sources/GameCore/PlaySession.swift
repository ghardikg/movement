import Foundation
import MotionCore

/// One played song as joint positions, never pictures. Enough to judge it again under other rules.
public struct PlaySession: Codable, Sendable {
    public struct Player: Codable, Sendable {
        public var id: Int
        public var baseline: MoveDetector.Baseline
        public var reach: Reach
        public init(id: Int, baseline: MoveDetector.Baseline, reach: Reach) { self.id = id; self.baseline = baseline; self.reach = reach }
    }
    struct Body: Codable, Sendable {
        var id: Int
        var torso: Double
        var visible: Bool
        /// x, y, confidence, guessed (1) or seen (0), for every joint in order. A missing joint has confidence -1.
        var joints: [Double]
    }
    struct Frame: Codable, Sendable {
        /// Seconds since the song started, pauses left out.
        var t: Double
        var bodies: [Body]
    }

    public var date: Date
    public var seed: UInt32
    public var difficulty: UInt8
    public var length: Double
    public var displayDelay: Double
    public var rules: HitRules
    public var detector: String
    public var camera: String
    public var players: [Player]
    var frames: [Frame] = []
    private var delaySum = 0.0

    public init(date: Date, seed: UInt32, difficulty: Difficulty, length: Double, displayDelay: Double, rules: HitRules, detector: String, camera: String, players: [Player]) {
        self.date = date; self.seed = seed; self.difficulty = difficulty.rawValue; self.length = length; self.displayDelay = displayDelay
        self.rules = rules; self.detector = detector; self.camera = camera; self.players = players
    }

    /// `delay` is how long this frame took from the camera until the game had judged it.
    public mutating func add(_ poses: [PlayerPose], songTime: Double, delay: Double) {
        func short(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        delaySum += delay
        frames.append(Frame(t: short(songTime), bodies: poses.map { p in
            Body(id: p.id, torso: short(p.torso), visible: p.isVisible, joints: Joint.allCases.flatMap { j in
                p.joints[j].map { [short($0.position.x), short($0.position.y), short(max(0, $0.confidence)), $0.isInferred ? 1 : 0] } ?? [0, 0, -1, 0]
            })
        }))
    }

    /// Average time from the camera to a judged frame. Leaves out the camera's own exposure and the TV.
    public var averageDelay: Double { frames.isEmpty ? 0 : delaySum / Double(frames.count) }
    public var framesPerSecond: Double {
        guard let a = frames.first, let b = frames.last, b.t > a.t else { return 0 }
        return Double(frames.count - 1) / (b.t - a.t)
    }

    /// Plays the recorded movement through the game again with `rules`.
    public func replay(_ rules: HitRules) -> [Int: HitReport] {
        let level = Difficulty(rawValue: difficulty) ?? .normal
        let charts = Dictionary(players.map { ($0.id, Chart(seed: seed, difficulty: level, length: length, reach: $0.reach)) }, uniquingKeysWith: { a, _ in a })
        let game = LumenRun(charts: charts, start: 0, displayDelay: displayDelay, rules: rules)
        let movers = Dictionary(players.map { ($0.id, MoveDetector(baseline: $0.baseline, reach: $0.reach)) }, uniquingKeysWith: { a, _ in a })
        for f in frames {
            for b in f.bodies {
                guard let mover = movers[b.id], b.joints.count == Joint.count * 4 else { continue }
                var joints = JointMap<TrackedJoint>()
                for (i, j) in Joint.allCases.enumerated() where b.joints[i * 4 + 2] >= 0 {
                    joints[j] = TrackedJoint(position: Vec(b.joints[i * 4], b.joints[i * 4 + 1]), velocity: .zero, confidence: b.joints[i * 4 + 2], isInferred: b.joints[i * 4 + 3] == 1)
                }
                game.update(player: b.id, state: mover.update(PlayerPose(id: b.id, time: f.t, joints: joints, torso: b.torso, isVisible: b.visible)))
            }
        }
        game.finish()
        return Dictionary(players.map { ($0.id, HitReport(game.records($0.id), score: game.scores[$0.id]?.score ?? 0)) }, uniquingKeysWith: { a, _ in a })
    }
}

/// How one player's orbs went, and why the missed ones were missed.
public struct HitReport: Sendable {
    public var records: [OrbRecord]
    public var score: Int
    public init(_ records: [OrbRecord], score: Int) { self.records = records.sorted { $0.time < $1.time }; self.score = score }

    private func count(_ r: MissReason...) -> Int { records.count { $0.reason.map(r.contains) ?? false } }
    public var total: Int { records.count }
    public var hits: Int { records.count(where: \.isHit) }
    public var misses: Int { total - hits }
    public var nearMisses: Int { count(.nearMiss) }
    public var timing: Int { count(.tooEarly, .tooLate) }
    public var trackingLosses: Int { count(.handLost, .guessed, .doubtful) }
    /// Misses that look like real hits the game refused.
    public var suspicious: Int { records.count(where: \.isSuspicious) }
    public var reasons: [(MissReason, Int)] { MissReason.allCases.map { ($0, count($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 } }
    /// Middle hit time against the beat. Far from zero usually means the TV delay is set wrong.
    public var typicalOffset: Double? {
        let o = records.filter(\.isHit).compactMap(\.offset).sorted()
        return o.count < 5 ? nil : o[o.count / 2]
    }
}

/// What the hit debug overlay draws for one player, straight from the hit rules.
public struct HitDebug: Sendable {
    public var player: Int
    public var paths: [Side: [HandPoint]]
    /// Orbs that were missed or suspicious lately, newest last.
    public var recent: [OrbRecord]

    public init(game: LumenRun, player: Int, now: Double) {
        self.player = player
        paths = Dictionary(uniqueKeysWithValues: Side.allCases.map { ($0, game.path(player, $0)) })
        recent = game.records(player).suffix(8).filter { !$0.isHit && now - $0.time < 7 }.suffix(4)
    }
}
