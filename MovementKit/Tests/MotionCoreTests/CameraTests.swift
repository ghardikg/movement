import Foundation
import simd
import Testing
@testable import MotionCore

private func format(_ w: Int, _ h: Int, _ fps: Double, _ view: Double, binned: Bool = false, full: Bool = true) -> FormatChoice {
    FormatChoice(width: w, height: h, maxFPS: fps, fieldOfView: view, isBinned: binned, fullRange420: full)
}

@Suite struct FormatTests {
    /// Made up, but shaped like an ultrawide lens.
    private let phone = [
        format(640, 480, 60, 108), format(1280, 720, 30, 106), format(1280, 720, 60, 106), format(1280, 720, 240, 106, binned: true),
        format(1920, 1080, 30, 106), format(1920, 1080, 60, 106, full: false), format(1920, 1080, 60, 90), format(1920, 1080, 60, 106),
        format(1920, 1080, 240, 106, binned: true), format(1920, 1440, 60, 108), format(3840, 2160, 60, 110), format(4032, 3024, 30, 112),
    ]

    @Test func automaticIsWideFullHDAt60() {
        #expect(FormatChooser.pick(from: phone, preference: .automatic) == .init(index: 7, quality: .p1080x60))
    }

    @Test func eachSettingIsHonoured() {
        for (q, i) in [(CameraQuality.p720x30, 1), (.p720x60, 2), (.p1080x30, 4), (.p1080x60, 7)] {
            #expect(FormatChooser.pick(from: phone, preference: q) == .init(index: i, quality: q))
        }
    }

    @Test func automaticStepsDownInOrder() {
        var left = phone
        var seen: [CameraQuality] = []
        while let p = FormatChooser.pick(from: left, preference: .automatic) {
            if seen.last != p.quality { seen.append(p.quality) }
            left.remove(at: p.index)
        }
        #expect(Array(seen.prefix(4)) == [.p1080x60, .p720x60, .p1080x30, .p720x30])
    }

