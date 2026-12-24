import Arena
import Foundation
import MotionCore
import simd

/// A puppet that plays Overdrive: it sees each obstacle coming, picks a way past and moves like a person. For the demo and for tests.
public struct Dodger: Sendable {
    public struct Skill: Sendable {
        /// Seconds from an obstacle being next until the puppet starts to move.
        public var reaction = 0.25
        /// Share of obstacles it deliberately runs into.
        public var blunders = 0.0
        /// Speed compared with an unhurried person.
        public var pace = 1.0
        /// How far off its stances are, in torsos.
        public var sloppiness = 0.0
        public init(reaction: Double = 0.25, blunders: Double = 0, pace: Double = 1, sloppiness: Double = 0) { self.reaction = reaction; self.blunders = blunders; self.pace = pace; self.sloppiness = sloppiness }
    }

    let skill: Skill
    private var rng: SeededRandom
    private var target = Stance(), plannedFor = -1, since = 0.0
    /// Where the body is now: step, lean, squat, lift and both hands.
    private var step = 0.0, lean = 0.0, squat = 0.0, lift = 0.0, tuck = 0.0
    private var hands = Stance.hands(.down)
    private var last = 0.0
    private var offset = Vec.zero
    /// Obstacles it chose to run into.
    public private(set) var blundered: Set<Int> = []

    public init(skill: Skill = Skill(), seed: UInt64 = 1) { self.skill = skill; rng = SeededRandom(seed) }

    public mutating func body(_ run: OverdriveRun, player: Int, now: Double) -> SyntheticBody {
        let t = run.time(at: now), dt = min(max(t - last, 0), 0.1)
        last = t
        let next = run.obstacles.first { $0.end > t && run.outcome(player, $0.id) == nil }
        if let o = next, o.id != plannedFor {
            plannedFor = o.id; since = t
            let here = Stance(step: step, lean: lean, squat: squat, arms: target.arms)
            // The roomiest way past that is not far away.
            func cost(_ s: Stance) -> Double { here.time(to: s) + 0.25 * (abs(s.step) + abs(s.lean) + s.squat) + (s.arms == .wide ? 0.3 : 0) }
            let ways = run.ways(past: o)
            let fail = Double.random(in: 0..<1, using: &rng) < skill.blunders
            if fail {
                blundered.insert(o.id)
                let all = Stance.all(range: 0.8, jumps: false)
                target = all.filter { !o.misses($0.body(), margin: -0.2) }.min { cost($0) < cost($1) } ?? Stance()
            } else { target = ways.min { cost($0) < cost($1) } ?? Stance() }
            offset = Vec(gaussian(&rng), gaussian(&rng)) * skill.sloppiness
        }
        if next == nil { target = Stance() }
        if t - since >= skill.reaction || next == nil {
            func go(_ v: inout Double, _ to: Double, _ speed: Double) { let d = to - v; v += min(max(d * min(1, dt * 14), -speed * skill.pace * dt), speed * skill.pace * dt) }
            go(&step, target.step + offset.x, 2.3); go(&lean, target.lean, 2.8); go(&squat, max(0, target.squat + (target.squat > 0 ? offset.y : 0)), 2.6)
            go(&tuck, target.arms == .tucked ? 1 : 0, 4)
            for s in Side.allCases {
                let d = Stance.hands(target.arms)[s]! - hands[s]!
                let far = simd_length(d), most = 6.5 * skill.pace * dt
                hands[s]! += d * min(1, far < 1e-6 ? 0 : min(most / far, dt * 14))
            }
        }
        // In the air just as the bar passes.
        lift = 0
        if target.isJumping, let o = next { lift = 0.55 * max(0, 1 - pow((t - (o.arrival + o.end) / 2) / 0.3, 2)) }
        let space = run.spaces[player] ?? PlayerSpace(home: Vec(0.89, 0.3), torso: 0.2)
        var s = Stance(step: step, lean: lean, squat: squat); s.arms = tuck > 0.5 ? .tucked : .down
        var b = s.puppet(home: space.home, torso: space.torso, hands: hands, lift: lift)
        b.tuck = tuck
        return b
    }
}
