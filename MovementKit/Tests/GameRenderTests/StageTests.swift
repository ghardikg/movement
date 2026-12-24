import Arena
import CoreGraphics
import CoreVideo
import Foundation
import GameCore
import MotionCore
import simd
import Testing
@testable import GameRender

@Suite struct StageTests {
    /// Middle of the pixels that pass a test, in pixels from the top left.
    static func center(_ px: [UInt8], _ w: Int, _ h: Int, _ isIt: (Int, Int, Int) -> Bool) -> (at: Vec, count: Int) {
        var sum = Vec.zero, n = 0
        for y in 0..<h { for x in 0..<w { let i = (y * w + x) * 4; if isIt(Int(px[i + 2]), Int(px[i + 1]), Int(px[i])) { sum += Vec(Double(x) + 0.5, Double(y) + 0.5); n += 1 } } }
        return (n == 0 ? Vec(-1, -1) : sum / Double(n), n)
    }

    @Test func thePictureAndTheGraphicsMeetOnTheSamePixels() throws {
        // A green dot painted on the filmed wrist has to appear where the game thinks the wrist is, and a red disc the
        // game draws for that wrist has to cover it. In the middle, near the edges, and on differently shaped screens.
        let r = try #require(StageRenderer.shared), cam = SyntheticCamera(width: 960, height: 540)
        cam.showsMarkers = true
        for home in [Vec(0.89, 0.32), Vec(0.22, 0.25), Vec(1.58, 0.36)] { for (w, h) in [(960, 540), (800, 600), (1100, 480)] { for mirrored in [true, false] { for fit in ScreenMap.Fit.allCases {
            var body = SyntheticBody(home: home, torso: 0.12); body.hands = [.left: Vec(-0.6, 0.2), .right: Vec(-0.6, 0.2)]
            var joints = body.joints(); joints[.rightElbow] = nil; joints[.rightWrist] = nil
            var s = StageScene(image: cam.picture([joints]), aspect: cam.aspect, look: StageLook(), time: 0)
            s.dim = 0; s.fit = fit; s.isMirrored = mirrored
            let wrist = joints[.leftWrist]!, want = s.screen(SIMD3(wrist.x, wrist.y, 0), Vec(Double(w), Double(h)))
            let seen = Self.center(try #require(r.pixels(s, width: w, height: h, quality: .performance)), w, h) { r, g, b in g > 150 && r < 90 && b < 90 }
            #expect(seen.count > 10); #expect(simd_distance(seen.at, want) < 1.2, "\(home) \(w)x\(h) \(mirrored) \(fit): \(seen.at) \(want)")
            s.sprite(.disc, at: SIMD3(wrist.x, wrist.y, 0), radius: 0.02, color: RGB(1, 0, 0), glow: 0)
            let px = try #require(r.pixels(s, width: w, height: h, quality: .performance))
            #expect(simd_distance(Self.center(px, w, h) { r, g, b in r > 200 && g < 60 && b < 60 }.at, want) < 1.2)
            #expect(Self.center(px, w, h) { r, g, b in g > 150 && r < 90 && b < 90 }.count < 5)
        } } } }
    }

    @Test func aBoxAtThePlayerIsDrawnExactlyWhereItCollides() throws {
        let r = try #require(StageRenderer.shared), space = PlayerSpace(home: Vec(1.2, 0.35), torso: 0.2)
        for c in [Vec(0, 0), Vec(-1.5, -0.8), Vec(1.2, 0.6)] {
            var s = StageScene(); s.dim = 0; s.aspect = 16.0 / 9
            // Its front face sits at depth zero.
            s.solid(Solid(center: SIMD3(c.x, c.y, 0.0005), half: SIMD3(0.4, 0.25, 0.0005), corner: 0.02), in: space, color: RGB(1, 1, 1), edge: RGB(1, 1, 1), alpha: 1, glow: 0)
            let px = try #require(r.pixels(s, width: 960, height: 540, quality: .performance))
            var lo = Vec(1e9, 1e9), hi = Vec(-1, -1)
            for y in 0..<540 { for x in 0..<960 where px[(y * 960 + x) * 4 + 2] > 60 { lo = simd_min(lo, Vec(Double(x), Double(y))); hi = simd_max(hi, Vec(Double(x + 1), Double(y + 1))) } }
            let m = s.map(Vec(960, 540)), a = m.point(space.camera(c + Vec(-0.4, 0.25))), b = m.point(space.camera(c + Vec(0.4, -0.25)))
            #expect(simd_distance(lo, a) < 2.5, "\(lo) \(a)"); #expect(simd_distance(hi, b) < 2.5, "\(hi) \(b)")
        }
    }

    @Test func farThingsGoBehindThePersonAndNearOnesInFront() throws {
        let r = try #require(StageRenderer.shared), cam = SyntheticCamera(width: 960, height: 540)
        // An outline that covers the left half of the filmed picture, which is the right half of the mirrored one.
        var m: CVPixelBuffer?
        CVPixelBufferCreate(nil, 96, 54, kCVPixelFormatType_OneComponent8, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &m)
        let mask = try #require(m); CVPixelBufferLockBaseAddress(mask, [])
        let base = CVPixelBufferGetBaseAddress(mask)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(mask)
        for y in 0..<54 { for x in 0..<96 { base[y * row + x] = x < 48 ? 255 : 0 } }
        CVPixelBufferUnlockBaseAddress(mask, [])
        for (z, hidden) in [(1.5, true), (-0.2, false)] {
            var s = StageScene(image: cam.picture([]), mask: mask, aspect: cam.aspect, look: StageLook(), time: 0); s.dim = 0
            for x in [0.6, 1.2] { s.sprite(.disc, at: SIMD3(x, 0.5, z), radius: 0.06, color: RGB(1, 0, 0), glow: 0) }
            let px = try #require(r.pixels(s, width: 960, height: 540, quality: .performance))
            func red(_ x: Range<Int>) -> Int { var n = 0; for y in 0..<540 { for i in x where px[(y * 960 + i) * 4 + 2] > 200 && px[(y * 960 + i) * 4 + 1] < 60 { n += 1 } }; return n }
            #expect(red(0..<480) > 200); #expect((red(480..<960) < 20) == hidden)
        }
    }

    @Test func mirroringTheViewMovesEverythingTogether() {
        var s = StageScene(); let p = SIMD3(0.3, 0.4, 1.2), size = Vec(1600, 900)
        let a = s.screen(p, size); s.isMirrored = false
        #expect(abs(a.x + s.screen(p, size).x - 1600) < 1e-9)
    }
}
