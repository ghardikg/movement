import Arena
import Foundation
import MotionCore
import simd
import Testing

@Suite struct SpaceTests {
    static let screens = [Vec(1920, 1080), Vec(3840, 2160), Vec(1280, 800), Vec(2556, 1179), Vec(1024, 768), Vec(2560, 1080)]

    @Test func everythingLandsOnTheSamePixelAsThePicture() {
        // A body found at a spot in the camera's picture must be drawn on that very spot of the picture, on every
        // screen, in the middle, at the edges and in the corners.
        for size in Self.screens { for aspect in [16.0 / 9, 4.0 / 3, 9.0 / 16] { for fit in ScreenMap.Fit.allCases { for mirrored in [true, false] {
            let map = ScreenMap(aspect: aspect, size: size, fit: fit, isMirrored: mirrored)
            for x in [0.0, 0.03, 0.5, 0.97, 1] { for y in [0.0, 0.03, 0.5, 0.97, 1] {
                let onScreen = map.point(.mirrored(x: x, y: y, aspect: aspect))
                #expect(simd_distance(map.picture(onScreen), Vec(x, y)) < 1e-9)
                #expect(simd_distance(map.camera(onScreen), .mirrored(x: x, y: y, aspect: aspect)) < 1e-9)
            } }
        } } } }
    }

    @Test func mirroringPutsYourRightHandOnTheRight() {
        // Facing the camera, the right hand is on the left of the unmirrored picture.
        let hand = Vec.mirrored(x: 0.2, y: 0.5, aspect: 16.0 / 9)
        #expect(ScreenMap(aspect: 16.0 / 9, size: Vec(1920, 1080)).point(hand).x > 960)
        #expect(ScreenMap(aspect: 16.0 / 9, size: Vec(1920, 1080), isMirrored: false).point(hand).x < 960)
    }

    @Test func neverStretchesAndCropsLittle() {
        for size in Self.screens { for aspect in [16.0 / 9, 4.0 / 3] {
            let whole = ScreenMap(aspect: aspect, size: size), fill = ScreenMap(aspect: aspect, size: size, fit: .fill)
            for m in [whole, fill] {
                let a = m.point(Vec(0.2, 0.2)), b = m.point(Vec(0.4, 0.4))
                #expect(abs(abs(b.x - a.x) - abs(b.y - a.y)) < 1e-9)
            }
            #expect(whole.origin.x >= -1e-9 && whole.origin.y >= -1e-9)
            let shown = min(size.x / fill.scale / aspect, size.y / fill.scale)
            #expect(shown > 0.879)
        } }
    }

    @Test func depthZeroIsExactlyTheCollisionPlane() {
        let eye = Eye(aspect: 16.0 / 9, fieldOfView: 104)
        for p in [Vec(0, 0), Vec(1.7, 0.98), Vec(0.89, 0.5)] { #expect(simd_distance(eye.project(SIMD3(p.x, p.y, 0)), p) < 1e-12) }
        // Farther things shrink toward the middle and closer ones grow.
        #expect(eye.size(at: 3) < 0.4); #expect(eye.size(at: -0.3) > 1)
        let space = PlayerSpace(home: Vec(0.7, 0.3), torso: 0.2)
        #expect(simd_distance(space.own(space.camera(Vec(0.4, -1.1))), Vec(0.4, -1.1)) < 1e-12)
    }
}

@Suite struct ShapeTests {
    @Test func gaps() {
        #expect(abs(Shape.circle(.zero, 1).gap(to: .circle(Vec(3, 0), 1)) - 1) < 1e-9)
        #expect(abs(Shape.capsule(Vec(-1, 0), Vec(1, 0), 0.1).gap(to: .box(Vec(0, 1), half: Vec(0.2, 0.2), corner: 0.05)) - 0.7) < 1e-9)
        #expect(Shape.box(.zero, half: Vec(1, 1)).gap(to: .circle(.zero, 0.1)) < -1)
        #expect(Shape.capsule(Vec(-1, -1), Vec(1, 1), 0).gap(to: .capsule(Vec(-1, 1), Vec(1, -1), 0)) <= 0)
        // Turned by 45 degrees a square reaches further.
        #expect(Shape.box(.zero, half: Vec(1, 1), angle: .pi / 4).gap(to: .circle(Vec(1.3, 0), 0.05)) < 0)
        #expect(Shape.box(.zero, half: Vec(1, 1)).gap(to: .circle(Vec(1.3, 0), 0.05)) > 0)
    }
}

struct Block: Moving {
    var at: Vec, half: Vec, arrival = 1.0, speed = 6.0, depth = 0.15
    func solids(at t: Double) -> [Solid] { [Solid(center: SIMD3(at.x, at.y, depth - speed * (t - arrival)), half: SIMD3(half.x, half.y, depth))] }
}

@Suite struct ContactTests {
    /// Runs a body past a block at the camera's rate.
    static func run(_ block: Block, fps: Double = 30, body: (Double) -> Body?) -> (hit: ContactTracker.Hit?, tracker: ContactTracker) {
        var t = ContactTracker(), last: Body?, before = 0.0
        for i in 1...Int(2 * fps) {
            let now = Double(i) / fps
            if let b = body(now) { if let h = t.update(block, from: last, to: b, start: before, end: now) { return (h, t) }; last = b } else { last = nil }
            before = now
        }
        return (nil, t)
    }

