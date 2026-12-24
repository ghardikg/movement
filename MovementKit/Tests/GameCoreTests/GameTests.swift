import Foundation
import MotionCore
import simd
import Testing
@testable import GameCore

@Suite struct GameTests {
    /// The demo puppet goes through detector-like noise, dropouts, the real tracker, move detector and scoring.
    private func play(_ difficulty: Difficulty, seed: UInt32 = 5, displayDelay: Double = 0, noise: Double = 0.02,
                      idle: Bool = false) -> PlayerScore {
        let chart = Chart(seed: seed, difficulty: difficulty)
        let demo = DemoPlayer(chart: chart)
        let tracker = BodyTracker(), moves = MoveDetector()
        var rng = SeededRandom(UInt64(seed))
        var t = 0.0
        while moves.baseline == nil, t < 5 {
            _ = moves.calibrate(tracker.update([demo.body(at: -100).rawPose(noise: noise, using: &rng)], time: t)[0]); t += 1.0 / 60
        }
        let game = LumenRun(charts: [0: chart], start: t, displayDelay: displayDelay)
        while !game.isOver(at: t) {
            // The player sees and answers the song `displayDelay` late.
            var raw = demo.body(at: idle ? -100 : game.songTime(at: t) - displayDelay).rawPose(noise: noise, using: &rng)
            for w in [Joint.leftWrist, .rightWrist] where Double.random(in: 0...1, using: &rng) < 0.08 { raw.joints[w] = nil }
            game.update(player: 0, state: moves.update(tracker.update([raw], time: t)[0]))
            t += 1.0 / 60
        }
        return game.scores[0]!
    }

    @Test(arguments: Difficulty.allCases) func goodPlayScoresWell(_ d: Difficulty) {
        let s = play(d)
        #expect(Double(s.counts[0]) / Double(s.total) < 0.05, "\(s.counts)")
    }

    @Test func slowTVDoesNotRuinTiming() {
        let fast = play(.normal), slow = play(.normal, displayDelay: 0.2)
        #expect(abs(fast.score - slow.score) < fast.score / 10, "\(fast.counts) \(slow.counts)")
    }

    @Test func standingStillDoesNotScore() {
        let s = play(.normal, idle: true)
        #expect(Double(s.counts[0]) / Double(s.total) > 0.8, "\(s.counts)")
    }

    @Test func holdingHandsOnTheOrbsDoesNotScore() {
        // Both hands parked, right where many orbs arrive.
        let chart = Chart(seed: 5, difficulty: .normal), moves = MoveDetector(), tracker = BodyTracker()
        var rng = SeededRandom(2), t = 0.0
        var b = SyntheticBody(home: Vec(0.89, 0.36), torso: 0.18)
        while moves.baseline == nil { _ = moves.calibrate(tracker.update([b.rawPose(noise: 0.02, using: &rng)], time: t)[0]); t += 1.0 / 60 }
        b.hands = [.left: Vec(-0.9, 0.3), .right: Vec(0.9, 0.3)]
        let game = LumenRun(charts: [0: chart], start: t, displayDelay: 0)
        while !game.isOver(at: t) { game.update(player: 0, state: moves.update(tracker.update([b.rawPose(noise: 0.02, using: &rng)], time: t)[0])); t += 1.0 / 60 }
        let s = game.scores[0]!
        #expect(s.total - s.counts[0] <= 1, "\(s.counts)")
    }

    @Test func chartIsRepeatableAndOrdered() {
        let a = Chart(seed: 9, difficulty: .hard), b = Chart(seed: 9, difficulty: .hard)
        #expect(a.notes == b.notes)
        #expect(a.notes.map(\.time) == a.notes.map(\.time).sorted())
        #expect(a.notes.count > 60)
        // Every orb needs a real punch: none sits where hands rest, or where the same hand just was.
        for seed in 1..<40 {
            var last: [Side: Vec] = [:]
            for n in Chart(seed: UInt32(seed), difficulty: .hard).notes {
                guard case let .orb(side, at) = n.kind else { last = [:]; continue }
                #expect(simd_distance(at, Vec(side == .left ? -0.62 : 0.62, -0.35)) > 0.44)
                if let l = last[side] { #expect(simd_distance(at, l) > 0.3) }
                last[side] = at
            }
        }
    }

    @Test func snapshotSurvivesTheNetwork() throws {
        var s = Snapshot()
        s.phase = .playing; s.sentAt = 12.5; s.capturedAt = 12.4; s.songTime = 33.25; s.seed = 77; s.difficulty = .hard; s.hitRadius = 0.5; s.early = 0.25; s.late = 0.25
        for i in 0..<2 {
            var p = Snapshot.Player()
            p.id = UInt8(i); p.isVisible = true; p.score = 12_345; p.combo = 9; p.bestCombo = 30; p.stars = 4; p.ready = 1
            p.joints[0] = Vec(0.5, -1.25)
            p.recent = [Judged(note: 300, result: .great)]
            p.reach = Reach(shoulder: 0.4, arm: 1.25); p.fists = [nil, Vec(0.75, -0.5)]
            s.players.append(p)
        }
        let d = s.encoded()
        #expect(Snapshot(d) == s)
        #expect(d.count < 1200)
        // Cut or scrambled packets must be refused, not crash.
        for n in 0..<d.count { #expect(Snapshot(d.prefix(n)) == nil) }
        var rng = SeededRandom(1)
        for _ in 0..<2000 {
            var bad = d
            bad[Int.random(in: 0..<bad.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            _ = Snapshot(bad)
        }
    }
}
