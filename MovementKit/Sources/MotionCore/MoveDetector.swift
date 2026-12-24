import Foundation
import simd

/// What a player's body is doing, measured against how they stood during calibration.
public struct BodyState: Sendable {
    /// Hands relative to the player's standing shoulder centre, in torsos. x right, y up.
    public var hands: [Side: Vec] = [:]
    public var isJumping = false
    public var isDucking = false
    /// Sideways shift of the upper body from home, in torsos. Positive is TV right.
    public var shift = 0.0
    public var handsUp = false
    public var time = 0.0
    /// Hand speed relative to the body, in torsos per second.
    public var handSpeed: [Side: Double] = [:]
    /// How far each hand has travelled over the last quarter second, relative to the body.
    public var handTravel: [Side: Double] = [:]
    /// False while a hand is guessed, doubtful or only just found again. Such a hand must not score.
    public var handReliable: [Side: Bool] = [:]
    /// Everything the hit rules need about each hand.
    public var samples: [Side: HandSample] = [:]
    /// Hands that started a punch or swing on this frame.
    public var strikes: Set<Side> = []
    public init() {}

    /// A deliberate move, not a hand that waits or drifts.
    public func isStriking(_ side: Side) -> Bool {
        handReliable[side] == true && (handSpeed[side] ?? 0) > 1.6 && (handTravel[side] ?? 0) > 0.22
    }
}

/// Reads jumps, ducks and leans from a tracked player.
public final class MoveDetector {
    public struct Baseline: Sendable, Codable {
        public var shoulder: Vec
        public var hipX: Double
        public var hipY: Double
        public var ankleY: Double?
        public var torso: Double
    }

    public private(set) var baseline: Baseline?
    private var samples: [Baseline] = []
    private var stillSince: Double?
    private var lastShoulder: (Vec, Double)?
    private var state = BodyState()
    private var trails: [Side: Trail] = [:]
    private var rises: [(rise: Double, time: Double)] = []

    /// Recent path of one hand.
    private struct Trail {
        var points: [(time: Double, at: Vec)] = []
        var foundAt: Double
        var isStriking = false
        var struckAt = -1.0
        var lastSolid: Double
    }

    /// How far this player reaches. Known once calibrated, better after `measureReach`.
    public private(set) var reach = Reach.typical
    private var arms: [(shoulder: Double, arm: Double, height: Double?)] = []
    private var stretches: [Double] = []
    private var stretchedSince: Double?
    /// Where the fist sat relative to the wrist when the elbow was last seen clearly.
    private var fistOffset: [Side: (Vec, Double)] = [:]

    public init() {}
    /// Starts from a stance measured earlier, for replaying a recorded game.
    public init(baseline: Baseline, reach: Reach) { self.baseline = baseline; self.reach = reach }

    public func reset() { reach = .typical; arms = []; stretches = []; stretchedSince = nil; fistOffset = [:]; baseline = nil; samples = []; stillSince = nil; lastShoulder = nil; state = BodyState(); trails = [:]; rises = [] }

    /// Feed poses until this returns 1. Moving restarts it, so the baseline is always a clean stance.
    public func calibrate(_ pose: PlayerPose, holdFor hold: Double = 1.2) -> Double {
        guard pose.isVisible, let m = Self.measure(pose), pose.joints[.leftKnee] != nil || pose.joints[.rightKnee] != nil
        else { samples = []; stillSince = nil; return 0 }
        if let first = samples.first,
           simd_distance(first.shoulder, m.shoulder) > 0.15 * m.torso || abs(first.hipY - m.hipY) > 0.12 * m.torso {
            samples = []; stillSince = nil
        }
        if stillSince == nil { stillSince = pose.time }
        if samples.isEmpty { arms = [] }
        samples.append(m)
        measureArms(pose)
        let progress = (pose.time - stillSince!) / hold
        guard progress >= 1 else { return max(progress, 0) }
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let ankles = samples.compactMap(\.ankleY)
        baseline = Baseline(shoulder: Vec(median(samples.map(\.shoulder.x)), median(samples.map(\.shoulder.y))),
                            hipX: median(samples.map(\.hipX)), hipY: median(samples.map(\.hipY)),
                            ankleY: ankles.count > samples.count / 2 ? median(ankles) : nil,
                            torso: median(samples.map(\.torso)))
        if !arms.isEmpty {
            let heights = arms.compactMap(\.height)
            // Arms hang in the picture plane here, so upper arm plus forearm is the real length unless they are bent.
            // The longest quarter is used, because a bent or turned arm only ever looks shorter.
            let long = arms.map(\.arm).sorted()[arms.count * 3 / 4]
            reach = Reach(shoulder: median(arms.map(\.shoulder)), arm: long * Reach.comfort, height: heights.isEmpty ? nil : median(heights))
        }
        return 1
    }

