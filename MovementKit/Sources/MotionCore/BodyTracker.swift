import Foundation
import simd

/// Turns unordered per-frame detections into steady players.
///
/// Steps per frame: match bodies to players, undo left/right limb flips, throw out impossible
/// joints, smooth, and carry joints through short dropouts.
public final class BodyTracker {
    public struct Config: Sendable {
        public var maxPlayers = 2
        public var minConfidence = 0.15
        /// How long a joint is carried without a detection.
        public var coastTime = 0.15
        /// How long an unlocked player is kept after leaving the frame.
        public var forgetAfter = 1.5
        /// Faster than any real hand, in torsos per second.
        public var maxJointSpeed = 32.0
        public var arms = Smoothing(minCutoff: 2, beta: 10, velocityCutoff: 14, restSpeed: 1.2)
        public var body = Smoothing(minCutoff: 1.8, beta: 5)
        public init() {}
    }

    private struct Player {
        let id: Int
        var filters: [Joint: JointFilter] = [:]
        var rejected: [Joint: Int] = [:]
        var swapStreak: [Int] = [0, 0]
        var center: Vec
        var centerVelocity = Vec.zero
        var torso: Double
        var signature: SIMD3<Double>?
        var firstSeen: Double
        var lastSeen: Double
    }

    public var config: Config
    /// While locked, nobody new can join and missing players keep their slot.
    public private(set) var isLocked = false
    private var players: [Player] = []
    private var lastTime = -Double.infinity

    public init(config: Config = Config()) { self.config = config }

    public func lock() { isLocked = true }
    public func reset() { players = []; isLocked = false; lastTime = -.infinity }

    public func update(_ detections: [RawPose], time: Double) -> [PlayerPose] {
        guard time > lastTime else { return snapshot(time: lastTime) }
        lastTime = time

        let bodies = detections.compactMap { Body($0, minConfidence: config.minConfidence) }
        let matches = assign(bodies, time: time)
        var used = Set<Int>()
        for i in players.indices {
            if let b = matches[i] {
                used.insert(b)
                update(&players[i], with: bodies[b], time: time)
            } else {
                coast(&players[i], time: time)
            }
        }
        learnSignatures(bodies, matches: matches)

        if !isLocked {
            players.removeAll { time - $0.lastSeen > config.forgetAfter }
            let newcomers = bodies.indices.filter { !used.contains($0) }.sorted { bodies[$0].torso > bodies[$1].torso }
                .prefix(max(1, config.maxPlayers - players.count)).sorted { bodies[$0].center.x < bodies[$1].center.x } // Arriving together, player 1 is the one on the left.
            for b in newcomers where players.count < config.maxPlayers {
                let body = bodies[b]
                // The detector sometimes reports one person twice.
                if players.contains(where: { simd_distance($0.center, body.center) < 0.5 * $0.torso }) { continue }
                // Ignore people far behind the players.
                if let biggest = players.map(\.torso).max(), body.torso < 0.45 * biggest { continue }
                let id = (0...).first { n in !players.contains { $0.id == n } }!
                var p = Player(id: id, center: body.center, torso: body.torso, signature: body.pose.signature,
                               firstSeen: time, lastSeen: time)
                update(&p, with: body, time: time)
                players.append(p)
            }
        }
        return snapshot(time: time)
    }

    // MARK: Matching

    private struct Body {
        var pose: RawPose
        var center: Vec
        var torso: Double

        init?(_ pose: RawPose, minConfidence: Double) {
            func at(_ j: Joint) -> Vec? {
                guard let s = pose.joints[j], s.confidence >= minConfidence else { return nil }
                return s.position
            }
            let top = midpoint(at(.leftShoulder), at(.rightShoulder)) ?? at(.neck)
            let bottom = midpoint(at(.leftHip), at(.rightHip)) ?? at(.root)
            guard let top, let bottom else { return nil }
            let length = simd_distance(top, bottom)
            guard length > 0.04 else { return nil }
            self.pose = pose
            center = (top + bottom) / 2
            torso = length
        }
    }

