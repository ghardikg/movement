import Foundation
import simd

/// A simple puppet with exact joint positions. Drives tests, the tracking benchmark and the demo player.
public struct SyntheticBody: Sendable {
    /// Standing shoulder centre in mirror space.
    public var home: Vec
    public var torso: Double
    /// Hand targets relative to the standing shoulder centre, in torsos, y up.
    public var hands: [Side: Vec] = [.left: Vec(-0.62, -1.2), .right: Vec(0.62, -1.2)]
    public var jump = 0.0
    public var squat = 0.0
    public var shift = 0.0
    /// Elbows held down by the ribs instead of out to the sides, one value from 0 to 1.
    public var tuck = 0.0
    /// Arm length compared with a typical person.
    public var arm = 1.0

    public init(home: Vec, torso: Double) { self.home = home; self.torso = torso }

    public func joints() -> JointMap<Vec> {
        var out = JointMap<Vec>()
        func put(_ j: Joint, _ x: Double, _ y: Double) { out[j] = home + Vec(x, -y) * torso }
        let up = jump - squat
        put(.nose, shift, up + 0.42)
        put(.neck, shift, up + 0.05)
        let hipShift = shift * 0.6
        put(.root, hipShift, up - 1)
        // Facing the TV in mirror view, the player's left is on the left.
        for side in Side.allCases {
            let s = side == .left ? -1.0 : 1.0
            let left = side == .left
            let shoulder = Vec(shift + s * 0.36, up)
            put(side.shoulder, shoulder.x, shoulder.y)
            let hip = Vec(hipShift + s * 0.2, up - 1)
            put(left ? .leftHip : .rightHip, hip.x, hip.y)
            let ankle = Vec(hipShift * 0.5 + s * 0.27, jump - 2.65)
            put(left ? .leftAnkle : .rightAnkle, ankle.x, ankle.y)
            let knee = (hip + ankle) / 2 + Vec(s * (0.04 + squat * 0.35), 0)
            put(left ? .leftKnee : .rightKnee, knee.x, knee.y)

            // Two-bone arm reaching for the target; the target is the fist, 1.25 forearms from the elbow.
            let upper = 0.6 * arm, fore = 0.55 * 1.25 * arm
            var d = (hands[side] ?? .zero) - shoulder
            let reach = min(max(simd_length(d), 0.15), upper + fore - 0.01)
            d = simd_length(d) < 1e-6 ? Vec(0, -1) : simd_normalize(d)
            let along = (upper * upper - fore * fore + reach * reach) / (2 * reach)
            let out2 = sqrt(max(upper * upper - along * along, 0))
            var normal = Vec(-d.y, d.x)
            if normal.x * s < 0 { normal = -normal }
            if tuck > 0 {
                let down = normal.y > 0 ? -normal : normal
                let mixed = normal * (1 - tuck) + down * tuck
                normal = simd_length(mixed) > 0.1 ? simd_normalize(mixed) : down
            }
            let elbow = shoulder + d * along + normal * out2
            let fist = shoulder + d * reach
            let wrist = elbow + (fist - elbow) / 1.25
            put(side.elbow, elbow.x, elbow.y)
            put(side.wrist, wrist.x, wrist.y)
        }
        return out
    }

    public func rawPose<R: RandomNumberGenerator>(noise: Double = 0, using rng: inout R) -> RawPose {
        var pose = RawPose()
        let truth = joints()
        for j in Joint.allCases {
            guard let p = truth[j] else { continue }
            let n = Vec(gaussian(&rng), gaussian(&rng)) * noise * torso
            pose.joints[j] = JointSample(p + n, confidence: 0.8)
        }
        return pose
    }
}

public func gaussian<R: RandomNumberGenerator>(_ rng: inout R) -> Double {
    let u = Double.random(in: 1e-9..<1, using: &rng), v = Double.random(in: 0..<1, using: &rng)
    return sqrt(-2 * log(u)) * cos(2 * .pi * v)
}

/// Repeatable randomness.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