    private func measureArms(_ pose: PlayerPose) {
        guard let l = pose.position(.leftShoulder), let r = pose.position(.rightShoulder), pose.torso > 0 else { return }
        let lengths = Side.allCases.compactMap { s -> Double? in
            guard let a = pose.position(s.shoulder), let b = pose.position(s.elbow), let c = pose.position(s.wrist) else { return nil }
            return simd_distance(a, b) + simd_distance(b, c) * (1 + PlayerPose.fistBeyondWrist)
        }
        guard let arm = lengths.max() else { return }
        let ankle = [pose.position(.leftAnkle)?.y, pose.position(.rightAnkle)?.y].compactMap { $0 }.max()
        let height = pose.position(.nose).flatMap { n in ankle.map { ($0 - n.y) / pose.torso } }
        arms.append((simd_distance(l, r) / 2 / pose.torso, arm / pose.torso, height))
    }

    /// Feed poses while the player holds both arms out to the sides. True once that has been seen for half a second.
    /// Real stretched arms beat adding up bones, which come out short when the arms were bent.
    public func measureReach(_ pose: PlayerPose) -> Bool {
        guard let base = baseline, pose.isVisible else { stretchedSince = nil; return false }
        var spans: [Double] = []
        for side in Side.allCases {
            guard let j = pose.joints[side.wrist], !j.isInferred, let s = pose.position(side.shoulder), let h = pose.hand(side) else { break }
            let d = h - s, out = side == .left ? -d.x : d.x
            guard out > 0.7 * reach.arm * base.torso, abs(d.y) < 0.6 * out else { break }
            spans.append(simd_length(d) / base.torso)
        }
        guard spans.count == 2 else { stretchedSince = nil; stretches = []; return false }
        if stretchedSince == nil { stretchedSince = pose.time }
        stretches.append(spans.reduce(0, +) / 2)
        guard pose.time - stretchedSince! >= 0.5 else { return false }
        let long = stretches.sorted()[stretches.count * 3 / 4]
        reach = Reach(shoulder: reach.shoulder, arm: long * Reach.comfort, height: reach.height)
        return true
    }

    public func update(_ pose: PlayerPose) -> BodyState {
        guard var base = baseline, pose.isVisible, let m = Self.measure(pose) else {
            state.hands = [:]; state.handSpeed = [:]; state.handTravel = [:]; state.handReliable = [:]; state.strikes = []; state.samples = [:]; fistOffset = [:]
            trails = [:]; rises = []
            state.isJumping = false; state.isDucking = false; state.handsUp = false
            state.time = pose.time
            return state
        }
        let t = base.torso
        let shoulderRise = (base.shoulder.y - m.shoulder.y) / t
        let hipRise = (base.hipY - m.hipY) / t
        var ankleRise: Double?
        if let a = m.ankleY, let b = base.ankleY { ankleRise = (b - a) / t }

        // A jump lifts everything. Raising the arms only lifts the shoulders; stepping only lifts one foot.
        let rise = min(shoulderRise, hipRise)
        let grounded = ankleRise.map { $0 < 0.06 } ?? false
        // A jump also starts quickly. Slow lifts are stretching, tiptoes or the camera being moved.
        rises.append((rise, pose.time))
        rises.removeAll { $0.time < pose.time - 0.2 }
        let climb = rise - (rises.map(\.rise).min() ?? rise)
        state.isJumping = state.isJumping ? rise > 0.12 && !grounded : rise > 0.2 && climb > 0.1 && !grounded
        state.isDucking = -shoulderRise > (state.isDucking ? 0.25 : 0.38)
        state.shift = (m.shoulder.x - base.shoulder.x) / t

        state.hands = [:]
        state.samples = [:]
        for side in Side.allCases {
            guard let wrist = pose.joints[side.wrist] else { fistOffset[side] = nil; continue }
            let fist = self.fist(side, wrist, pose)
            func home(_ v: Vec) -> Vec { Vec((v.x - base.shoulder.x) / t, (base.shoulder.y - v.y) / t) }
            state.hands[side] = home(fist)
            state.samples[side] = HandSample(wrist: home(wrist.position), fist: home(fist),
                                             fromBody: Vec((wrist.position.x - m.shoulder.x) / t, (m.shoulder.y - wrist.position.y) / t),
                                             confidence: wrist.confidence, isGuess: wrist.isInferred)
        }
        updateStrikes(pose, m, torso: t)
        if let nose = pose.position(.nose), let l = pose.position(.leftWrist), let r = pose.position(.rightWrist) {
            state.handsUp = l.y < nose.y && r.y < nose.y
        } else {
            state.handsUp = false
        }

        // Drift the baseline slowly while standing, so shuffling toward the TV doesn't read as a jump.
        if let (last, lastTime) = lastShoulder, pose.time > lastTime {
            let dt = min(pose.time - lastTime, 0.1)
            let speed = simd_distance(last, m.shoulder) / (dt * t)
            let upright = abs(shoulderRise - hipRise) < 0.12 && abs(shoulderRise) < 0.16
            if speed < 0.4, upright, !state.isJumping, !state.isDucking {
                let k = dt / 2.0
                // Sideways follows the hips, slowly: a lean leaves them mostly in place, a step takes them along.
                // Without this, one step after calibrating leaves every target off to one side for the whole song.
                let step = (m.hipX - base.hipX) * dt / 4
                base.shoulder.x += step; base.hipX += step
                base.shoulder.y += (m.shoulder.y - base.shoulder.y) * k
                base.hipY += (m.hipY - base.hipY) * k
                base.torso += (m.torso - base.torso) * k
                if let a = m.ankleY, let b = base.ankleY { base.ankleY = b + (a - b) * k }
                baseline = base
            }
        }
        lastShoulder = (m.shoulder, pose.time)
        state.time = pose.time
        return state
    }

