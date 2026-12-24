import Arena
import Foundation
import MotionCore
import simd
import Testing
@testable import GameCore

/// Every kind of player and trouble the brief asks for, through the real tracker and rules.
@Suite struct PlayerKindsTests {
    func total(_ rig: Rig, seeds: ClosedRange<UInt64>) -> (avoided: Int, hits: Int, faced: Int, unintended: Int, patterns: Set<Pattern>) {
        var t = (avoided: 0, hits: 0, faced: 0, unintended: 0, patterns: Set<Pattern>())
        for seed in seeds {
            var r = rig; r.seed = seed
            let o = r.play(), s = o.run.scores[0]!
            t.avoided += s.avoided; t.hits += s.hits; t.faced += s.faced
            t.unintended += o.hits.count { !o.dodger.blundered.contains($0.obstacle) }
            let c = Course(seed: seed, limits: rig.settings.limits, isTight: rig.settings.mode == .precision)
            var at = 5.0; var course = c
            for _ in 0..<40 { let g = course.next(after: at, heat: 0.6); t.patterns.formUnion(g.map(\.pattern)); at = (g.last?.arrival ?? at) + 1 }
        }
        return t
    }

    @Test func playersOfEverySkill() {
        var rig = Rig(); rig.settings.mode = .timeAttack; rig.limit = 100
        let kinds: [(String, Dodger.Skill, Double, ClosedRange<Double>)] = [
            ("careful", .init(), 0.012, 0.95...1), ("makes a mistake now and then", .init(blunders: 0.1), 0.012, 0.75...0.99), ("clumsy", .init(blunders: 0.5), 0.012, 0...0.85),
            ("very late", .init(reaction: 1.1, blunders: 0), 0.012, 0...0.97), ("poor light, shaky joints", .init(), 0.03, 0.8...1),
        ]
        for (name, skill, noise, expected) in kinds {
            rig.skill = skill; rig.noise = noise
            let t = total(rig, seeds: 1...6), share = Double(t.avoided) / Double(max(1, t.faced))
            print("KIND \(name): \(t.faced) obstacles, avoided \(t.avoided), hit \(t.hits), unintended \(t.unintended)")
            #expect(expected.contains(share), "\(name): \(share)")
        }
    }

