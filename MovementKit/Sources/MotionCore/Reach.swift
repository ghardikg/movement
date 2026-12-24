import Foundation
import simd

/// How far one player comfortably reaches, in torsos. Measured for each player, so targets fit their body.
public struct Reach: Sendable, Equatable, Codable {
    /// From the middle of the body to a shoulder.
    public var shoulder: Double
    /// From a shoulder to the fist, with the arm nearly but not fully straight.
    public var arm: Double
    /// Ankles to nose. Nil when the feet were out of view.
    public var height: Double?

    public init(shoulder: Double, arm: Double, height: Double? = nil) {
        self.shoulder = min(max(shoulder.isFinite ? shoulder : 0.36, 0.22), 0.55)
        self.arm = min(max(arm.isFinite ? arm : 1.15, 0.7), 1.45)
        self.height = height
    }

    public static let typical = Reach(shoulder: 0.36, arm: 1.15)
    /// The comfortable part of a full stretch.
    static let comfort = 0.9

    /// A spot at `fraction` of the reach. An angle of 0 is straight out to the side, 90 degrees straight up.
    public func spot(_ side: Side, degrees: Double, fraction: Double) -> Vec {
        let a = degrees * .pi / 180
        let x = shoulder + cos(a) * arm * fraction
        return Vec(side == .left ? -x : x, sin(a) * arm * fraction)
    }
}

/// One hand in one frame, as the hit rules see it.
public struct HandSample: Sendable, Equatable {
    /// Relative to the standing shoulder centre, in torsos, y up.
    public var wrist: Vec
    public var fist: Vec
    /// The wrist relative to the shoulders right now, so leaning or walking does not look like a punch.
    public var fromBody: Vec
    public var confidence: Double
    /// The detector did not see the wrist in this frame: this is where it should be by now.
    public var isGuess: Bool
    public init(wrist: Vec, fist: Vec, fromBody: Vec, confidence: Double, isGuess: Bool) {
        self.wrist = wrist; self.fist = fist; self.fromBody = fromBody; self.confidence = confidence; self.isGuess = isGuess
    }
}
