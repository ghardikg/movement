import Foundation
import simd

/// How a joint is smoothed. Rates are in Hz: lower is steadier, higher is quicker.
public struct Smoothing: Sendable {
    /// Smoothing at rest.
    public var minCutoff: Double
    /// How quickly smoothing opens up with speed.
    public var beta: Double
    public var velocityCutoff = 9.0
    /// Speeds below this, in torsos per second, are treated as wobble. Scales with how noisy the joint is.
    public var restSpeed = 0.0
    public init(minCutoff: Double, beta: Double, velocityCutoff: Double = 9, restSpeed: Double = 0) {
        self.minCutoff = minCutoff; self.beta = beta; self.velocityCutoff = velocityCutoff; self.restSpeed = restSpeed
    }
}

/// One Euro filter for a single joint: heavy smoothing when still, almost none when fast.
/// Speeds are measured in torsos per second, so it behaves the same near and far from the camera.
struct JointFilter {
    private(set) var position: Vec
    private(set) var velocity = Vec.zero
    private(set) var confidence: Double
    private var lastRaw: Vec
    /// Typical distance between a raw sample and the smoothed joint, in torsos.
    private var wobble = 0.02
    private(set) var lastSeen: Double
    private var time: Double

    init(_ sample: JointSample, time: Double) {
        position = sample.position
        lastRaw = sample.position
        confidence = sample.confidence
        lastSeen = time
        self.time = time
    }

    func predicted(at t: Double) -> Vec {
        position + velocity * min(max(t - time, 0), 0.1)
    }

    mutating func update(_ sample: JointSample, time t: Double, torso: Double, tuning: Smoothing) {
        let dt = max(t - time, 1e-3)
        let rawVelocity = (sample.position - lastRaw) / max(t - lastSeen, 1e-3)
        velocity += (rawVelocity - velocity) * Self.alpha(tuning.velocityCutoff, dt)
        let speed = simd_length(velocity) / max(torso, 1e-3)
        // Doubtful samples pull less.
        let trust = 0.35 + 0.65 * min(max(sample.confidence / 0.6, 0), 1)
        // A noisier picture, such as a dim room, needs a higher bar for what counts as moving. Learned while slow.
        let off = simd_distance(sample.position, position) / max(torso, 1e-3)
        if speed < 2.5 { wobble += (min(off, 0.06) - wobble) * min(1, dt * 1.5) }
        let rest = tuning.restSpeed * min(max(wobble / 0.02, 0.7), 2.5)
        let cutoff = (tuning.minCutoff + tuning.beta * max(0, speed - rest)) * trust
        position += (sample.position - position) * Self.alpha(cutoff, dt)
        lastRaw = sample.position
        confidence = sample.confidence
        lastSeen = t
        time = t
    }

    /// Carries the joint through a dropout (usually motion blur in a fast swing).
    mutating func coast(to t: Double) {
        let dt = max(t - time, 0)
        let decay = 0.08
        position += velocity * (decay * (1 - exp(-dt / decay)))
        velocity *= exp(-dt / decay)
        confidence *= exp(-dt / 0.15)
        time = t
    }

    private static func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let r = 2 * Double.pi * cutoff * dt
        return r / (r + 1)
    }
}
