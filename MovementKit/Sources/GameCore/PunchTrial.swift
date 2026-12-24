import Foundation
import MotionCore
import simd

/// Simulated punches with a known truth, for comparing hit rules. The detector's faults are modelled on what cameras do to
/// fast arms: blur lowers confidence and loses the wrist around the fastest part. It is a model, not real footage.
public struct PunchTrial: Sendable {
    public var framesPerSecond = 30.0
    public var noise = 0.02
    /// Chance that a punch loses the wrist for 2 to 4 frames near the fastest part.
    public var blurLoss = 0.3
    /// Confidence of the wrist while it moves fast.
    public var fastConfidence = 0.35
    /// Spread of the player's timing and aim.
    public var timing = 0.06
    public var aim = 0.12
    /// Seconds a punch takes to get there.
    public var swing = 0.2
    /// The fist stops this far before the orb, in torsos.
    public var short = 0.0
    /// 0 to 1: how likely the player goes for each orb.
    public var effort = 1.0
    /// Hands sway by this much all the time, in torsos.
    public var sway = 0.03
    public var torso = 0.18
    public var arm = 1.0
    public init() {}
    public func with(_ change: (inout PunchTrial) -> Void) -> PunchTrial { var t = self; change(&t); return t }

    /// `touched`: the real fist visibly touched the orb in time. `counted`: the game gave points.
    public struct Outcome: Sendable {
        public var touched = 0, touchedAndCounted = 0, untouched = 0, untouchedButCounted = 0
        public var share: Double { Double(touchedAndCounted) / Double(max(1, touched)) }
        public var falseShare: Double { Double(untouchedButCounted) / Double(max(1, untouched)) }
    }

    /// The drawn orb and fist touch at this distance.
    static let visibleTouch = 0.47

    public func run(_ rules: HitRules, seeds: Range<UInt64> = 1..<6, difficulty: Difficulty = .normal) -> Outcome {
        var out = Outcome()
        for seed in seeds {
            var plan = SeededRandom(seed &* 77), sensor = SeededRandom(seed &* 131)
            let reach = Reach(shoulder: 0.36, arm: 1.15 * arm)
            let chart = Chart(seed: UInt32(seed), difficulty: difficulty, length: 75, reach: reach)
            struct Punch { var at: Double; var target: Vec; var index: Int; var loss: ClosedRange<Double>? }
            var punches: [Side: [Punch]] = [.left: [], .right: []]
            for (i, n) in chart.notes.enumerated() {
                guard case let .orb(side, at) = n.kind else { continue }
                let goes = Double.random(in: 0...1, using: &plan) < effort, late = gaussian(&plan) * timing
                let off = Vec(gaussian(&plan), gaussian(&plan)) * aim, blurred = Double.random(in: 0...1, using: &plan) < blurLoss
                let middle = n.time + late - Double.random(in: 0.03...0.1, using: &plan), long = Double.random(in: 2...4, using: &plan) / 30
                guard goes else { continue }
                let guardSpot = Self.rest(side), out = simd_normalize(at - guardSpot)
                punches[side]!.append(Punch(at: n.time + late, target: at + off - out * short, index: i, loss: blurred ? (middle - long / 2)...(middle + long / 2) : nil))
            }
            func hand(_ side: Side, _ t: Double) -> Vec {
                let list = punches[side]!, k = list.lastIndex { $0.at - swing <= t }
                let rest = Self.rest(side) + Vec(sin(t * 2.1 + Double(side.rawValue)), cos(t * 1.7)) * sway
                guard let k else { return rest }
                let p = list[k]
                // Out fast, a very short stop, back a little slower.
                let from = k > 0 && list[k - 1].at + 0.3 > p.at - swing ? list[k - 1].target + (rest - list[k - 1].target) * Self.ease((p.at - swing - list[k - 1].at) / 0.3) : rest
                return t < p.at ? from + (p.target - from) * Self.ease((t - p.at + swing) / swing) : p.target + (rest - p.target) * Self.ease((t - p.at - 0.02) / 0.28)
            }
            // The truth, looked at 240 times a second.
            var truth = Set<Int>(), last: [Side: Vec] = [:]
            for step in 0..<Int(75 * 240) {
                let t = Double(step) / 240
                for side in Side.allCases {
                    let h = hand(side, t), speed = last[side].map { simd_distance($0, h) * 240 } ?? 0
                    last[side] = h
                    for p in punches[side]! where abs(t - chart.notes[p.index].time) < 0.26 && abs(t - p.at) < 0.12 && !truth.contains(p.index) {
                        if case let .orb(_, at) = chart.notes[p.index].kind, simd_distance(h, at) < Self.visibleTouch, speed > 0.5 || abs(t - p.at) < 0.03 { truth.insert(p.index) }
                    }
                }
            }
            let tracker = BodyTracker(), moves = MoveDetector()
            var body = SyntheticBody(home: Vec(0.89, 0.36), torso: torso)
            body.arm = arm
            var t = -3.0
            let game = LumenRun(charts: [0: chart], start: 0, displayDelay: 0, rules: rules)
            while t < 75 {
                if moves.baseline != nil { body.hands = [.left: hand(.left, t), .right: hand(.right, t)] }
                var raw = body.rawPose(noise: noise, using: &sensor)
                for side in Side.allCases {
                    let speed = simd_distance(hand(side, t), hand(side, t - 0.01)) * 100
                    if speed > 2.5 { raw.joints[side.wrist]?.confidence = max(0.05, fastConfidence + gaussian(&sensor) * 0.08) }
                    if punches[side]!.contains(where: { $0.loss?.contains(t) ?? false }) { raw.joints[side.wrist] = nil }
                }
                if let pose = tracker.update([raw], time: t).first {
                    if moves.baseline == nil { _ = moves.calibrate(pose) } else { game.update(player: 0, state: moves.update(pose)) }
                }
                t += 1 / framesPerSecond
            }
            game.finish()
            for r in game.records(0) {
                if truth.contains(r.note) { out.touched += 1; if r.isHit { out.touchedAndCounted += 1 } } else { out.untouched += 1; if r.isHit { out.untouchedButCounted += 1 } }
            }
        }
        return out
    }

    private static func rest(_ s: Side) -> Vec { Vec(s == .left ? -0.35 : 0.35, -0.15) }
    private static func ease(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }
}
