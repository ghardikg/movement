import Foundation
import MotionCore
import simd
import Testing
@testable import GameCore

/// Hand-made movements against one orb at a known place and time.
@Suite struct HitTests {
    let orb = Vec(1.0, 0.5)

    /// Feeds a right hand through the detector and returns the hits, with the record of each orb.
    private func play(_ rules: HitRules = .standard, orbs: [(at: Vec, time: Double)]? = nil, fps: Double = 60, until: Double = 2,
                      confidence: (Double) -> Double? = { _ in 0.8 }, hand: (Double) -> Vec) -> (hits: Int, records: [OrbRecord]) {
        var d = HitDetector(rules: rules), done = Set<Int>(), t = 0.0
        let list = (orbs ?? [(orb, 1)]).enumerated().map { HitDetector.Orb(index: $0, side: .right, at: $1.at, time: $1.time) }
        while t <= until {
            var s = BodyState(); s.time = t
            let h = hand(t)
            if let c = confidence(t) { s.samples[.right] = HandSample(wrist: h, fist: h, fromBody: h, confidence: c, isGuess: false) }
            for hit in d.update(s, at: t, orbs: list, isOpen: { !done.contains($0) }) { #expect(done.insert(hit.index).inserted) }
            t += 1 / fps
        }
        d.finish()
        return (done.count, d.records)
    }

    /// Straight from rest to `to`, arriving at `at`, then staying there.
    private func punch(to: Vec, at: Double = 1, taking d: Double = 0.15, from: Vec = Vec(0.4, -0.1)) -> (Double) -> Vec {
        { t in from + (to - from) * min(max((t - at + d) / d, 0), 1) }
    }

    @Test(arguments: [15.0, 24, 30, 60]) func fastPunchCannotJumpOverAnOrb(_ fps: Double) {
        // Flies straight through: 14 torsos a second, up to nearly a whole torso between frames.
        for phase in stride(from: 0.0, to: 1 / fps, by: 0.004) {
            let r = play(fps: fps) { t in Vec(-0.4, 0.5) + Vec(14, 0) * min(max(t + phase - 0.9, 0), 0.2) }
            #expect(r.hits == 1, "phase \(phase)")
        }
    }

    @Test func aimDecidesNotLuck() {
        let away = Vec(0, 1)
        #expect(play(hand: punch(to: orb + away * 0.3)).hits == 1)
        #expect(play(hand: punch(to: orb + away * (HitRules.standard.radius - 0.03), from: Vec(0.2, 1.2))).hits == 1)
        let near = play(hand: punch(to: orb + away * (HitRules.standard.radius + 0.06), from: Vec(0.2, 1.4)))
        #expect(near.hits == 0)
        #expect(near.records.first?.reason == .nearMiss)
        let far = play(hand: punch(to: Vec(0.6, -0.9)))
        #expect(far.hits == 0)
        #expect(far.records.first?.reason == .tooFar)
    }

    @Test func visibleTouchIsAlwaysInsideTheHitbox() { #expect(HitRules.standard.radius > PunchTrial.visibleTouch) }

    @Test func timingHasLimitsAndSaysSo() {
        #expect(play(hand: punch(to: orb, at: 0.85)).hits == 1)
        #expect(play(hand: punch(to: orb, at: 1.25)).hits == 1)
        let early = play(hand: { t in t < 0.6 ? self.punch(to: self.orb, at: 0.55)(t) : self.punch(to: Vec(0.4, -0.1), at: 0.7, from: self.orb)(t) })
        #expect(early.hits == 0)
        #expect(early.records.first?.reason == .tooEarly)
        let late = play(hand: punch(to: orb, at: 1.5))
        #expect(late.hits == 0)
        #expect(late.records.first?.reason == .tooLate)
    }

    @Test func doubtfulHandsNeedToBeCloser() {
        #expect(play(confidence: { _ in 0.2 }, hand: punch(to: orb)).hits == 1)
        let edge = play(confidence: { _ in 0.2 }, hand: punch(to: orb + Vec(0, 0.5), from: Vec(0.2, 1.2)))
        #expect(edge.hits == 0)
        #expect(edge.records.first?.reason == .doubtful)
        #expect(edge.records.first?.isSuspicious == true)
        // Not seen at all: no points, and the report blames the tracking.
        let blind = play(confidence: { $0 > 0.7 && $0 < 1.4 ? nil : 0.8 }, hand: punch(to: orb))
        #expect(blind.hits == 0)
        #expect(blind.records.first?.reason == .handLost)
    }

    @Test func handLostMidPunchStillCountsWhenItComesBack() {
        // Gone for the last 120 ms of the swing, which is what blur does.
        let gap: (Double) -> Double? = { $0 > 0.88 && $0 < 1.0 ? nil : 0.8 }
        #expect(play(fps: 30, confidence: gap, hand: punch(to: orb)).hits == 1)
    }

    @Test func onePunchScoresOnce() {
        // Two orbs almost on top of each other, in the same moment: one punch takes one of them.
        let r = play(orbs: [(orb, 1), (orb + Vec(0.05, 0.05), 1.02)], hand: punch(to: orb))
        #expect(r.hits == 1)
        #expect(r.records.contains { $0.reason == .alreadyUsed })
        // Two real punches take both.
        let two = play(orbs: [(orb, 1), (Vec(1.2, 0), 1.5)]) { t in
            t < 1.05 ? self.punch(to: self.orb)(t) : t < 1.3 ? self.punch(to: Vec(0.4, -0.1), at: 1.25, from: self.orb)(t) : self.punch(to: Vec(1.2, 0), at: 1.5)(t)
        }
        #expect(two.hits == 2)
    }

    @Test func aHandThatWaitsNeverScores() {
        let many = (0..<20).map { (orb, 1 + Double($0) * 0.5) }
        // Parked on the orbs, with the wobble of a real detector.
        var rng = SeededRandom(4)
        let parked = play(orbs: many, until: 12) { _ in self.orb + Vec(gaussian(&rng), gaussian(&rng)) * 0.012 }
        #expect(parked.hits == 0)
        // Drifting slowly through them.
        #expect(play(orbs: many, until: 12) { t in self.orb + Vec(sin(t * 2), cos(t * 1.4)) * 0.3 }.hits == 0)
        // One punch that then stays there scores once, not twenty times.
        #expect(play(orbs: many, until: 12, hand: punch(to: orb)).hits == 1)
    }

    @Test func leaningIntoAnOrbIsNotAPunch() {
        var d = HitDetector(rules: .standard), t = 0.0, hits = 0
        while t < 2 {
            var s = BodyState(); s.time = t
            let still = Vec(0.4, 0.5), lean = Vec(min(max((t - 0.8) * 4, 0), 0.6), 0)
            s.samples[.right] = HandSample(wrist: still + lean, fist: still + lean, fromBody: still, confidence: 0.8, isGuess: false)
            hits += d.update(s, at: t, orbs: [.init(index: 0, side: .right, at: orb, time: 1)], isOpen: { _ in hits == 0 }).count
            t += 1 / 60
        }
        #expect(hits == 0)
    }

    // MARK: Whole chain, from noisy joints to points

    @Test func newRulesCatchMoreWithoutInventingHits() {
        let blurred = PunchTrial().with { $0.blurLoss = 0.8; $0.fastConfidence = 0.22 }
        let old = blurred.run(.previous, seeds: 1..<3), same = blurred.run(.sameSize, seeds: 1..<3), new = blurred.run(.standard, seeds: 1..<3)
        #expect(old.share < 0.6, "the old rules should show the fault: \(old)")
        #expect(same.share > 0.93, "\(same)")
        #expect(new.share > 0.97, "\(new)")
        let short = PunchTrial().with { $0.short = 0.7; $0.aim = 0.02 }.run(.standard, seeds: 1..<3)
        #expect(short.falseShare < 0.03, "\(short)")
        let idle = PunchTrial().with { $0.effort = 0; $0.sway = 0.12 }.run(.standard, seeds: 1..<3)
        #expect(idle.untouchedButCounted == 0, "\(idle)")
    }

    /// Children and tall adults, near and far from the camera.
    @Test(arguments: [(0.7, 0.10), (0.85, 0.18), (1.0, 0.24), (1.2, 0.18)]) func everyBodySizeScores(_ arm: Double, _ torso: Double) {
        let r = PunchTrial().with { $0.arm = arm; $0.torso = torso }.run(.standard, seeds: 1..<2)
        #expect(r.share > 0.95, "\(r)")
    }

    /// The same person filmed at different picture shapes gives the same positions and the same reach.
    @Test func pictureShapeDoesNotMatter() {
        var seen: [(Vec, Reach)] = []
        for aspect in [4.0 / 3, 16.0 / 9, 21.0 / 9, 9.0 / 16] {
            let tracker = BodyTracker(), moves = MoveDetector()
            var body = SyntheticBody(home: Vec(aspect / 2, 0.36), torso: 0.11), t = 0.0
            func pose() -> PlayerPose {
                // Out to the 0...1 picture coordinates a detector reports, and back.
                var raw = RawPose(); let joints = body.joints()
                for j in Joint.allCases { if let p = joints[j] { raw.joints[j] = JointSample(.mirrored(x: 1 - p.x / aspect, y: p.y, aspect: aspect), confidence: 0.8) } }
                t += 1.0 / 60
                return tracker.update([raw], time: t)[0]
            }
            while moves.baseline == nil { _ = moves.calibrate(pose()) }
            body.hands = [.right: Vec(1.0, 0.5), .left: Vec(-0.9, 0.2)]
            var state = BodyState()
            for _ in 0..<60 { state = moves.update(pose()) }
            seen.append((state.hands[.right]!, moves.reach))
        }
        for s in seen {
            #expect(simd_distance(s.0, orb) < 0.02, "\(s.0)")
            #expect(abs(s.1.arm - seen[0].1.arm) < 0.01)
        }
    }

    // MARK: Reach

    @Test func orbsStayWithinReach() {
        for arm in [0.75, 1.0, 1.15, 1.4] {
            let reach = Reach(shoulder: 0.36, arm: arm)
            for seed in 1..<30 {
                for n in Chart(seed: UInt32(seed), difficulty: .hard, reach: reach).notes {
                    guard case let .orb(side, at) = n.kind else { continue }
                    let d = simd_distance(at, Vec(side == .left ? -0.36 : 0.36, 0)) / arm
                    #expect(d >= 0.79 && d <= 0.89, "\(d)")
                    #expect(at.y > -0.01)
                }
            }
        }
    }

    @Test func everyReachGetsTheSameSong() {
        let a = Chart(seed: 7, difficulty: .hard, reach: Reach(shoulder: 0.3, arm: 0.8)), b = Chart(seed: 7, difficulty: .hard)
        #expect(a.notes.map(\.time) == b.notes.map(\.time))
        #expect(zip(a.notes, b.notes).allSatisfy { if case let .orb(s, _) = $0.kind, case let .orb(o, _) = $1.kind { s == o } else { $0.kind == $1.kind } })
        #expect(a.notes != b.notes)
    }

    @Test(arguments: [0.75, 1.0, 1.2]) func reachIsMeasuredPerPlayer(_ arm: Double) {
        let tracker = BodyTracker(), moves = MoveDetector()
        var rng = SeededRandom(8), t = 0.0, body = SyntheticBody(home: Vec(0.89, 0.36), torso: 0.18)
        body.arm = arm
        func pose() -> PlayerPose { t += 1.0 / 60; return tracker.update([body.rawPose(noise: 0.015, using: &rng)], time: t)[0] }
        while moves.baseline == nil { _ = moves.calibrate(pose()) }
        let full = (0.6 + 0.55 * 1.25) * arm * 0.9
        #expect(abs(moves.reach.arm - full) < 0.1, "\(moves.reach)")
        body.hands = [.left: Vec(-3, 0), .right: Vec(3, 0)]
        var done = false
        for _ in 0..<90 where !done { done = moves.measureReach(pose()) }
        #expect(done)
        #expect(abs(moves.reach.arm - full) < 0.08, "\(moves.reach)")
    }

    /// One step to the side after calibrating must not put half the orbs out of reach for the rest of the song.
    @Test func targetsFollowAPlayerWhoSteppedAside() {
        let tracker = BodyTracker(), moves = MoveDetector()
        var t = 0.0, body = SyntheticBody(home: Vec(0.89, 0.36), torso: 0.18), rng = SeededRandom(1)
        func pose() -> PlayerPose { t += 1.0 / 60; return tracker.update([body.rawPose(noise: 0.01, using: &rng)], time: t)[0] }
        while moves.baseline == nil { _ = moves.calibrate(pose()) }
        for i in 0..<900 { body.home.x = 0.89 + 0.09 * min(Double(i) / 60, 1); _ = moves.update(pose()) }
        #expect(abs(moves.baseline!.shoulder.x - 0.98) < 0.02, "\(moves.baseline!)")
    }

    // MARK: Recording

    @Test func recordedSongReplaysTheSame() throws {
        let chart = Chart(seed: 5, difficulty: .normal, length: 25), demo = DemoPlayer(chart: chart)
        let tracker = BodyTracker(), moves = MoveDetector()
        var rng = SeededRandom(5), t = 0.0
        while moves.baseline == nil { _ = moves.calibrate(tracker.update([demo.body(at: -100).rawPose(noise: 0.02, using: &rng)], time: t)[0]); t += 1.0 / 60 }
        let start = t, game = LumenRun(charts: [0: chart], start: start, displayDelay: 0.05)
        var session = PlaySession(date: .now, seed: 5, difficulty: .normal, length: 25, displayDelay: 0.05, rules: .standard, detector: "test", camera: "test",
                                  players: [.init(id: 0, baseline: moves.baseline!, reach: .typical)])
        while !game.isOver(at: t) {
            let p = tracker.update([demo.body(at: t - start - 0.05).rawPose(noise: 0.02, using: &rng)], time: t)
            session.add(p, songTime: t - start, delay: 0.02)
            game.update(player: 0, state: moves.update(p[0]))
            t += 1.0 / 60
        }
        game.finish()
        let copy = try JSONDecoder().decode(PlaySession.self, from: JSONEncoder().encode(session))
        let live = HitReport(game.records(0), score: 0), again = copy.replay(.standard)[0]!
        #expect(live.total > 20)
        #expect(live.hits == again.hits && live.total == again.total, "\(live.hits) \(again.hits)")
        #expect(abs(copy.averageDelay - 0.02) < 1e-6)
        #expect(copy.replay(HitRules.standard.sized(0.01, "tiny"))[0]!.hits < live.hits)
    }
}
