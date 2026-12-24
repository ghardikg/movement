import Arena
import Foundation
import MotionCore
import simd
import Testing
@testable import GameCore

/// Plays whole games with puppets, through the real tracker, at a camera's rate.
struct Rig {
    var settings = OverdriveSettings()
    var skill = Dodger.Skill()
    var skill2: Dodger.Skill?
    var seed: UInt64 = 1
    var fps = 30.0
    var noise = 0.012
    var limit = 120.0
    /// Changes what the camera sees at a host time.
    var spoil: (Double, inout [RawPose]) -> Void = { _, _ in }

    struct Outcome { var run: OverdriveRun; var hits: [OverdriveEvent]; var dodger: Dodger; var passed: [(Int, Passing)]; var seconds: Double; var waits: Int }

    func play() -> Outcome {
        let two = settings.mode.players == 2
        let spaces = two ? [0: PlayerSpace(home: Vec(0.48, 0.3), torso: 0.19), 1: PlayerSpace(home: Vec(1.3, 0.3), torso: 0.19)] : [0: PlayerSpace(home: Vec(0.89, 0.3), torso: 0.2)]
        let run = OverdriveRun(settings: settings, seed: seed, spaces: spaces, now: 0)
        let tracker = BodyTracker(); tracker.config.maxPlayers = spaces.count
        var dodgers = [Dodger(skill: skill, seed: seed), Dodger(skill: skill2 ?? skill, seed: seed + 77)], rng = SeededRandom(seed)
        var out: [OverdriveEvent] = [], passed: [(Int, Passing)] = [], top = -1, now = 0.0, waits = 0, was = run.state
        while now < limit, !run.isOver {
            now += 1 / fps
            var raws = spaces.keys.sorted().map { dodgers[$0].body(run, player: $0, now: now).rawPose(noise: noise, using: &rng) }
            spoil(now, &raws)
            run.update(tracker.update(raws, time: now), now: now)
            if case .waiting = run.state, was != run.state { waits += 1 }
            was = run.state
            for e in run.events where e.id > top {
                top = e.id
                if case .hit = e.kind { out.append(e) }
                if case let .passed(p, _) = e.kind { passed.append((e.obstacle, p)) }
            }
        }
        return Outcome(run: run, hits: out, dodger: dodgers[0], passed: passed, seconds: now, waits: waits)
    }
}

@Suite struct OverdriveTests {
    @Test func aGoodPlayerSurvivesAndAClumsyOneDoesNot() {
        var good = 0, faced = 0, clumsyHits = 0, clumsyFaced = 0, wrong = 0
        for seed in 1...8 as ClosedRange<UInt64> {
            var rig = Rig(); rig.seed = seed; rig.settings.mode = .timeAttack
            let a = rig.play(), s = a.run.scores[0]!
            good += s.avoided; faced += s.faced
            rig.skill.blunders = 0.35
            let b = rig.play()
            clumsyHits += b.run.scores[0]!.hits; clumsyFaced += b.run.scores[0]!.faced
            // Hits must come from the obstacles it ran into, not from others.
            wrong += b.hits.count { !b.dodger.blundered.contains($0.obstacle) }
        }
        print("OVERDRIVE good \(good)/\(faced), clumsy hits \(clumsyHits)/\(clumsyFaced), hits it did not intend \(wrong)")
        #expect(faced > 150)
        #expect(Double(good) / Double(faced) > 0.96)
        #expect(clumsyHits > 40); #expect(wrong < clumsyHits / 8)
        var rig = Rig(); rig.skill.blunders = 0.4
        #expect(rig.play().run.scores[0]!.isOut)
    }

    @Test func doingNothingIsAlwaysHit() {
        // Standing still must never survive, or the obstacles would be decoration.
        for seed in 1...5 as ClosedRange<UInt64> {
            var rig = Rig(); rig.seed = seed; rig.skill.pace = 0
            let r = rig.play()
            #expect(r.run.scores[0]!.isOut); #expect(r.seconds < 40)
        }
    }
}
@Suite struct MatchTests {
    @Test func theClumsyPlayerLosesTheMatch() {
        for seed in 1...4 as ClosedRange<UInt64> {
            var rig = Rig(); rig.seed = seed; rig.settings = OverdriveSettings(mode: .versus, room: 1.0); rig.skill2 = .init(blunders: 0.4)
            let r = rig.play()
            print("MATCH", r.seconds, r.run.scores[0]!.hits, r.run.scores[1]!.hits)
            #expect(r.run.winner == 0); #expect(r.run.scores[1]!.isOut); #expect(r.run.scores[0]!.hits == 0)
        }
    }
}
