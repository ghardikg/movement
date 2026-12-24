import Foundation
import simd
import Testing
@testable import MotionCore

private let dt = 1.0 / 60

private func body(_ x: Double = 0.9, torso: Double = 0.19) -> SyntheticBody { SyntheticBody(home: Vec(x, 0.35), torso: torso) }

@Suite struct TrackerTests {
    @Test func smoothsNoiseWhenStill() throws {
        var rng = SeededRandom(1)
        let tracker = BodyTracker(), b = body()
        let truth = b.joints()
        var raw = 0.0, out = 0.0
        for f in 0..<300 {
            let r = b.rawPose(noise: 0.03, using: &rng)
            let p = try #require(tracker.update([r], time: Double(f) * dt).first)
            guard f > 60 else { continue }
            raw += simd_length_squared(r.joints[.leftWrist]!.position - truth[.leftWrist]!)
            out += simd_length_squared(p.position(.leftWrist)! - truth[.leftWrist]!)
        }
        #expect(sqrt(out) < 0.6 * sqrt(raw))
    }

    @Test func fastHandLagsLessThanOneFrame() throws {
        var rng = SeededRandom(2)
        let tracker = BodyTracker()
        var lag: [Double] = []
        for f in 0..<240 {
            let t = Double(f) * dt
            var b = body()
            b.hands[.right] = Vec(1.0, 0.7 * sin(t * 12))
            let p = try #require(tracker.update([b.rawPose(noise: 0.01, using: &rng)], time: t).first)
            let speed = simd_length(p.joints[.rightWrist]!.velocity) / b.torso
            guard f > 60, speed > 5 else { continue }
            lag.append(simd_distance(p.position(.rightWrist)!, b.joints()[.rightWrist]!) / b.torso / speed)
        }
        #expect(lag.sorted()[lag.count / 2] < dt)
    }

    @Test func predictionBeatsShowingTheOldPosition() throws {
        var rng = SeededRandom(3)
        let tracker = BodyTracker()
        var stale = 0.0, ahead = 0.0
        func at(_ t: Double) -> SyntheticBody { var b = body(); b.hands[.right] = Vec(1.0, 0.7 * sin(t * 6)); return b }
        for f in 0..<300 {
            let t = Double(f) * dt
            let p = try #require(tracker.update([at(t).rawPose(noise: 0.01, using: &rng)], time: t).first)
            guard f > 60 else { continue }
            let truth = at(t + 0.04).joints()[.rightWrist]!
            stale += simd_distance(p.position(.rightWrist)!, truth)
            ahead += simd_distance(p.position(.rightWrist, at: t + 0.04)!, truth)
        }
        #expect(ahead < 0.8 * stale, "\(ahead) \(stale)")
    }

    @Test func predictionIsBounded() {
        var joints = JointMap<TrackedJoint>()
        joints[.leftWrist] = TrackedJoint(position: .zero, velocity: Vec(10, 0), confidence: 1, isInferred: false)
        let p = PlayerPose(id: 0, time: 0, joints: joints, torso: 0.2, isVisible: true)
        #expect(p.position(.leftWrist, at: 5)!.x < 0.5)
    }

