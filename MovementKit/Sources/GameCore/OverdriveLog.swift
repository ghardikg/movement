import Arena
import Foundation
import MotionCore

/// One round of Overdrive as joint positions and times, never pictures. Playing it back gives the same round again.
public struct OverdriveLog: Codable, Sendable {
    public enum Note: String, Codable, Sendable { case pause, resume }
    struct Frame: Codable, Sendable { var now: Double; var bodies: [PlaySession.Body] = []; var note: Note? }

    public var date = Date()
    public var settings: OverdriveSettings
    public var seed: UInt64
    public var spaces: [Int: PlayerSpace]
    public var camera: String
    var start: Double
    var frames: [Frame] = []

    public init(settings: OverdriveSettings, seed: UInt64, spaces: [Int: PlayerSpace], start: Double, camera: String) {
        self.settings = settings; self.seed = seed; self.spaces = spaces; self.start = start; self.camera = camera
    }

    public mutating func add(_ poses: [PlayerPose], now: Double) {
        // Ten minutes at 60 pictures a second. Longer rounds keep their beginning.
        guard frames.count < 36_000 else { return }
        frames.append(Frame(now: now - start, bodies: poses.map { p in
            PlaySession.Body(id: p.id, torso: p.torso, visible: p.isVisible, joints: Joint.allCases.flatMap { j in
                p.joints[j].map { [$0.position.x, $0.position.y, max(0, $0.confidence), $0.isInferred ? 1 : 0].map { ($0 * 1e5).rounded() / 1e5 } } ?? [0, 0, -1, 0]
            })
        }))
    }
    public mutating func note(_ n: Note, now: Double) { frames.append(Frame(now: now - start, note: n)) }

    /// `rules` judges the same movement under other collision rules.
    public func replay(_ rules: ContactRules? = nil, each: ((OverdriveRun) -> Void)? = nil) -> OverdriveRun {
        var s = settings; if let rules { s.rules = rules }
        let run = OverdriveRun(settings: s, seed: seed, spaces: spaces, now: 0)
        for f in frames {
            switch f.note {
            case .pause: run.pause(now: f.now)
            case .resume: run.resume(now: f.now)
            case nil: run.update(f.bodies.map { b in
                var joints = JointMap<TrackedJoint>()
                if b.joints.count == Joint.count * 4 {
                    for (i, j) in Joint.allCases.enumerated() where b.joints[i * 4 + 2] >= 0 { joints[j] = TrackedJoint(position: Vec(b.joints[i * 4], b.joints[i * 4 + 1]), velocity: .zero, confidence: b.joints[i * 4 + 2], isInferred: b.joints[i * 4 + 3] == 1) }
                }
                return PlayerPose(id: b.id, time: f.now, joints: joints, torso: b.torso, isVisible: b.visible)
            }, now: f.now)
            }
            each?(run)
        }
        return run
    }
}
