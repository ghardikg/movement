import Foundation
import simd

/// What the player is told to do, and when. The prompts are the answer key: a move is right when it follows its
/// prompt, and wrong when nothing asked for it.
public enum BenchmarkMove: Sendable, Equatable, Codable {
    case strike(Side), jump, squat, lean(Side)
    /// Leave the picture, and come back.
    case leave, comeBack
    case swapPlaces
    /// Hold a pose that hides part of the body.
    case hold(String)
}

public struct BenchmarkCue: Sendable, Equatable {
    /// Seconds from the start of the clip.
    public var time: Double
    public var move: BenchmarkMove
}

public enum BenchmarkStage: String, CaseIterable, Sendable, Identifiable, Codable {
    case still, punches, swings, jumps, squats, leaning, occlusion, recovery, twoPlayers
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .still: "Stand still"
        case .punches: "Punches"
        case .swings: "Swings"
        case .jumps: "Jumps"
        case .squats: "Squats"
        case .leaning: "Leaning"
        case .occlusion: "Hidden arms"
        case .recovery: "Leave and return"
        case .twoPlayers: "Two players"
        }
    }

    public var instructions: String {
        switch self {
        case .still: "Stand with your arms relaxed. Don't move until it's done."
        case .punches: "Punch up and out to the side you're told, fast, and pull straight back."
        case .swings: "Swing the arm you're told in one big arc, from your hip to above your shoulder."
        case .jumps: "Jump once each time you're told."
        case .squats: "Squat down, then stand up again."
        case .leaning: "Lean your upper body to the side, then come back to the middle."
        case .occlusion: "Hold each pose until the next one. These hide your arms on purpose."
        case .recovery: "Walk out of the picture when told, then walk back to the same spot."
        case .twoPlayers: "Two people side by side. Swap places each time you're told, passing in front of each other."
        }
    }

    public var players: Int { self == .twoPlayers ? 2 : 1 }

    /// Every clip starts with standing still, for calibration.
    public static let lead = 2.5

    public var cues: [BenchmarkCue] {
        func every(_ gap: Double, _ moves: [BenchmarkMove]) -> [BenchmarkCue] {
            moves.enumerated().map { BenchmarkCue(time: Self.lead + Double($0) * gap, move: $1) }
        }
        let l = BenchmarkMove.strike(.left), r = BenchmarkMove.strike(.right)
        return switch self {
        case .still: []
        // Not a plain left-right rhythm, so a swapped arm shows up as an error.
        case .punches: every(1.3, [l, r, r, l, r, l, l, r])
        case .swings: every(1.7, [r, l, l, r, l, r])
        case .jumps: every(1.8, Array(repeating: .jump, count: 5))
        case .squats: every(2.4, Array(repeating: .squat, count: 5))
        case .leaning: every(2.0, [.lean(.left), .lean(.right), .lean(.right), .lean(.left), .lean(.right), .lean(.left)])
        case .occlusion: every(3, [.hold("Cross your arms over your chest"), .hold("Hands behind your back"), .hold("Turn sideways"), .hold("Face the screen again")])
        case .recovery: [(0.0, BenchmarkMove.leave), (3, .comeBack), (7, .leave), (10, .comeBack)].map { BenchmarkCue(time: Self.lead + $0.0, move: $0.1) }
        case .twoPlayers: every(4, Array(repeating: .swapPlaces, count: 4))
        }
    }

    public var duration: Double {
        switch self {
        case .still: Self.lead + 4
        case .occlusion: Self.lead + 11
        case .recovery: Self.lead + 14
        case .twoPlayers: Self.lead + 16
        default: (cues.last?.time ?? 0) + 2
        }
    }
}

/// One detector's output for one frame of a recorded clip.
public struct BenchmarkFrame: Sendable {
    public var time: Double
    public var bodies: [RawPose]
    public var inference: Double
    public init(time: Double, bodies: [RawPose], inference: Double) { self.time = time; self.bodies = bodies; self.inference = inference }
}