    private func assign(_ bodies: [Body], time: Double) -> [Int: Int] {
        guard !players.isEmpty, !bodies.isEmpty else { return [:] }
        let costs = players.map { p in bodies.map { cost(p, $0, time: time) } }
        // Few players and few bodies, so trying every pairing is cheap and never gets stuck like a greedy match.
        var best: (score: Double, map: [Int: Int]) = (.infinity, [:])
        let missCost = 6.0
        func search(_ i: Int, _ used: Set<Int>, _ score: Double, _ map: [Int: Int]) {
            if score >= best.score { return }
            if i == players.count { best = (score, map); return }
            for b in bodies.indices where !used.contains(b) {
                guard let c = costs[i][b] else { continue }
                var next = map; next[i] = b
                search(i + 1, used.union([b]), score + min(c, missCost - 0.01), next)
            }
            search(i + 1, used, score + missCost, map)
        }
        search(0, [], 0, [:])
        return best.map
    }

    /// Nil means "cannot be this player".
    private func cost(_ p: Player, _ b: Body, time: Double) -> Double? {
        let missing = time - p.lastSeen
        let expected = p.center + p.centerVelocity * min(missing, 0.25)
        let distance = simd_distance(expected, b.center) / p.torso
        let sizeChange = abs(log(b.torso / p.torso))
        var colour: Double?
        if let a = p.signature, let c = b.pose.signature {
            let d = a - c
            colour = sqrt(0.15 * d.x * d.x + d.y * d.y + d.z * d.z)
        }
        // The longer someone is gone, the further away they may come back.
        guard distance < 0.9 + 5 * missing else { return nil }
        if missing > 0.5 {
            if let colour, colour > 0.12 { return nil }
            if sizeChange > 0.7 { return nil }
        }
        return distance + 0.8 * sizeChange + 14 * (colour ?? 0)
    }

    /// Learn shirt colour only while players are clearly apart, so nobody learns the other's shirt.
    private func learnSignatures(_ bodies: [Body], matches: [Int: Int]) {
        for (i, b) in matches {
            guard let s = bodies[b].pose.signature else { continue }
            let clear = bodies.indices.allSatisfy {
                $0 == b || simd_distance(bodies[$0].center, bodies[b].center) > 1.3 * bodies[b].torso
            }
            guard clear else { continue }
            players[i].signature = players[i].signature.map { $0 + (s - $0) * 0.03 } ?? s
        }
    }

    // MARK: Per-player update

    private func update(_ p: inout Player, with body: Body, time: Double) {
        let gap = time - p.lastSeen
        if gap > 0.4 {
            // Back after a real absence: old motion is meaningless.
            p.filters = [:]; p.rejected = [:]; p.centerVelocity = .zero
        } else if gap > 0 {
            let v = (body.center - p.center) / gap
            p.centerVelocity += (v - p.centerVelocity) * min(1, gap * 20)
        }
        p.center = body.center
        // Bending forward shortens the torso on camera, so shrink slowly and grow quickly.
        let rate = body.torso > p.torso ? 3.0 : 0.6
        p.torso += (body.torso - p.torso) * min(1, max(gap, 0) * rate)
        p.lastSeen = time

        var joints = body.pose.joints
        fixFlip(&p, &joints, limb: 0, [(.leftElbow, .rightElbow), (.leftWrist, .rightWrist)], time: time)
        fixFlip(&p, &joints, limb: 1, [(.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle)], time: time)
        dropImpossibleBones(&joints, torso: p.torso)

        for joint in Joint.allCases {
            if let s = joints[joint], s.confidence >= config.minConfidence, accept(s, joint, &p, time: time) {
                if p.filters[joint] != nil {
                    p.filters[joint]!.update(s, time: time, torso: p.torso, tuning: tuning(joint))
                } else {
                    p.filters[joint] = JointFilter(s, time: time)
                }
            } else {
                coast(&p, joint, time: time)
            }
        }
    }

