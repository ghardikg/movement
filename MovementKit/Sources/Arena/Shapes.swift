import Foundation
import MotionCore
import simd

/// A convex shape with rounded edges: one point makes a circle, two a capsule, more a rounded polygon.
public struct Shape: Sendable, Equatable {
    public var points: [Vec]
    public var radius: Double
    public init(_ points: [Vec], radius: Double) { self.points = points; self.radius = radius }

    public static func circle(_ c: Vec, _ r: Double) -> Shape { Shape([c], radius: r) }
    public static func capsule(_ a: Vec, _ b: Vec, _ r: Double) -> Shape { Shape([a, b], radius: r) }
    /// `half` includes the rounding.
    public static func box(_ c: Vec, half: Vec, angle: Double = 0, corner: Double = 0) -> Shape {
        let r = min(corner, min(half.x, half.y)), h = half - Vec(r, r)
        let u = Vec(cos(angle), sin(angle)), v = Vec(-u.y, u.x)
        return Shape([c - u * h.x - v * h.y, c + u * h.x - v * h.y, c + u * h.x + v * h.y, c - u * h.x + v * h.y], radius: r)
    }

    public var bounds: (min: Vec, max: Vec) {
        var a = points[0], b = points[0]
        for p in points.dropFirst() { a = simd_min(a, p); b = simd_max(b, p) }
        return (a - Vec(radius, radius), b + Vec(radius, radius))
    }

    public func moved(_ d: Vec) -> Shape { Shape(points.map { $0 + d }, radius: radius) }

    /// Free space between two shapes. Negative is how deep they overlap.
    public func gap(to o: Shape) -> Double {
        let r = radius + o.radius
        // Separated along some edge direction, or overlapping by the smallest push that would part them.
        var best = -Double.infinity
        for axis in axes + o.axes {
            let a = span(axis), b = o.span(axis)
            best = max(best, max(b.min - a.max, a.min - b.max))
        }
        if best < 0, best.isFinite { return best - r }
        var d = Double.infinity
        for (a, b) in edges { for (c, e) in o.edges { d = min(d, Self.between(a, b, c, e)) } }
        return d - r
    }

    private var edges: [(Vec, Vec)] {
        switch points.count {
        case 1: [(points[0], points[0])]
        case 2: [(points[0], points[1])]
        default: points.indices.map { (points[$0], points[($0 + 1) % points.count]) }
        }
    }
    private var axes: [Vec] {
        guard points.count > 1 else { return [] }
        return edges.flatMap { a, b -> [Vec] in
            let d = b - a, l = simd_length(d)
            guard l > 1e-9 else { return [] }
            let n = Vec(-d.y, d.x) / l
            return points.count == 2 ? [n, d / l] : [n]
        }
    }
    private func span(_ axis: Vec) -> (min: Double, max: Double) {
        var lo = Double.infinity, hi = -Double.infinity
        for p in points { let d = simd_dot(p, axis); lo = min(lo, d); hi = max(hi, d) }
        return (lo, hi)
    }

    /// Distance between two line pieces.
    static func between(_ a: Vec, _ b: Vec, _ c: Vec, _ d: Vec) -> Double {
        func cross(_ p: Vec, _ q: Vec) -> Double { p.x * q.y - p.y * q.x }
        let r = b - a, s = d - c, k = cross(r, s)
        if abs(k) > 1e-12 {
            let t = cross(c - a, s) / k, u = cross(c - a, r) / k
            if t >= 0, t <= 1, u >= 0, u <= 1 { return 0 }
        }
        func near(_ p: Vec, _ a: Vec, _ b: Vec) -> Double {
            let d = b - a, l = simd_length_squared(d)
            let t = l < 1e-12 ? 0 : min(max(simd_dot(p - a, d) / l, 0), 1)
            return simd_distance(p, a + d * t)
        }
        return min(near(a, c, d), near(b, c, d), near(c, a, b), near(d, a, b))
    }
}

/// A box in player space at one moment. The renderer draws exactly this, and collisions test exactly this.
public struct Solid: Sendable, Equatable {
    public var center: SIMD3<Double>
    public var half: SIMD3<Double>
    /// Turned around the line of sight, in radians.
    public var angle: Double
    public var corner: Double
    public init(center: SIMD3<Double>, half: SIMD3<Double>, angle: Double = 0, corner: Double = 0.06) {
        self.center = center; self.half = half; self.angle = angle; self.corner = corner
    }

    /// What it looks like cut through the player's plane, or nil while it is in front of or behind it.
    public var atPlayer: Shape? { abs(center.z) <= half.z ? outline : nil }
    public var outline: Shape { .box(Vec(center.x, center.y), half: Vec(half.x, half.y), angle: angle, corner: min(corner, half.x, half.y)) }
}
