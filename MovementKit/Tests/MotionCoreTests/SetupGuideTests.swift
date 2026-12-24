import Foundation
import simd
import Testing
@testable import MotionCore

private let aspect = 16.0 / 9

/// A standing puppet whose whole body covers `height` of the picture, with its crown at `top`.
private func stand(_ x: Double = aspect / 2, height: Double = 0.7, top: Double = 0.15, id: Int = 0, hide: Set<Joint> = []) -> PlayerPose {
    let torso = height / 3.57
    var joints = JointMap<TrackedJoint>()
    let truth = SyntheticBody(home: Vec(x, top + 0.77 * torso), torso: torso).joints()
    for j in Joint.allCases where !hide.contains(j) {
        guard let p = truth[j], p.y <= 1, p.y >= 0 else { continue }
        joints[j] = TrackedJoint(position: p, velocity: .zero, confidence: 0.8, isInferred: false)
    }
    return PlayerPose(id: id, time: 0, joints: joints, torso: torso, isVisible: true)
}

private func guide(_ poses: PlayerPose..., players: Int = 1, light: Double? = 0.4, tilt: Double? = nil, view: Double? = nil) -> SetupGuide {
    SetupGuide(poses: poses, aspect: aspect, light: light, players: players, fieldOfView: view, tilt: tilt)
}

@Suite struct SetupGuideTests {
    @Test func aGoodSpotIsReady() {
        let g = guide(stand())
        #expect(g.isReady && g.instruction == "Ready to play")
        #expect(g.checks.map(\.kind) == SetupGuide.Kind.allCases && g.checks.allSatisfy { $0.state == .ok }, "\(g.checks)")
    }

    @Test(arguments: [(0.95, 0.0, "Step back", false), (0.84, 0.08, "Step back slightly", true), (0.61, 0.2, "Ready to play", true), (0.79, 0.1, "Ready to play", true),
                      (0.5, 0.25, "Step closer slightly", true), (0.4, 0.3, "Step closer", false)])
    func distance(height: Double, top: Double, says: String, ready: Bool) {
        let g = guide(stand(height: height, top: top))
        #expect(g.instruction == says && g.isReady == ready, "\(g.checks)")
    }

    @Test func leftAndRightAreThePlayersOwnInTheMirror() {
        #expect(guide(stand(1.3)).instruction == "Move left")
        #expect(guide(stand(0.45)).instruction == "Move right")
        #expect(guide(stand(1.3)).isReady)
        #expect(!guide(stand(1.65)).isReady && guide(stand(1.65)).instruction == "Move left")
    }

    @Test func aBadlyAimedCamera() {
        #expect(guide(stand(top: -0.08)).instruction == "Tilt the camera up")
        #expect(guide(stand(top: 0.36)).instruction == "Tilt the camera down")
        #expect(!guide(stand(top: 0.36)).isReady && guide(stand(top: 0.36))[.feet] == .bad)
        #expect(guide(stand(), tilt: 30).instruction == "Tilt the camera down")
        #expect(guide(stand(), tilt: -30).instruction == "Tilt the camera up")
        #expect(guide(stand(), tilt: 30).isReady && guide(stand(), tilt: 10).instruction == "Ready to play")
    }

    @Test func feet() {
        #expect(guide(stand(height: 0.86, top: 0.09, hide: [.leftAnkle, .rightAnkle])).instruction == "Your feet are outside the frame")
        #expect(guide(stand(hide: [.leftAnkle, .rightAnkle])).instruction == "Your feet are hidden")
        #expect(guide(stand(hide: [.leftAnkle])).isReady)
    }

    @Test func light() {
        #expect(guide(stand(), light: 0.03).instruction == "Turn on a light" && !guide(stand(), light: 0.03).isReady)
        #expect(guide(light: 0.03).instruction == "Turn on a light")
        #expect(guide(stand(), light: 0.12).isReady && guide(stand(), light: nil).instruction == "Ready to play")
    }

    @Test func nobodyThere() {
        var gone = stand(); gone.isVisible = false
        for g in [guide(), guide(gone)] {
            #expect(!g.isReady && g.instruction == "Stand where the camera can see you" && g.zones.count == 1)
        }
    }

    @Test func twoPlayers() {
        #expect(guide(stand(0.45), players: 2).instruction == "Waiting for player 2")
        #expect(guide(stand(0.45, id: 1), players: 2).instruction == "Waiting for player 1")
        #expect(guide(stand(0.45), stand(1.33, id: 1), players: 2).isReady)
        // Sides follow where they stand, not who they are.
        #expect(guide(stand(0.45, id: 1), stand(1.33), players: 2).instruction == "Ready to play")
        let crowded = guide(stand(0.45), stand(0.85, id: 1), players: 2)
        #expect(crowded.instruction == "Player 2: Move right" && !crowded.isReady)
    }

    @Test(arguments: [16.0 / 9, 4.0 / 3, 1, 9.0 / 16]) func zonesNeverOverlap(aspect: Double) {
        for n in 1...2 {
            let z = SetupGuide(poses: [], aspect: aspect, light: nil, players: n).zones
            #expect(z.count == n && z[0].min.x >= 0 && z[n - 1].max.x <= aspect)
            if n == 2 { #expect(z[0].max.x < z[1].min.x) }
        }
    }

    @Test func distanceInMetres() throws {
        let d = try #require(guide(stand(), view: 100).distances[0])
        #expect(d > 1.5 && d < 2.5, "\(d)")
        #expect(guide(stand()).distances.isEmpty)
    }
}

@Suite struct SetupGuideSmootherTests {
    private let good = guide(stand()), far = guide(stand(height: 0.4, top: 0.3)), near = guide(stand(height: 0.95, top: 0))

    @Test func instructionsWaitAndReadinessWaitsLonger() {
        var s = SetupGuideSmoother()
        #expect(s.update(far, at: 0).instruction == "Step closer")
        #expect(s.update(near, at: 0.3).instruction == "Step closer")
        #expect(s.update(near, at: 0.45).instruction == "Step back")
        #expect(s.update(good, at: 1).instruction == "Step back")
        let almost = s.update(good, at: 1.9)
        #expect(!almost.isReady && almost.instruction == "Step back")
        let done = s.update(good, at: 2)
        #expect(done.isReady && done.instruction == "Ready to play")
    }

    @Test func flickerIsNotShown() {
        var s = SetupGuideSmoother()
        for i in 0...60 { _ = s.update(good, at: Double(i) / 30) }
        for i in 61..<300 {
            let g = s.update(i % 5 == 0 ? good : far, at: Double(i) / 30)
            #expect(g.isReady && g.instruction == "Ready to play")
        }
        let gone = s.update(far, at: 11)
        #expect(!gone.isReady && gone.instruction == "Step closer")
    }

    @Test func readinessNeedsAWholeSecond() {
        var s = SetupGuideSmoother()
        for i in 0..<300 { #expect(!s.update(i % 25 == 0 ? far : good, at: Double(i) / 30).isReady) }
    }

    @Test func anotherClockStartsOver() {
        var s = SetupGuideSmoother()
        for i in 0...60 { _ = s.update(good, at: 100 + Double(i) / 30) }
        let g = s.update(good, at: 1)
        #expect(!g.isReady && g.instruction == "Hold still")
    }
}