public struct BenchmarkScore: Sendable, Codable, Equatable {
    public var stage: BenchmarkStage
    public var isCalibrated = false
    /// Moves that followed their prompt, out of all that were asked for.
    public var right = 0, asked = 0
    /// Moves reported that nobody asked for.
    public var extra = 0
    /// Share of frames in which the player was tracked, and in which both wrists were really seen.
    public var tracked = 0.0, wristsSeen = 0.0
    /// Thousandths of a torso, only while slow.
    public var rawJitter: Double?, trackedJitter: Double?
    /// Seconds from the prompt to return until tracked again. Includes the walk back.
    public var returnTimes: [Double] = []
    public var inferenceMedian = 0.0, inferenceWorst = 0.0
}

public enum Benchmark {
    /// Runs tracker and move detection over one detector's output and marks it against the prompts.
    public static func score(_ stage: BenchmarkStage, frames: [BenchmarkFrame], config: BodyTracker.Config = .init()) -> BenchmarkScore {
        var result = BenchmarkScore(stage: stage)
        guard let first = frames.first else { return result }
        var config = config
        config.maxPlayers = stage.players
        let tracker = BodyTracker(config: config), metrics = TrackingMetrics()
        var movers: [Int: MoveDetector] = [:]
        var last: [Int: BodyState] = [:], leaning: [Int: Side] = [:]
        var events: [(time: Double, move: BenchmarkMove)] = []
        var visible: [(time: Double, isVisible: Bool)] = []
        var places: [(time: Double, leftmost: Int)] = []
        var seen = 0, wrists = 0

        for f in frames {
            let t = f.time - first.time
            let players = tracker.update(f.bodies, time: f.time)
            metrics.add(raw: f.bodies, players: players, time: f.time, inference: f.inference, latency: f.inference)
            for p in players {
                let m = movers[p.id] ?? MoveDetector()
                movers[p.id] = m
                if m.baseline == nil { _ = m.calibrate(p, holdFor: 1); continue }
                let s = m.update(p), before = last[p.id] ?? BodyState()
                for side in s.strikes { events.append((t, .strike(side))) }
                if s.isJumping, !before.isJumping { events.append((t, .jump)) }
                if s.isDucking, !before.isDucking { events.append((t, .squat)) }
                if abs(s.shift) > 0.32 {
                    let side: Side = s.shift > 0 ? .right : .left
                    if leaning[p.id] != side { events.append((t, .lean(side))); leaning[p.id] = side }
                } else if abs(s.shift) < 0.2 { leaning[p.id] = nil }
                last[p.id] = s
            }
            if t > BenchmarkStage.lead - 0.6, players.count >= stage.players { tracker.lock() }
            let here = players.filter(\.isVisible)
            visible.append((t, here.count >= stage.players))
            if here.count >= stage.players { seen += 1 }
            if let p = here.first, [Joint.leftWrist, .rightWrist].allSatisfy({ p.joints[$0]?.isInferred == false }) { wrists += 1 }
            if here.count == 2, let a = here[0].position(.neck)?.x, let b = here[1].position(.neck)?.x {
                places.append((t, a < b ? here[0].id : here[1].id))
            }
        }

        result.isCalibrated = movers.values.count { $0.baseline != nil } >= stage.players
        result.tracked = Double(seen) / Double(frames.count)
        result.wristsSeen = Double(wrists) / Double(frames.count)
        let ms = frames.map(\.inference).sorted()
        result.inferenceMedian = ms[ms.count / 2] * 1000
        result.inferenceWorst = ms[min(ms.count - 1, ms.count * 95 / 100)] * 1000
        let report = metrics.report()
        result.rawJitter = report.rawJitter; result.trackedJitter = report.trackedJitter

        switch stage {
        case .recovery:
            let backs = stage.cues.filter { $0.move == .comeBack }
            result.asked = backs.count
            for (i, c) in backs.enumerated() {
                // Only counts if they really were gone just before.
                guard visible.contains(where: { $0.time > c.time - 2 && $0.time < c.time + 0.5 && !$0.isVisible }) else { continue }
                let end = i + 1 < backs.count ? backs[i + 1].time - 3 : stage.duration
                guard let gone = visible.last(where: { $0.time < end && !$0.isVisible }), gone.time < end - 0.3 else { continue }
                result.right += 1
                result.returnTimes.append(max(0, gone.time - c.time))
            }
        case .twoPlayers:
            guard let start = places.last(where: { $0.time < BenchmarkStage.lead })?.leftmost else { break }
            result.asked = stage.cues.count
            for (i, c) in stage.cues.enumerated() {
                let settled = places.filter { $0.time > c.time + 2.8 && $0.time < c.time + 4 }
                guard !settled.isEmpty else { continue }
                let same = settled.count { $0.leftmost == start } * 2 > settled.count
                if same == (i % 2 == 1) { result.right += 1 }
            }
        default:
            mark(stage, events, &result)
        }
        return result
    }