    @Test func everyPartCanBeHitAndIsNamed() {
        let b = Stance(arms: .wide).body()
        for p in b.parts where ![.neck, .leftHand, .rightHand].contains(p.part) {
            let c = p.shape.points.reduce(.zero, +) / Double(p.shape.points.count)
            let r = Self.run(Block(at: c, half: Vec(0.1, 0.1))) { _ in b }
            #expect(r.hit != nil, "\(p.part)")
            #expect(r.hit.map { b[$0.part]!.shape.gap(to: .box(c, half: Vec(0.1, 0.1))) < 0 } ?? false)
        }
    }

    @Test func onlyAtTheRightDepth() {
        // The block covers the chest, but the player steps aside before it arrives and comes back after it has gone.
        let r = Self.run(Block(at: Vec(0, -0.4), half: Vec(0.2, 0.2))) { t in Stance(step: abs(t - 1) < 0.2 ? 1.2 : 0).body() }
        #expect(r.hit == nil); #expect(r.tracker.crossing > 0)
    }

    @Test func fastBlocksCannotSkipThrough() {
        for fps in [15.0, 24, 30, 60] { for offset in stride(from: 0, to: 0.06, by: 0.013) {
            let r = Self.run(Block(at: Vec(0, -0.4), half: Vec(0.3, 0.3), arrival: 1 + offset, speed: 11), fps: fps) { _ in Stance().body() }
            #expect(r.hit != nil, "\(fps) \(offset)")
        } }
    }

    @Test func grazesAreForgivenAndMeasured() {
        let b = Stance().body(), edge = b.parts.map { -$0.shape.gap(to: .box(Vec(1.2, -0.95), half: Vec(0.7, 0.1))) }.max()!
        // Shift the block so that it overlaps by 0.03.
        let shift = edge - 0.03
        let graze = Self.run(Block(at: Vec(1.2 + shift, -0.95), half: Vec(0.7, 0.1))) { _ in b }
        #expect(graze.hit == nil); #expect(graze.tracker.closest < 0); #expect(graze.tracker.rejections.values.contains(.forgiven))
        let near = Self.run(Block(at: Vec(1.5, 0), half: Vec(0.2, 0.2))) { _ in b }
        #expect(near.hit == nil && near.tracker.closest > 0.3)
    }

    @Test func guessedPartsAreNeverHit() {
        var pose = PlayerPose(id: 0, time: 0, joints: JointMap(), torso: 0.2, isVisible: true)
        let space = PlayerSpace(home: Vec(0.9, 0.3), torso: 0.2), j = Stance(arms: .wide).puppet(home: Vec(0.9, 0.3), torso: 0.2).joints()
        for k in Joint.allCases { pose.joints[k] = TrackedJoint(position: j[k]!, velocity: .zero, confidence: 0.8, isInferred: k == .leftWrist || k == .leftElbow) }
        let b = Body(pose, in: space)
        let hand = b[.leftHand]!.shape.points[0]
        let r = Self.run(Block(at: hand, half: Vec(0.1, 0.1))) { _ in b }
        #expect(r.hit == nil); #expect(r.tracker.rejections[.leftHand] == .notSeen)
        // The other hand, really seen, does get hit.
        #expect(Self.run(Block(at: Vec(-hand.x, hand.y), half: Vec(0.1, 0.1))) { _ in b }.hit != nil)
    }

    @Test func lostTrackingIsNoHitAndNoCertainty() {
        let r = Self.run(Block(at: Vec(0, -0.4), half: Vec(0.3, 0.3))) { t in abs(t - 1) < 0.35 ? nil : Stance().body() }
        #expect(r.hit == nil); #expect(r.tracker.certainty < 0.5)
    }

    @Test func oneBadFrameDoesNotHurt() {
        // A single glitch throws the arm out sideways for one frame.
        let calm = Stance(arms: .tucked).body(), glitch = Stance(arms: .wide).body()
        let block = Block(at: Vec(-1.42, 0.02), half: Vec(0.12, 0.12), depth: 0.3)
        let r = Self.run(block, fps: 60) { t in abs(t - 1.05) < 0.008 ? glitch : calm }
        #expect(r.hit == nil)
    }
}