    @Test func neverMoreThanFullHD() {
        let big = [format(3840, 2160, 60, 110), format(4032, 3024, 30, 112), format(2560, 1440, 60, 110)]
        for q in CameraQuality.allCases { #expect(FormatChooser.best(from: big, preference: q) == nil) }
    }

    @Test func otherShapesOnlyWhenNothingElseFits() {
        let square = format(1080, 1080, 60, 100), hd = format(1280, 720, 30, 70)
        #expect(FormatChooser.best(from: [square, hd], preference: .automatic) == hd)
        #expect(FormatChooser.best(from: [square], preference: .automatic) == square)
        #expect(FormatChooser.best(from: [], preference: .automatic) == nil)
    }

    @Test func aMissingSettingPrefersCoolerThenHotter() {
        #expect(FormatChooser.pick(from: [format(1920, 1080, 30, 70), format(1920, 1080, 60, 70)], preference: .p720x60)?.quality == .p1080x30)
        #expect(FormatChooser.pick(from: [format(1920, 1080, 60, 70, full: true)], preference: .p720x30)?.quality == .p1080x30)
        #expect(FormatChooser.pick(from: [format(1280, 720, 59.94, 70)], preference: .p720x60)?.quality == .p720x60)
    }

    @Test func lensFallbacks() {
        #expect(Lens.order(from: nil).prefix(3) == [.ultraWide, .wide, .front])
        for l in Lens.allCases { #expect(Lens.order(from: l).first == l && Set(Lens.order(from: l)).count == Lens.allCases.count) }
    }
}

@Suite struct CameraPolicyTests {
    @Test func heatStepsDownAtOnceAndUpSlowly() {
        var s = ThermalStepper()
        #expect(s.update(.fair, at: 0) == 0)
        #expect(s.update(.serious, at: 1) == 1 && s.quality(from: .p1080x60) == .p720x60)
        #expect(s.update(.critical, at: 2) == 2 && s.quality(from: .p1080x60) == .p720x30)
        // Still warm is not cool.
        #expect(s.update(.serious, at: 100) == 2)
        #expect(s.update(.fair, at: 101) == 2)
        #expect(s.update(.nominal, at: 160) == 2)
        #expect(s.update(.nominal, at: 161) == 1)
        #expect(s.update(.nominal, at: 220) == 1)
        #expect(s.update(.nominal, at: 221) == 0)
    }

    @Test func aWarmSpellRestartsTheCoolPeriod() {
        var s = ThermalStepper()
        for (heat, t) in [(HeatLevel.serious, 0.0), (.fair, 1), (.serious, 50), (.fair, 51), (.fair, 110)] { s.update(heat, at: t) }
        #expect(s.steps == 1)
        #expect(s.update(.fair, at: 111) == 0)
    }

    @Test func theLowestSettingStays() {
        var s = ThermalStepper()
        s.update(.serious, at: 0)
        #expect(s.quality(from: .p720x60) == .p1080x30 && s.quality(from: .p720x30) == .p720x30)
    }

    @Test func shutterRelaxesInTheDarkAndReturns() {
        var g = ShutterGovernor()
        #expect(g.update(iso: 950, maxISO: 1000, at: 0) == ShutterGovernor.fast)
        #expect(g.update(iso: 950, maxISO: 1000, at: 0.9) == ShutterGovernor.fast)
        #expect(g.update(iso: 950, maxISO: 1000, at: 1) == ShutterGovernor.slow)
        // Twice the light halves the ISO. That must not send it straight back.
        for t in 2..<30 { #expect(g.update(iso: 475, maxISO: 1000, at: Double(t)) == ShutterGovernor.slow) }
        g.update(iso: 200, maxISO: 1000, at: 30)
        #expect(g.update(iso: 200, maxISO: 1000, at: 31.9) == ShutterGovernor.slow)
        #expect(g.update(iso: 200, maxISO: 1000, at: 32) == ShutterGovernor.fast)
        // And the doubled ISO that follows must not relax it again.
        for t in 33..<60 { #expect(g.update(iso: 400, maxISO: 1000, at: Double(t)) == ShutterGovernor.fast) }
    }

    @Test func aPassingShadowChangesNothing() {
        var g = ShutterGovernor()
        for i in 0..<100 { g.update(iso: i % 4 == 0 ? 300 : 1000, maxISO: 1000, at: Double(i) * 0.25) }
        #expect(g.limit == ShutterGovernor.fast)
    }

    @Test func anUnderexposedPictureCountsAsDark() {
        var g = ShutterGovernor()
        g.update(iso: 500, maxISO: 1000, offset: -1, at: 0)
        #expect(g.update(iso: 500, maxISO: 1000, offset: -1, at: 1) == ShutterGovernor.slow)
    }
}

@Suite struct LensDistortionTests {
    private let size = Vec(1920, 1080), center = Vec(970, 530)
    /// Barrel distortion: the edges are pulled in by up to 15%.
    private var table: [Float] { (0..<42).map { let r = Float($0) / 41; return -0.10 * r * r - 0.05 * r * r * r * r } }
    private var points: [Vec] { [center, center + Vec(1, 0), Vec(960, 540), Vec(0, 540), Vec(1920, 540), Vec(960, 0), Vec(960, 1080), Vec(0, 0), Vec(1920, 0), Vec(0, 1080), Vec(1920, 1080)] }

    @Test func roundTripsEverywhere() throws {
        let lens = try #require(LensDistortion(table: table, center: center, size: size))
        for p in points {
            #expect(simd_distance(lens.undistorted(lens.distorted(p)), p) < 1e-6, "\(p)")
            #expect(simd_distance(lens.distorted(lens.undistorted(p)), p) < 1e-6, "\(p)")
        }
        #expect(lens.distorted(center) == center)
    }

    @Test func theTableIsReadAsAppleDescribes() throws {
        // Three radii: 0, half way and the far corner, which is (0, 0) here.
        let lens = try #require(LensDistortion(table: [0, 0.1, 0.3], center: Vec(4, 3), size: Vec(5, 4)))
        #expect(simd_distance(lens.distorted(.zero), Vec(4, 3) * -0.3) < 1e-6)
        #expect(simd_distance(lens.distorted(Vec(2, 1.5)), Vec(4, 3) - Vec(2, 1.5) * 1.1) < 1e-6)
        #expect(simd_distance(lens.distorted(Vec(1, 0.75)), Vec(4, 3) - Vec(3, 2.25) * 1.2) < 1e-6)
    }

    @Test func aGivenInverseTableIsUsed() throws {
        let solver = try #require(LensDistortion(table: table, center: center, size: size))
        let far = simd_length(simd_max(center, size - center))
        let inverse = (0..<42).map { i -> Float in
            let r = max(1e-6, Double(i) / 41 * far)
            return Float(simd_length(solver.undistorted(center + Vec(r, 0)) - center) / r - 1)
        }
        let lens = try #require(LensDistortion(table: table, inverse: inverse, center: center, size: size))
        // The table stops at the farthest corner, and 42 steps blur that end, so corners are good to a few pixels only.
        for p in points { #expect(simd_distance(lens.undistorted(lens.distorted(p)), p) < (simd_distance(p, center) > 0.9 * far ? 4 : 0.5), "\(p)") }
    }

    @Test func neverCorrectedTwice() throws {
        let lens = try #require(LensDistortion(table: table, center: center, size: size)), p = Vec(100, 100)
        #expect(LensDistortion.corrected(p, handling: .correctedByCamera, lens: lens) == p)
        #expect(LensDistortion.corrected(p, handling: .notNeeded, lens: lens) == p)
        #expect(LensDistortion.corrected(p, handling: .uncorrected, lens: nil) == p)
        #expect(LensDistortion.corrected(p, handling: .uncorrected, lens: lens) == lens.undistorted(p))
    }

    @Test func badTablesAreRefused() {
        #expect(LensDistortion(table: [0], center: center, size: size) == nil)
        #expect(LensDistortion(table: [0, -1], center: center, size: size) == nil)
    }

    @Test func fieldOfViewAndDistance() throws {
        #expect(FieldOfView.across(sensor: 90, width: 1920, height: 1080, turned: false) == 90)
        let upright = FieldOfView.across(sensor: 90, width: 1920, height: 1080, turned: true)
        #expect(abs(upright - 58.7) < 0.1)
        // 90 degrees across: the picture is twice as wide as the distance.
        let d = try #require(FieldOfView.distance(torso: 0.25, aspect: 16.0 / 9, degrees: 90))
        #expect(abs(d - 0.5 / 0.25 * 16 / 9 / 2) < 1e-9)
        #expect(FieldOfView.distance(torso: 0, aspect: 1, degrees: 90) == nil)
    }
}