    /// The fist, a little past the wrist along the forearm. When the elbow is not clearly seen, the fist keeps its last
    /// good offset instead of jumping about.
    private func fist(_ side: Side, _ wrist: TrackedJoint, _ pose: PlayerPose) -> Vec {
        if let e = pose.joints[side.elbow], !e.isInferred, e.confidence >= 0.2 {
            let d = (wrist.position - e.position) * PlayerPose.fistBeyondWrist
            if !wrist.isInferred { fistOffset[side] = (d, pose.time) }
            return wrist.position + d
        }
        if let (d, at) = fistOffset[side], pose.time - at < 0.4 { return wrist.position + d }
        return pose.hand(side) ?? wrist.position
    }

    private func updateStrikes(_ pose: PlayerPose, _ m: Baseline, torso: Double) {
        state.strikes = []
        for side in Side.allCases {
            guard let wrist = pose.joints[side.wrist] else {
                trails[side] = nil
                state.handSpeed[side] = nil; state.handTravel[side] = nil; state.handReliable[side] = nil
                continue
            }
            // Measured from the shoulders, so leaning or walking does not look like a punch. The wrist and not the
            // fist, because the fist is worked out from the elbow and would jump whenever the elbow is misread.
            let at = Vec((wrist.position.x - m.shoulder.x) / torso, (m.shoulder.y - wrist.position.y) / torso)
            var trail = trails[side] ?? Trail(foundAt: pose.time, lastSolid: pose.time)
            trail.points.append((pose.time, at))
            trail.points.removeAll { $0.time < pose.time - 0.25 }
            if !wrist.isInferred, wrist.confidence >= 0.25 { trail.lastSolid = pose.time }
            // Speed over about 50 ms: long enough to ignore wobble, short enough for a jab.
            let from = trail.points.last { $0.time <= pose.time - 0.045 } ?? trail.points[0]
            let speed = pose.time > from.time ? simd_distance(at, from.at) / (pose.time - from.time) : 0
            let travel = trail.points.map { simd_distance($0.at, at) }.max() ?? 0
            // One blurred frame in the middle of a fast swing is normal. Longer than that is a guess.
            let reliable = pose.time - trail.foundAt > 0.08 && pose.time - trail.lastSolid < 0.05
            state.handSpeed[side] = speed; state.handTravel[side] = travel; state.handReliable[side] = reliable
            if trail.isStriking {
                if speed < 1.5 { trail.isStriking = false }
            } else if reliable, speed > 3.2, travel > 0.35, pose.time - trail.struckAt > 0.25 {
                trail.isStriking = true
                trail.struckAt = pose.time
                state.strikes.insert(side)
            }
            trails[side] = trail
        }
    }

    private static func measure(_ pose: PlayerPose) -> Baseline? {
        guard let shoulder = midpoint(pose.position(.leftShoulder), pose.position(.rightShoulder)),
              let hip = midpoint(pose.position(.leftHip), pose.position(.rightHip)) ?? pose.position(.root)
        else { return nil }
        // The lower ankle: one raised foot is not a jump.
        let ankles = [pose.position(.leftAnkle)?.y, pose.position(.rightAnkle)?.y].compactMap { $0 }
        return Baseline(shoulder: shoulder, hipX: hip.x, hipY: hip.y, ankleY: ankles.count == 2 ? ankles.max() : nil, torso: pose.torso)
    }
}
