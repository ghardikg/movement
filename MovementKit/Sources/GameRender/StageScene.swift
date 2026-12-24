import Arena
import CoreVideo
import Foundation
import MotionCore
import simd

public typealias RGB = SIMD3<Float>

public enum Tone {
    public static let cyan = RGB(0.10, 0.90, 1.0), violet = RGB(0.62, 0.36, 1.0), coral = RGB(1.0, 0.42, 0.34), amber = RGB(1.0, 0.76, 0.26)
    public static let red = RGB(1.0, 0.16, 0.24), green = RGB(0.30, 1.0, 0.55), white = RGB(1, 1, 1), charcoal = RGB(0.05, 0.06, 0.09), pink = RGB(1, 0.35, 0.75)
    public static func hand(_ s: Side) -> RGB { s == .left ? cyan : coral }
    public static func player(_ i: Int) -> RGB { i == 0 ? cyan : violet }
}

/// One frame as plain data: the camera picture and everything drawn over it, all in camera space.
public struct StageScene {
    /// A flat figure in the room.
    public struct Mark {
        public enum Kind: Int { case disc = 0, ring, glow, orb, capsule, outline, fill, shadow, chevron, grid }
        /// Corners in camera space: top left, top right, bottom left, bottom right.
        var corners: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)
        var kind: Kind
        var color: RGB
        var alpha: Double
        /// How much of it feeds the glow.
        var glow: Double
        /// Meaning depends on the kind: line width, rounding, shape of the rectangle.
        var a = 0.0, b = 0.0
        var depth: Double
    }
    public struct Box {
        var center: SIMD3<Double>, half: SIMD3<Double>
        var angle: Double, corner: Double
        var color: RGB, edge: RGB
        var alpha: Double
        var glow: Double
        /// Makes the surface move.
        var phase: Double
        var isWarning: Bool
    }

    public var image: CVPixelBuffer?
    /// A person mask for this picture, 1 where someone stands. Things farther away than the player then go behind them.
    public var mask: CVPixelBuffer?
    public var aspect = 16.0 / 9
    public var fit = ScreenMap.Fit.whole
    public var isMirrored = true
    public var eye = Eye(aspect: 16.0 / 9)
    /// 0 shows the camera as it is, 1 hides it.
    public var dim = 0.25
    public var blur = 0.0
    /// Brightness of everything virtual.
    public var brightness = 1.0
    /// A coloured frame around the picture, for damage and warnings.
    public var edge = SIMD4<Double>(0, 0, 0, 0)
    public var time = 0.0
    public var marks: [Mark] = []
    public var boxes: [Box] = []

    public init() {}

    public func map(_ size: Vec) -> ScreenMap { ScreenMap(aspect: aspect, size: size, fit: fit, isMirrored: isMirrored) }
    /// Where something in the room ends up on a screen of this size.
    public func screen(_ p: SIMD3<Double>, _ size: Vec) -> Vec { map(size).point(eye.project(p)) }

    // MARK: Building blocks

    /// A figure that always faces the camera.
    public mutating func sprite(_ kind: Mark.Kind, at p: SIMD3<Double>, radius: Double, color: RGB, alpha: Double = 1, glow: Double = 0.6, width: Double = 0.12, turned: Double = 0, stretch: Double = 1) {
        guard alpha > 0.004, radius > 0 else { return }
        let u = Vec(cos(turned), sin(turned)) * radius * stretch, v = Vec(-sin(turned), cos(turned)) * radius
        func c(_ s: Double, _ t: Double) -> SIMD3<Double> { let q = u * s + v * t; return p + SIMD3(q.x, q.y, 0) }
        marks.append(Mark(corners: (c(-1, -1), c(1, -1), c(-1, 1), c(1, 1)), kind: kind, color: color, alpha: alpha, glow: glow, a: width, b: 0, depth: p.z))
    }

    /// A line with round ends between two points of the room.
    public mutating func line(_ a: SIMD3<Double>, _ b: SIMD3<Double>, radius: Double, color: RGB, alpha: Double = 1, glow: Double = 0.4) {
        guard alpha > 0.004 else { return }
        let d = Vec(b.x - a.x, b.y - a.y), l = simd_length(d), u = l < 1e-6 ? Vec(1, 0) : d / l, n = Vec(-u.y, u.x) * radius, e = u * radius
        func c(_ p: SIMD3<Double>, _ q: Vec) -> SIMD3<Double> { p + SIMD3(q.x, q.y, 0) }
        marks.append(Mark(corners: (c(a, -e - n), c(b, e - n), c(a, n - e), c(b, e + n)), kind: .capsule, color: color, alpha: alpha, glow: glow, a: (l + 2 * radius) / (2 * radius), depth: (a.z + b.z) / 2))
    }

    /// A rounded rectangle, filled or as an outline. `width` is in the same units as everything else.
    public mutating func frame(_ center: SIMD3<Double>, half: Vec, angle: Double = 0, corner: Double, color: RGB, alpha: Double, width: Double? = nil, glow: Double = 0.4) {
        guard alpha > 0.004 else { return }
        let u = Vec(cos(angle), sin(angle)) * half.x, v = Vec(-sin(angle), cos(angle)) * half.y
        func c(_ s: Double, _ t: Double) -> SIMD3<Double> { let q = u * s + v * t; return center + SIMD3(q.x, q.y, 0) }
        marks.append(Mark(corners: (c(-1, -1), c(1, -1), c(-1, 1), c(1, 1)), kind: width == nil ? .fill : .outline, color: color, alpha: alpha, glow: glow,
                          a: half.x / half.y, b: corner / half.y, depth: center.z))
        if let width { marks[marks.count - 1].b = corner / half.y + (width / half.y * 1000).rounded() * 10 }
    }

    /// A patch lying on the floor.
    public mutating func floor(_ kind: Mark.Kind, x: ClosedRange<Double>, y: Double, z: ClosedRange<Double>, color: RGB, alpha: Double, glow: Double = 0, a: Double = 0, b: Double = 0) {
        guard alpha > 0.004 else { return }
        marks.append(Mark(corners: (SIMD3(x.lowerBound, y, z.upperBound), SIMD3(x.upperBound, y, z.upperBound), SIMD3(x.lowerBound, y, z.lowerBound), SIMD3(x.upperBound, y, z.lowerBound)),
                          kind: kind, color: color, alpha: alpha, glow: glow, a: a, b: b, depth: 1000))
    }

    /// A solid thing in a player's space, exactly as the collisions see it.
    public mutating func solid(_ s: Solid, in space: PlayerSpace, color: RGB, edge: RGB, alpha: Double, glow: Double = 0.5, phase: Double = 0, isWarning: Bool = false) {
        guard alpha > 0.004 else { return }
        boxes.append(Box(center: space.camera(s.center), half: s.half * space.torso, angle: -s.angle, corner: s.corner * space.torso, color: color, edge: edge, alpha: alpha, glow: glow, phase: phase, isWarning: isWarning))
    }
}
