import Foundation
import simd

/// A puppet that follows the prompts, 0.35 s late like a person would. For testing the marking, never for judging a detector.
public enum BenchmarkPuppet {
    public static func perform(_ stage: BenchmarkStage, fps: Double = 30, obey: Bool = true) -> [BenchmarkFrame] {
        var rng = SeededRandom(31)
        return stride(from: 0.0, to: stage.duration, by: 1 / fps).map { t in
            var bodies = (0..<stage.players).map { i in SyntheticBody(home: Vec(stage.players == 1 ? 0.9 : i == 0 ? 0.55 : 1.25, 0.35), torso: 0.18) }
            var gone = false
            for (n, c) in stage.cues.enumerated() where obey {
                let k = t - c.time - 0.35
                func pulse(_ length: Double) -> Double { k > 0 && k < length ? sin(k / length * .pi) : 0 }
                func ramp(_ length: Double) -> Double { let u = min(max(k / length, 0), 1); return u * u * (3 - 2 * u) }
                switch c.move {
                case let .strike(s):
                    let long = stage == .swings ? 0.8 : 0.4, x = s == .left ? -1.0 : 1.0
                    let rest = Vec(0.62 * x, -1.2), out = Vec(1.15 * x, 0.6)
                    if pulse(long) > 0 { bodies[0].hands[s] = rest + (out - rest) * pulse(long) }
                case .jump: bodies[0].jump += 0.45 * pulse(0.5)
                case .squat: bodies[0].squat += 0.7 * pulse(1.3)
                case let .lean(s): bodies[0].shift += (s == .left ? -0.6 : 0.6) * pulse(1.2)
                case .leave: if k > 0.6 { gone = true }
                case .comeBack: if k > 0.6 { gone = false }
                case .swapPlaces:
                    for i in 0..<2 {
                        let away = (i == 0) == (n % 2 == 0) ? 0.7 : -0.7
                        bodies[i].home.x += away * ramp(1.6)
                    }
                case .hold: break
                }
            }
            var raws: [RawPose] = gone ? [] : bodies.enumerated().map { i, b -> RawPose in
                var r = b.rawPose(noise: 0.02, using: &rng); r.signature = i == 0 ? SIMD3(0.4, 0.4, 0.7) : SIMD3(0.4, 0.6, 0.4); return r
            }
            if raws.count == 2, abs(bodies[0].home.x - bodies[1].home.x) < 0.12 { raws.removeLast() }
            return BenchmarkFrame(time: 50 + t, bodies: raws, inference: 0.007)
        }
    }
}

/// One detector's joints for one recorded clip, without any picture. Lets the tracker be tuned later on real
/// movement without keeping the video.
public struct BenchmarkTrace: Codable, Sendable {
    public var detector: String
    public var stage: BenchmarkStage
    struct Frame: Codable, Sendable {
        var t: Double, ms: Double
        /// x, y, confidence for every joint in order. A missing joint has confidence -1.
        var bodies: [[Double]]
        var colours: [[Double]]
    }
    var frames: [Frame]

    public init(detector: String, stage: BenchmarkStage, frames: [BenchmarkFrame]) {
        self.detector = detector; self.stage = stage
        func short(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        let start = frames.first?.time ?? 0
        self.frames = frames.map { f in
            Frame(t: short(f.time - start), ms: short(f.inference * 1000), bodies: f.bodies.map { b in
                Joint.allCases.flatMap { j in b.joints[j].map { [short($0.position.x), short($0.position.y), short(max(0, $0.confidence))] } ?? [0, 0, -1] }
            }, colours: f.bodies.map { b in b.signature.map { [short($0.x), short($0.y), short($0.z)] } ?? [] })
        }
    }

    public var benchmarkFrames: [BenchmarkFrame] {
        frames.map { f in
            BenchmarkFrame(time: f.t, bodies: zip(f.bodies, f.colours).map { v, c in
                var pose = RawPose()
                for (i, j) in Joint.allCases.enumerated() where v.count >= i * 3 + 3 && v[i * 3 + 2] >= 0 {
                    pose.joints[j] = JointSample(Vec(v[i * 3], v[i * 3 + 1]), confidence: v[i * 3 + 2])
                }
                if c.count == 3 { pose.signature = SIMD3(c[0], c[1], c[2]) }
                return pose
            }, inference: f.ms / 1000)
        }
    }
}