    private static func mark(_ stage: BenchmarkStage, _ events: [(time: Double, move: BenchmarkMove)], _ result: inout BenchmarkScore) {
        let cues = stage.cues.filter { if case .hold = $0.move { false } else { true } }
        result.asked = cues.count
        // Only moves of the kind being tested count as extra. A jump moves the arms too, and that is not a mistake.
        // Standing still and holding poses should produce nothing at all.
        func matters(_ m: BenchmarkMove) -> Bool {
            switch (stage, m) {
            case (.still, _): true
            case (.occlusion, .strike): false // Getting into a pose is a fast arm move.
            case (.occlusion, .jump), (.occlusion, .squat): true
            case (.punches, .lean), (.swings, .lean), (.occlusion, .lean): false
            case (.punches, _), (.swings, _): true
            case (.jumps, .jump), (.squats, .jump), (.leaning, .lean), (.leaning, .jump), (.squats, .squat): true
            default: false // Landing from a jump bends the knees, and that is fine.
            }
        }
        var left = events.filter { $0.time > BenchmarkStage.lead - 0.3 && matters($0.move) }
        for (i, c) in cues.enumerated() {
            let end = i + 1 < cues.count ? cues[i + 1].time + 0.15 : c.time + 2
            guard let hit = left.firstIndex(where: { $0.time > c.time && $0.time < end && $0.move == c.move }) else { continue }
            result.right += 1
            let at = left.remove(at: hit).time
            // Pulling the same arm back, or swinging back up from a lean, is part of the move.
            left.removeAll { e in
                guard e.time > c.time, e.time < end, e.time >= at - 0.3 else { return false }
                return switch (c.move, e.move) {
                case let (.strike(a), .strike(b)): a == b
                case (.lean, .lean): e.time - at > 0.3
                default: false
                }
            }
        }
        result.extra = left.count
    }
}

/// One detector over a whole session.
public struct BenchmarkSummary: Sendable, Codable, Identifiable {
    public var id: String { detector }
    public var detector: String
    public var stages: [BenchmarkScore]
    public init(detector: String, stages: [BenchmarkScore]) { self.detector = detector; self.stages = stages }

    public var right: Int { stages.map(\.right).reduce(0, +) }
    public var asked: Int { stages.map(\.asked).reduce(0, +) }
    public var extra: Int { stages.map(\.extra).reduce(0, +) }
    /// Share of moves right, with each move nobody made counting against it.
    public var accuracy: Double { asked == 0 ? 0 : max(0, Double(right - extra) / Double(asked)) }
    public var inferenceMedian: Double {
        let v = stages.map(\.inferenceMedian).sorted()
        return v.isEmpty ? 0 : v[v.count / 2]
    }

    /// Most accurate first. Within 5 points, the quicker one, because that difference is one or two moves.
    public static func best(_ all: [BenchmarkSummary]) -> BenchmarkSummary? {
        guard let top = all.map(\.accuracy).max(), top > 0 else { return nil }
        return all.filter { $0.accuracy >= top - 0.05 }.min { $0.inferenceMedian < $1.inferenceMedian }
    }
}
