import Foundation
import simd

public typealias Vec = SIMD2<Double>

extension SIMD2<Double> {
    /// A detector's 0...1 picture position, y down, as mirror space. The one place where mirroring and picture shape are handled.
    public static func mirrored(x: Double, y: Double, aspect: Double) -> Vec { Vec((1 - x) * aspect, y) }
}

/// Body joints. "left" and "right" are the player's own left and right.
public enum Joint: Int, CaseIterable, Sendable {
    case nose, neck
    case leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case root
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle

    public static let count = allCases.count

    /// Lines to draw between joints.
    public static let bones: [(Joint, Joint)] = [
        (.neck, .leftShoulder), (.neck, .rightShoulder),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftShoulder, .leftHip), (.rightShoulder, .rightHip), (.leftHip, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
    ]
}

/// Fixed-size storage indexed by joint.
public struct JointMap<Value: Sendable>: Sendable {
    private var values: [Value?] = Array(repeating: nil, count: Joint.count)
    public init() {}
    public subscript(_ joint: Joint) -> Value? {
        get { values[joint.rawValue] }
        set { values[joint.rawValue] = newValue }
    }
}

public struct JointSample: Sendable {
    public var position: Vec
    public var confidence: Double
    public init(_ position: Vec, confidence: Double = 1) {
        self.position = position
        self.confidence = confidence
    }
}

/// One detected body in one frame, before tracking.
///
/// Coordinates are "mirror space": x grows to the right of the TV and spans 0...aspect,
/// y grows downward and spans 0...1. One unit is the frame height on both axes.
public struct RawPose: Sendable {
    public var joints = JointMap<JointSample>()
    /// Shirt colour (Y, Cb, Cr in 0...1). Tells players apart after they cross.
    public var signature: SIMD3<Double>?
    public init() {}
}

public struct TrackedJoint: Sendable {
    public var position: Vec
    /// Units per second.
    public var velocity: Vec
    public var confidence: Double
    /// True while the joint is being carried through a short detector dropout.
    public var isInferred: Bool
    public init(position: Vec, velocity: Vec, confidence: Double, isInferred: Bool) {
        self.position = position; self.velocity = velocity; self.confidence = confidence; self.isInferred = isInferred
    }
}

/// A stable, filtered player.
public struct PlayerPose: Sendable, Identifiable {
    public let id: Int
    /// Capture time of the frame, in seconds on the host clock.
    public let time: Double
    public var joints: JointMap<TrackedJoint>
    /// Neck-to-hip length. Everything downstream is measured in torsos, so distance to the camera cancels out.
    public var torso: Double
    /// False while the player is out of view and the slot is being held for them.
    public var isVisible: Bool

    public init(id: Int, time: Double, joints: JointMap<TrackedJoint>, torso: Double, isVisible: Bool) {
        self.id = id; self.time = time; self.joints = joints; self.torso = torso; self.isVisible = isVisible
    }

    /// Joint position moved forward to `time` to hide camera and processing delay.
    public func position(_ joint: Joint, at time: Double? = nil) -> Vec? {
        guard let j = joints[joint] else { return nil }
        guard let time else { return j.position }
        // Damped: full extrapolation overshoots when a punch stops.
        let lead = min(max(time - self.time, 0), 0.08)
        let damping = 0.05
        return j.position + j.velocity * (damping * (1 - exp(-lead / damping)))
    }

    /// The fist, a little past the wrist along the forearm.
    public func hand(_ side: Side, at time: Double? = nil) -> Vec? {
        guard let wrist = position(side.wrist, at: time) else { return nil }
        guard let elbow = position(side.elbow, at: time) else { return wrist }
        return wrist + (wrist - elbow) * Self.fistBeyondWrist
    }

    /// How far the fist sits past the wrist, as a share of the forearm.
    public static let fistBeyondWrist = 0.25
}

public enum Side: Int, CaseIterable, Sendable, Codable {
    case left, right
    public var wrist: Joint { self == .left ? .leftWrist : .rightWrist }
    public var elbow: Joint { self == .left ? .leftElbow : .rightElbow }
    public var shoulder: Joint { self == .left ? .leftShoulder : .rightShoulder }
}

func midpoint(_ a: Vec?, _ b: Vec?) -> Vec? {
    guard let a, let b else { return a ?? b }
    return (a + b) / 2
}
