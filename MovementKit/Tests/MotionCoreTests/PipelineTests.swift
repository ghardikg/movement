import Foundation
import simd
import Testing
@testable import MotionCore

/// Plays a scripted body through tracker and move detector at a given frame rate.
private func run(fps: Double, seconds: Double, noise: Double = 0.02, seed: UInt64 = 21, drop: Double = 0,
                 _ change: (inout SyntheticBody, Double) -> Void) -> [BodyState] {
    var rng = SeededRandom(seed)
    let tracker = BodyTracker(), moves = MoveDetector()
    var t = 0.0, out: [BodyState] = []
    func pose(_ s: Double?) -> PlayerPose {
        var b = SyntheticBody(home: Vec(0.9, 0.35), torso: 0.19)
        b.hands = [.left: Vec(-0.5, -0.2), .right: Vec(0.5, -0.2)]
        if let s { change(&b, s) }
        var r = b.rawPose(noise: noise, using: &rng)
        for w in [Joint.leftWrist, .rightWrist] where Double.random(in: 0...1, using: &rng) < drop { r.joints[w] = nil }
        return tracker.update([r], time: t)[0]
    }
    while moves.baseline == nil, t < 5 { _ = moves.calibrate(pose(nil)); t += 1 / fps }
    let start = t
    while t - start < seconds { out.append(moves.update(pose(t - start))); t += 1 / fps }
    return out
}

/// Out and back in 0.36 s, every 0.9 s.
private func jab(_ t: Double) -> Double { let k = t.truncatingRemainder(dividingBy: 0.9); return k < 0.36 ? sin(k / 0.36 * .pi) : 0 }

@Suite struct StrikeTests {
    @Test(arguments: [30.0, 60.0]) func countsEveryPunchOnce(fps: Double) {
        let s = run(fps: fps, seconds: 9, drop: 0.08) { b, t in b.hands[.right] = Vec(0.5 + 0.65 * jab(t), -0.2 + 0.7 * jab(t)) }
        // Going out and coming back may each look like a strike, but never more, and never the other hand.
        let right = s.count { $0.strikes.contains(.right) }
        #expect(right >= 10 && right <= 20, "\(right)")
        #expect(!s.contains { $0.strikes.contains(.left) })
    }

    @Test(arguments: [30.0, 60.0]) func standingLeaningAndSlowHandsAreNotPunches(fps: Double) {
        #expect(!run(fps: fps, seconds: 10, noise: 0.03) { _, _ in }.contains { !$0.strikes.isEmpty })
        let lean = run(fps: fps, seconds: 6) { b, t in
            b.shift = 0.6 * sin(t * 4); for s in Side.allCases { b.hands[s]!.x += b.shift }
        }
        #expect(!lean.contains { !$0.strikes.isEmpty })
        #expect(!run(fps: fps, seconds: 6) { b, t in b.hands[.right] = Vec(0.8, 0.5 * sin(t * 2)) }.contains { !$0.strikes.isEmpty })
    }

    @Test func aHandThatJustAppearedCannotScore() {
        let moves = MoveDetector()
        var rng = SeededRandom(3), t = 0.0
        let tracker = BodyTracker(), b = SyntheticBody(home: Vec(0.9, 0.35), torso: 0.19)
        while moves.baseline == nil { _ = moves.calibrate(tracker.update([b.rawPose(using: &rng)], time: t)[0]); t += 1.0 / 60 }
        var hidden = b.rawPose(using: &rng)
        hidden.joints[.rightWrist] = nil
        for _ in 0..<30 { _ = moves.update(tracker.update([hidden], time: t)[0]); t += 1.0 / 60 }
        let s = moves.update(tracker.update([b.rawPose(using: &rng)], time: t)[0])
        #expect(s.handReliable[.right] == false)
    }

    @Test func tiptoesAreNotAJump() {
        #expect(!run(fps: 60, seconds: 4) { b, t in b.jump = 0.24 * min(1, t / 1.5) }.contains { $0.isJumping })
    }
}

@Suite struct PlumbingTests {
    @Test func flashTestFindsTheDelay() throws {
        var rng = SeededRandom(4)
        let flashes = FlashTest.schedule(seed: 5)
        for delay in [0.03, 0.12, 0.25] {
            let light = stride(from: 0.0, to: 12, by: 1.0 / 60).map { t -> (time: Double, value: Double) in
                let on = flashes.contains { t >= $0 + delay && t < $0 + delay + FlashTest.flashLength }
                return (t, (on ? 0.6 : 0.3) + Double.random(in: -0.01...0.01, using: &rng))
            }
            let r = try #require(FlashTest.measure(flashes: flashes, light: light))
            #expect(abs(r.delay - delay) < 0.012 && r.seen == 10)
        }
    }

    @Test func flashTestRefusesToGuess() {
        var rng = SeededRandom(6)
        let flashes = FlashTest.schedule(seed: 5)
        let steady = (0..<700).map { (time: Double($0) / 60, value: 0.4 + Double.random(in: -0.01...0.01, using: &rng)) }
        #expect(FlashTest.measure(flashes: flashes, light: steady) == nil)
        let random = (0..<700).map { (time: Double($0) / 60, value: Double.random(in: 0...1, using: &rng)) }
        #expect(FlashTest.measure(flashes: flashes, light: random).map { $0.seen < 10 || $0.spread > 0 } ?? true)
    }

    @Test func bodyPacketSurvivesTheNetwork() throws {
        var rng = SeededRandom(7)
        var pose = SyntheticBody(home: Vec(0.9, 0.35), torso: 0.19).rawPose(noise: 0.01, using: &rng)
        pose.signature = SIMD3(0.4, 0.5, 0.6)
        pose.joints[.leftWrist] = nil
        let s = BodySample(time: 1234.5, bodies: [pose, pose], cameraDelay: 0.0171, inference: 0.0063, light: 0.5)
        let d = BodyPacket(sentAt: 1234.53, aspect: 16.0 / 9, samples: [s, s]).encoded()
        #expect(d.count < 500)
        let back = try #require(BodyPacket(d))
        #expect(back.sentAt == 1234.53 && back.samples.count == 2 && back.samples[1].bodies.count == 2)
        #expect(abs(back.samples[0].cameraDelay - 0.0171) < 1e-4)
        let p = back.samples[1].bodies[1]
        #expect(p.joints[.leftWrist] == nil)
        for j in Joint.allCases { if let a = pose.joints[j] { #expect(simd_distance(a.position, p.joints[j]!.position) < 2e-4) } }
        for n in 0..<d.count { #expect(BodyPacket(d.prefix(n)) == nil) }
        for _ in 0..<2000 { var bad = d; bad[Int.random(in: 0..<bad.count, using: &rng)] = .random(in: 0...255, using: &rng); _ = BodyPacket(bad) }
    }

    @Test func latencyKeepsStagesApart() throws {
        let l = LatencyTracker()
        for i in 0..<300 { l.add(.camera, 0.02, at: Double(i) / 60); l.add(.inference, i % 10 == 0 ? 0.03 : 0.006, at: Double(i) / 60) }
        #expect(try abs(#require(l.timing(.camera, at: 5)).median - 20) < 0.01)
        #expect(try abs(#require(l.timing(.inference, at: 5)).median - 6) < 0.01)
        #expect(try #require(l.timing(.inference, at: 5)).worst > 25)
        #expect(l.timing(.network, at: 5) == nil)
    }
}
