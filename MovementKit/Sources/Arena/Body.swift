import Foundation
import MotionCore
import simd

public enum BodyPart: String, CaseIterable, Sendable, Codable {
    case head, neck, chest, hips
    case leftUpperArm, leftForearm, leftHand, rightUpperArm, rightForearm, rightHand
    case leftThigh, leftShin, leftFoot, rightThigh, rightShin, rightFoot

    public var name: String {
        switch self {
        case .head: "head"; case .neck: "neck"; case .chest: "chest"; case .hips: "hips"
        case .leftUpperArm: "left upper arm"; case .leftForearm: "left forearm"; case .leftHand: "left hand"
        case .rightUpperArm: "right upper arm"; case .rightForearm: "right forearm"; case .rightHand: "right hand"
        case .leftThigh: "left thigh"; case .leftShin: "left shin"; case .leftFoot: "left foot"
        case .rightThigh: "right thigh"; case .rightShin: "right shin"; case .rightFoot: "right foot"
        }
    }
    /// Losing sight of these means we no longer know where the player is.
    public var isCore: Bool { self == .head || self == .chest || self == .hips }
}

/// A tracked player as connected solid parts, in player space.
public struct Body: Sendable {
    public struct Part: Sendable {
        public var part: BodyPart
        public var shape: Shape
        /// The least certain joint it hangs on.
        public var confidence: Double
        /// False while any of its joints is a guess. A guessed part can never be hit.
        public var isSeen: Bool
    }
    public var parts: [Part] = []
    public var time = 0.0

    public init() {}

    public subscript(_ p: BodyPart) -> Part? { parts.first { $0.part == p } }

    /// Share of the head and trunk that is really seen.
    public var isTrackable: Bool { parts.count { $0.part.isCore && $0.isSeen } >= 2 }

    private struct Point { var at: Vec; var confidence: Double; var isSeen: Bool }

    public init(_ pose: PlayerPose, in space: PlayerSpace, build: Double = 1, minConfidence: Double = 0.2) {
        self.init(time: pose.time, build: build) { j in
            pose.joints[j].map { Point(at: space.own($0.position), confidence: $0.confidence, isSeen: pose.isVisible && !$0.isInferred && $0.confidence >= minConfidence) }
        }
    }

    /// A body whose joints are known exactly, for planning and tests. Positions in player space.
    public init(joints: JointMap<Vec>, time: Double = 0, build: Double = 1) {
        self.init(time: time, build: build) { j in joints[j].map { Point(at: $0, confidence: 1, isSeen: true) } }
    }

    /// `build` is how broad the player is compared with a typical person. Sizes are in torso lengths, on the slim side:
    /// clothes and loose tracking should never cost a life.
    private init(time: Double, build: Double, _ at: (Joint) -> Point?) {
        self.time = time
        func add(_ part: BodyPart, _ pts: [Point], _ r: Double, _ shape: [Vec]? = nil) {
            parts.append(Part(part: part, shape: Shape(shape ?? pts.map(\.at), radius: r * build), confidence: pts.map(\.confidence).min() ?? 0, isSeen: pts.allSatisfy(\.isSeen)))
        }
        let ls = at(.leftShoulder), rs = at(.rightShoulder), lh = at(.leftHip), rh = at(.rightHip)
        let neck = at(.neck) ?? { () -> Point? in guard let ls, let rs else { return nil }; return Point(at: (ls.at + rs.at) / 2, confidence: min(ls.confidence, rs.confidence), isSeen: ls.isSeen && rs.isSeen) }()
        if let nose = at(.nose) {
            // The nose sits a little below the middle of the head.
            let up = neck.map { n in simd_length(nose.at - n.at) > 0.05 ? simd_normalize(nose.at - n.at) : Vec(0, 1) } ?? Vec(0, 1)
            add(.head, [nose], 0.19, [nose.at + up * 0.06])
            if let neck { add(.neck, [nose, neck], 0.09) }
        }
        if let ls, let rs, let lh, let rh {
            // Drawn in from the joints, because the rounding adds the shoulders and hips back.
            let l = ls.at + (rs.at - ls.at) * 0.14, r = rs.at + (ls.at - rs.at) * 0.14
            let ml = ls.at + (lh.at - ls.at) * 0.55, mr = rs.at + (rh.at - rs.at) * 0.55
            add(.chest, [ls, rs], 0.1, [l, r, mr + (ml - mr) * 0.1, ml + (mr - ml) * 0.1])
            add(.hips, [lh, rh], 0.12, [ml + (mr - ml) * 0.1, mr + (ml - mr) * 0.1, rh.at, lh.at])
        }
        func limb(_ a: Joint, _ b: Joint, _ c: Joint, _ parts: (BodyPart, BodyPart, BodyPart), _ r: (Double, Double, Double), beyond: Double) {
            let p = at(a), q = at(b), e = at(c)
            if let p, let q { add(parts.0, [p, q], r.0) }
            if let q, let e {
                add(parts.1, [q, e], r.1)
                add(parts.2, [q, e], r.2, [e.at + (e.at - q.at) * beyond])
            }
        }
        limb(.leftShoulder, .leftElbow, .leftWrist, (.leftUpperArm, .leftForearm, .leftHand), (0.08, 0.065, 0.09), beyond: PlayerPose.fistBeyondWrist)
        limb(.rightShoulder, .rightElbow, .rightWrist, (.rightUpperArm, .rightForearm, .rightHand), (0.08, 0.065, 0.09), beyond: PlayerPose.fistBeyondWrist)
        limb(.leftHip, .leftKnee, .leftAnkle, (.leftThigh, .leftShin, .leftFoot), (0.12, 0.085, 0.09), beyond: 0.08)
        limb(.rightHip, .rightKnee, .rightAnkle, (.rightThigh, .rightShin, .rightFoot), (0.12, 0.085, 0.09), beyond: 0.08)
    }

    /// The body `u` of the way from `a` to `b`. Parts that are missing or guessed on either side stay guessed.
    static func between(_ a: Body, _ b: Body, _ u: Double) -> Body {
        var out = Body()
        out.time = a.time + (b.time - a.time) * u
        out.parts = b.parts.map { q in
            guard let p = a[q.part], p.shape.points.count == q.shape.points.count else { var r = q; r.isSeen = false; return r }
            return Part(part: q.part, shape: Shape(zip(p.shape.points, q.shape.points).map { $0 + ($1 - $0) * u }, radius: q.shape.radius),
                        confidence: min(p.confidence, q.confidence), isSeen: p.isSeen && q.isSeen)
        }
        return out
    }
}