    private func tuning(_ joint: Joint) -> Smoothing {
        switch joint {
        case .leftWrist, .rightWrist, .leftElbow, .rightElbow: config.arms
        default: config.body
        }
    }

    /// The detector can trade left and right limbs for a few frames. Undo it when the traded version
    /// clearly continues the motion, but give in if the detector insists.
    private func fixFlip(_ p: inout Player, _ joints: inout JointMap<JointSample>, limb: Int,
                         _ pairs: [(Joint, Joint)], time: Double) {
        var keep = 0.0, swap = 0.0
        for (l, r) in pairs {
            guard let a = joints[l], let b = joints[r],
                  let pa = p.filters[l]?.predicted(at: time), let pb = p.filters[r]?.predicted(at: time) else { continue }
            keep += simd_distance(a.position, pa) + simd_distance(b.position, pb)
            swap += simd_distance(a.position, pb) + simd_distance(b.position, pa)
        }
        guard keep > 0.7 * p.torso, swap < 0.45 * keep else { p.swapStreak[limb] = 0; return }
        p.swapStreak[limb] += 1
        if p.swapStreak[limb] > 20 {
            p.swapStreak[limb] = 0
            for (l, r) in pairs { p.filters[l] = nil; p.filters[r] = nil }
            return
        }
        for (l, r) in pairs { (joints[l], joints[r]) = (joints[r], joints[l]) }
    }

    /// Limbs can look short on camera but never much longer than they are.
    private func dropImpossibleBones(_ joints: inout JointMap<JointSample>, torso: Double) {
        let limits: [(Joint, Joint, Double)] = [
            (.leftShoulder, .leftElbow, 1.15), (.rightShoulder, .rightElbow, 1.15),
            (.leftElbow, .leftWrist, 1.15), (.rightElbow, .rightWrist, 1.15),
            (.leftHip, .leftKnee, 1.5), (.rightHip, .rightKnee, 1.5),
            (.leftKnee, .leftAnkle, 1.5), (.rightKnee, .rightAnkle, 1.5),
        ]
        for (parent, child, limit) in limits {
            guard let a = joints[parent], let b = joints[child] else { continue }
            if simd_distance(a.position, b.position) > limit * torso { joints[child] = nil }
        }
    }

    private func accept(_ s: JointSample, _ joint: Joint, _ p: inout Player, time: Double) -> Bool {
        guard let f = p.filters[joint] else { return true }
        let dt = max(time - f.lastSeen, 1e-3)
        let jump = simd_distance(s.position, f.predicted(at: time)) / p.torso
        if jump > config.maxJointSpeed * dt + 0.15 {
            let count = (p.rejected[joint] ?? 0) + 1
            p.rejected[joint] = count
            if count <= 2 { return false }
            p.filters[joint] = nil // It keeps saying so: believe it and start fresh.
        }
        p.rejected[joint] = 0
        return true
    }

    private func coast(_ p: inout Player, time: Double) {
        for joint in Joint.allCases { coast(&p, joint, time: time) }
    }

    private func coast(_ p: inout Player, _ joint: Joint, time: Double) {
        guard let f = p.filters[joint] else { return }
        if time - f.lastSeen > config.coastTime { p.filters[joint] = nil } else { p.filters[joint]!.coast(to: time) }
    }

    private func snapshot(time: Double) -> [PlayerPose] {
        players.sorted { $0.id < $1.id }.map { p in
            var joints = JointMap<TrackedJoint>()
            for (joint, f) in p.filters {
                joints[joint] = TrackedJoint(position: f.position, velocity: f.velocity, confidence: f.confidence,
                                             isInferred: f.lastSeen < time)
            }
            return PlayerPose(id: p.id, time: time, joints: joints, torso: p.torso,
                              isVisible: time - p.lastSeen <= config.coastTime)
        }
    }
}
