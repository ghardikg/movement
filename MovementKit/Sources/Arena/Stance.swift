import Foundation
import MotionCore
import simd

/// A pose a person can comfortably take, for checking that every obstacle can be avoided, and for playing puppets.
public struct Stance: Sendable, Hashable, Codable {
    public enum Arms: Int, Sendable, CaseIterable, Codable { case down, tucked, up, wide }
    /// Whole body to the side, then upper body beyond that, in torso lengths. Positive is the player's right.
    public var step = 0.0
    public var lean = 0.0
    public var squat = 0.0
    public var arms = Arms.down
    public var isJumping = false
    public init(step: Double = 0, lean: Double = 0, squat: Double = 0, arms: Arms = .down, isJumping: Bool = false) {
        self.step = step; self.lean = lean; self.squat = squat; self.arms = arms; self.isJumping = isJumping
    }

    public static func hands(_ arms: Arms) -> [Side: Vec] {
        switch arms {
        case .down: [.left: Vec(-0.45, -1.25), .right: Vec(0.45, -1.25)]
        case .tucked: [.left: Vec(-0.11, 0.04), .right: Vec(0.11, 0.04)]
        case .up: [.left: Vec(-0.4, 1.24), .right: Vec(0.4, 1.24)]
        case .wide: [.left: Vec(-1.5, 0.02), .right: Vec(1.5, 0.02)]
        }
    }

    /// The puppet in this stance. `hands` are blended by whoever animates it.
    public func puppet(home: Vec = .zero, torso: Double = 1, hands: [Side: Vec]? = nil, lift: Double? = nil) -> SyntheticBody {
        var b = SyntheticBody(home: home + Vec(step * torso, 0), torso: torso)
        b.shift = lean; b.squat = squat; b.jump = lift ?? (isJumping ? 0.5 : 0)
        b.tuck = arms == .tucked ? 1 : 0
        let up = b.jump - squat
        b.hands = (hands ?? Self.hands(arms)).mapValues { $0 + Vec(lean, up) }
        return b
    }

    /// In player space.
    public func body() -> Body {
        let b = puppet(), j = b.joints()
        var own = JointMap<Vec>()
        for k in Joint.allCases { own[k] = j[k].map { Vec($0.x, -$0.y) } }
        return Body(joints: own)
    }

    /// Seconds an unhurried person needs to change, without counting the time to notice.
    public func time(to o: Stance) -> Double {
        let feet = abs(step - o.step) / 1.5, trunk = abs(lean - o.lean) / 2, down = abs(squat - o.squat) / 1.7
        return max(feet, trunk, down, arms == o.arms ? 0 : 0.4, isJumping == o.isJumping ? 0 : 0.35)
    }

    /// Everything worth trying within `range` to each side.
    public static func all(range: Double, jumps: Bool) -> [Stance] {
        var out: [Stance] = []
        let steps = stride(from: -1.2, through: 1.21, by: 0.2).filter { abs($0) <= range + 0.01 }
        for s in steps { for lean in [-0.45, 0, 0.45] { for squat in [0, 0.4, 0.75] { for arms in Arms.allCases {
            if abs(s + lean) > range + 0.11 { continue }
            out.append(Stance(step: s, lean: lean, squat: squat, arms: arms))
        } } } }
        if jumps { for s in steps { for a in [Arms.down, .tucked, .up] { out.append(Stance(step: s, arms: a, isJumping: true)) } } }
        return out
    }
}