    /// At least a hundred courses, with and without mistakes, in every kind of room.
    @Test func hundredTwentyCourses() {
        var faced = 0, hits = 0, unintended = 0, unhurt = 0, seen = Set<Pattern>(), n = 0
        for (small, jumps, level) in [(false, false, Difficulty.normal), (true, false, .normal), (false, true, .hard), (false, false, .easy)] {
            for clumsy in [0, 0.25] {
                var rig = Rig(); rig.limit = 35; rig.settings = OverdriveSettings(mode: .timeAttack, difficulty: level, isSmallRoom: small, allowsJump: jumps); rig.skill.blunders = clumsy
                let t = total(rig, seeds: 1...15)
                n += 15; faced += t.faced; hits += t.hits; unintended += t.unintended; seen.formUnion(t.patterns)
                if clumsy == 0 { unhurt += t.hits; #expect(Double(t.hits) <= 0.05 * Double(t.faced), "small \(small) jumps \(jumps) \(level): \(t.hits) of \(t.faced)") } else { #expect(t.hits > 8) }
            }
        }
        print("COURSES \(n): \(faced) obstacles, \(hits) hits, \(unintended) of them unintended, careful players hit \(unhurt) times, patterns \(seen.count)")
        #expect(seen == Set(Pattern.allCases))
    }

    @Test func shortLossesAreForgivenAndLongOnesPause() {
        var clean = Rig(); clean.settings.mode = .timeAttack; clean.limit = 60
        // Gone for a third of a second, every three seconds.
        var short = clean; short.spoil = { t, r in if t > 4, t.truncatingRemainder(dividingBy: 3) < 0.33 { r = [] } }
        let a = short.play()
        #expect(a.waits == 0); #expect(a.hits.count <= 1); #expect(a.run.scores[0]!.avoided > 10)
        // Gone for two seconds, twice.
        var long = clean; long.spoil = { t, r in if (10..<12).contains(t) || (25..<27).contains(t) { r = [] } }
        let b = long.play()
        #expect(b.waits == 2); #expect(b.hits.count <= 1); #expect(b.run.state == .running)
        // Gone for good: the game waits instead of taking lives.
        var gone = Rig(); gone.limit = 60; gone.spoil = { t, r in if t > 8 { r = [] } }
        let c = gone.play()
        #expect(!c.run.scores[0]!.isOut); #expect(c.waits == 1); #expect(!c.run.isOver)
    }

    @Test func hidingFromTheCameraEarnsNothing() {
        // Steps out of view just before every obstacle.
        var honest = Rig(); honest.settings.mode = .timeAttack; honest.limit = 60
        var cheat = honest; cheat.skill.pace = 0
        cheat.spoil = { t, r in if t > 4, t.truncatingRemainder(dividingBy: 2) < 1 { r = [] } }
        let a = honest.play().run.scores[0]!, b = cheat.play().run.scores[0]!
        print("HIDING honest \(a.score), hiding \(b.score)")
        #expect(b.score < a.score / 3)
    }

    @Test func aHiddenArmIsNeverHit() {
        var rig = Rig(); rig.settings.mode = .timeAttack; rig.skill.blunders = 0.3
        for seed in 1...4 as ClosedRange<UInt64> {
            rig.seed = seed
            rig.spoil = { _, r in for i in r.indices { r[i].joints[.leftWrist] = nil; r[i].joints[.leftElbow] = nil } }
            let o = rig.play()
            for case let .hit(part, _, _) in o.hits.map(\.kind) { #expect(![.leftForearm, .leftHand].contains(part)) }
        }
    }

    @Test func swappedOrderInTheCameraPictureChangesNothing() {
        var rig = Rig(); rig.settings = OverdriveSettings(mode: .versus, room: 1.0); rig.skill2 = .init(blunders: 0.4)
        rig.spoil = { t, r in if Int(t * 7) % 2 == 0 { r.reverse() } }
        for seed in 1...3 as ClosedRange<UInt64> { rig.seed = seed; let o = rig.play(); #expect(o.run.winner == 0); #expect(o.run.scores[0]!.hits == 0) }
    }

    @Test func everyModeEndsTheWayItShould() {
        var rig = Rig(); rig.limit = 200
        rig.settings.mode = .tutorial; let t = rig.play()
        #expect(t.run.isOver); #expect(t.run.lesson == OverdriveRun.lessons.count); #expect(t.seconds < 90)
        rig.settings.mode = .timeAttack; let a = rig.play()
        #expect(a.run.isOver); #expect(abs(a.run.played - 90) < 4)
        rig.settings.mode = .precision; let p = rig.play()
        #expect(p.run.isOver); #expect(p.run.scores[0]!.faced == OverdriveRun.precisionCount, "\(p.run.scores[0]!.faced)")
        rig.settings.mode = .endless; rig.limit = 150; rig.skill.blunders = 0.05; let e = rig.play()
        print("MODES tutorial \(Int(t.seconds)) s, precision \(p.run.scores[0]!.score), endless \(Int(e.seconds)) s, lives \(e.run.scores[0]!.lives ?? -1), hits \(e.hits.count)")
        #expect(e.run.scores[0]!.faced > 40)
        rig.settings = OverdriveSettings(mode: .coop, room: 1.0); rig.skill.blunders = 0.4; rig.skill2 = .init(blunders: 0.4); let c = rig.play()
        #expect(c.run.isOver); #expect(c.run.teamLives == 0); #expect(c.run.scores[0]!.hits + c.run.scores[1]!.hits == 5)
    }

    @Test func pauseStopsTimeAndNothingHitsAfterIt() {
        let run = OverdriveRun(settings: OverdriveSettings(), seed: 3, spaces: [0: PlayerSpace(home: Vec(0.89, 0.3), torso: 0.2)], now: 0)
        var d = Dodger(skill: .init(), seed: 3), rng = SeededRandom(3); let tracker = BodyTracker(); var now = 0.0
        func step(_ s: Double) { for _ in 0..<Int(s * 30) { now += 1 / 30; run.update(tracker.update([d.body(run, player: 0, now: now).rawPose(noise: 0.01, using: &rng)], time: now), now: now) } }
        step(8); run.pause(now: now); let at = run.time(at: now), hits = run.scores[0]!.hits
        step(20); #expect(run.state == .paused); #expect(abs(run.time(at: now) - at) < 0.05)
        run.resume(now: now); if case .countdown = run.state {} else { Issue.record("no countdown after a pause") }
        step(12); #expect(run.scores[0]!.hits == hits); #expect(run.time(at: now) > at + 5)
    }

    @Test func aFrozenCameraDoesNotSwallowObstacles() {
        let run = OverdriveRun(settings: OverdriveSettings(), seed: 3, spaces: [0: PlayerSpace(home: Vec(0.89, 0.3), torso: 0.2)], now: 0)
        var d = Dodger(skill: .init(), seed: 3), rng = SeededRandom(3); let tracker = BodyTracker(); var now = 0.0
        func step(_ s: Double) { for _ in 0..<Int(s * 30) { now += 1 / 30; run.update(tracker.update([d.body(run, player: 0, now: now).rawPose(noise: 0.01, using: &rng)], time: now), now: now) } }
        for _ in 0..<6 { step(5); let t = run.time(at: now); now += 3; #expect(run.time(at: now) - t < 0.3) }
        step(5); #expect(run.scores[0]!.hits <= 1); #expect(run.scores[0]!.faced > 5)
    }

    @Test func aSavedRoundPlaysBackTheSame() throws {
        let spaces = [0: PlayerSpace(home: Vec(0.89, 0.3), torso: 0.2)], settings = OverdriveSettings(mode: .classic)
        let run = OverdriveRun(settings: settings, seed: 12, spaces: spaces, now: 100)
        var log = OverdriveLog(settings: settings, seed: 12, spaces: spaces, start: 100, camera: "test")
        var d = Dodger(skill: .init(blunders: 0.2), seed: 12), rng = SeededRandom(3); let tracker = BodyTracker(); var now = 100.0
        for i in 0..<1500 where !run.isOver {
            now += 1 / 30
            if i == 400 { run.pause(now: now); log.note(.pause, now: now) }
            if i == 460 { run.resume(now: now); log.note(.resume, now: now) }
            let p = tracker.update([d.body(run, player: 0, now: now).rawPose(noise: 0.01, using: &rng)], time: now)
            log.add(p, now: now); run.update(p, now: now)
        }
        let data = try JSONEncoder().encode(log), back = try JSONDecoder().decode(OverdriveLog.self, from: data).replay()
        print("REPLAY \(data.count / 1024) KB, score \(run.scores[0]!.score) and \(back.scores[0]!.score)")
        #expect(back.scores[0]!.score == run.scores[0]!.score); #expect(back.scores[0]!.hits == run.scores[0]!.hits); #expect(run.scores[0]!.faced > 5)
    }
}