    @Test func carriesAWristThroughBlurThenLetsGo() throws {
        var rng = SeededRandom(4)
        let tracker = BodyTracker(), b = body()
        for f in 0..<30 { _ = tracker.update([b.rawPose(using: &rng)], time: Double(f) * dt) }
        var r = b.rawPose(using: &rng)
        r.joints[.leftWrist] = nil
        var p = try #require(tracker.update([r], time: 30 * dt).first)
        #expect(p.joints[.leftWrist]?.isInferred == true)
        for f in 31..<45 { p = try #require(tracker.update([r], time: Double(f) * dt).first) }
        #expect(p.joints[.leftWrist] == nil)
    }

    @Test func ignoresOneFrameGlitch() throws {
        var rng = SeededRandom(5)
        let tracker = BodyTracker(), b = body()
        for f in 0..<30 { _ = tracker.update([b.rawPose(using: &rng)], time: Double(f) * dt) }
        var r = b.rawPose(using: &rng)
        r.joints[.leftWrist]!.position += Vec(0.8 * b.torso, 0.3 * b.torso)
        let p = try #require(tracker.update([r], time: 30 * dt).first)
        #expect(simd_distance(p.position(.leftWrist)!, b.joints()[.leftWrist]!) < 0.05 * b.torso)
    }

    @Test func undoesLeftRightFlip() throws {
        var rng = SeededRandom(6)
        let tracker = BodyTracker(), b = body()
        for f in 0..<40 {
            var r = b.rawPose(noise: 0.01, using: &rng)
            if (25..<32).contains(f) {
                (r.joints[.leftWrist], r.joints[.rightWrist]) = (r.joints[.rightWrist], r.joints[.leftWrist])
                (r.joints[.leftElbow], r.joints[.rightElbow]) = (r.joints[.rightElbow], r.joints[.leftElbow])
            }
            let p = try #require(tracker.update([r], time: Double(f) * dt).first)
            #expect(simd_distance(p.position(.leftWrist)!, b.joints()[.leftWrist]!) < 0.1 * b.torso)
        }
    }

    /// Two people walk through each other, one hides the other for a moment, and detections arrive shuffled.
    @Test(arguments: [true, false]) func keepsIdentityWhenCrossing(hasColour: Bool) throws {
        var rng = SeededRandom(7)
        let tracker = BodyTracker()
        func x(_ i: Int, _ t: Double) -> Double { 0.9 + (i == 0 ? -1 : 1) * 0.45 * cos(t * 1.2) }
        var ids: [Int] = []
        for f in 0..<Int(5.0 / dt) {
            let t = Double(f) * dt
            var raws = (0..<2).map { i -> RawPose in
                var r = body(x(i, t), torso: i == 0 ? 0.19 : 0.17).rawPose(noise: 0.02, using: &rng)
                if hasColour { r.signature = i == 0 ? SIMD3(0.4, 0.4, 0.7) : SIMD3(0.4, 0.45, 0.4) }
                return r
            }
            let hidden = abs(x(0, t) - x(1, t)) < 0.1
            if hidden { raws.removeLast() }
            raws.shuffle(using: &rng)
            let poses = tracker.update(raws, time: t)
            if f == 10 {
                tracker.lock()
                ids = (0..<2).map { i in poses.min { abs($0.position(.neck)!.x - x(i, t)) < abs($1.position(.neck)!.x - x(i, t)) }!.id }
                #expect(Set(ids).count == 2)
            }
            guard f > 10, abs(x(0, t) - x(1, t)) > 0.35 else { continue }
            for i in 0..<2 {
                let p = try #require(poses.first { $0.id == ids[i] }?.position(.neck))
                #expect(abs(p.x - x(i, t)) < 0.1)
            }
        }
    }

    @Test func lockedPlayerComesBackAndStrangerDoesNotTakeTheSlot() throws {
        var rng = SeededRandom(8)
        let tracker = BodyTracker()
        let red = SIMD3(0.4, 0.4, 0.75), blue = SIMD3(0.4, 0.75, 0.4)
        func raw(_ x: Double, _ c: SIMD3<Double>) -> RawPose { var r = body(x).rawPose(noise: 0.01, using: &rng); r.signature = c; return r }
        var t = 0.0
        for _ in 0..<60 { _ = tracker.update([raw(0.9, red)], time: t); t += dt }
        tracker.lock()
        for _ in 0..<90 { _ = tracker.update([], time: t); t += dt }
        for _ in 0..<30 {
            let p = tracker.update([raw(0.7, blue)], time: t); t += dt
            #expect(p.count == 1 && !p[0].isVisible)
        }
        let back = tracker.update([raw(0.7, blue), raw(1.3, red)], time: t)
        #expect(back.count == 1 && back[0].isVisible)
        #expect(abs(back[0].position(.neck)!.x - 1.3) < 0.05)
    }
}

@Suite struct MoveTests {
    /// Runs a scripted motion through tracker and move detector, with detector-like noise.
    private func states(seconds: Double, _ change: (inout SyntheticBody, Double) -> Void) -> [BodyState] {
        var rng = SeededRandom(9)
        let tracker = BodyTracker(), moves = MoveDetector()
        var t = 0.0
        while moves.baseline == nil, t < 5 {
            _ = moves.calibrate(tracker.update([body().rawPose(noise: 0.02, using: &rng)], time: t)[0]); t += dt
        }
        let start = t
        var out: [BodyState] = []
        while t - start < seconds {
            var b = body()
            change(&b, t - start)
            out.append(moves.update(tracker.update([b.rawPose(noise: 0.02, using: &rng)], time: t)[0]))
            t += dt
        }
        return out
    }

    @Test func seesAJumpOnce() {
        let s = states(seconds: 2) { b, t in b.jump = max(0, 0.45 * sin(min(max(t - 0.5, 0) / 0.45, 1) * .pi)) }
        let starts = zip(s, s.dropFirst()).count { !$0.isJumping && $1.isJumping }
        #expect(starts == 1)
        #expect(!s.contains { $0.isDucking })
    }

    @Test func seesADuck() {
        let s = states(seconds: 2) { b, t in b.squat = t > 0.5 && t < 1.3 ? 0.6 : 0 }
        #expect(zip(s, s.dropFirst()).count { !$0.isDucking && $1.isDucking } == 1)
        #expect(!s.contains { $0.isJumping })
    }

    @Test func raisingArmsIsNotAJump() {
        let s = states(seconds: 2) { b, t in
            if t > 0.4 { b.hands = [.left: Vec(-0.5, 1.1), .right: Vec(0.5, 1.1)] }
        }
        #expect(!s.contains { $0.isJumping })
        #expect(s.last!.handsUp)
    }

    @Test func walkingCloserIsNotAJump() {
        let s = states(seconds: 5) { b, t in
            b.torso = 0.19 * (1 + 0.06 * t); b.home.y = 0.35 - 0.012 * t
        }
        #expect(!s.contains { $0.isJumping || $0.isDucking })
    }

    @Test func leanHasADirection() {
        let s = states(seconds: 1.5) { b, t in b.shift = min(t, 0.6) }
        #expect(s.last!.shift > 0.45)
    }
}

@Suite struct MetricsTests {
    @Test func measuresJitterAndRecovery() throws {
        var rng = SeededRandom(10)
        let tracker = BodyTracker(), metrics = TrackingMetrics()
        tracker.config.forgetAfter = 5
        for f in 0..<600 {
            let t = Double(f) * dt
            let raw = (300..<348).contains(f) ? [] : [body().rawPose(noise: 0.02, using: &rng)]
            metrics.add(raw: raw, players: tracker.update(raw, time: t), time: t, inference: 0.006, latency: 0.02)
        }
        let r = metrics.report()
        #expect(abs(r.framesPerSecond - 60) < 1)
        #expect(abs(r.inferenceMedian - 6) < 0.01)
        // Noise of 0.02 on each axis is 28 thousandths in length.
        #expect(abs(try #require(r.rawJitter) - 28) < 6)
        #expect(try #require(r.trackedJitter) < 0.5 * r.rawJitter!)
        #expect(r.losses == 1 && r.recoveries == 1)
        #expect(try #require(r.recoveryMedian) < 0.8)
    }
}
