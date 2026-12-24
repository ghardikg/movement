import Foundation
import MotionCore
import simd

/// The only place where camera space becomes screen space. The camera picture, bodies, targets, obstacles and effects all
/// go through it, so they cannot drift apart.
///
/// Camera space is mirror space: x grows to the player's right and spans 0...aspect, y grows downward and spans 0...1.
public struct ScreenMap: Sendable, Equatable {
    public enum Fit: String, Sendable, Codable, CaseIterable {
        /// The whole picture is visible, with bars where the screen has another shape.
        case whole
        /// Fills the screen, cutting off at most 12% of the picture. Whatever is left becomes bars.
        case fill
    }

    public let aspect: Double
    /// Screen size in any unit: points, pixels, or 1 by 1.
    public let size: Vec
    public let isMirrored: Bool
    /// Screen units per camera-space unit, the same on both axes: nothing is ever stretched.
    public let scale: Double
    /// Where the picture's top left corner lands.
    public let origin: Vec

    public init(aspect: Double, size: Vec, fit: Fit = .whole, isMirrored: Bool = true) {
        self.aspect = max(aspect, 0.1); self.size = size; self.isMirrored = isMirrored
        let whole = min(size.x / self.aspect, size.y), cover = max(size.x / self.aspect, size.y)
        scale = max(fit == .whole ? whole : min(cover, whole / 0.88), 1e-6)
        origin = Vec((size.x - self.aspect * scale) / 2, (size.y - scale) / 2)
    }

    public func point(_ v: Vec) -> Vec { Vec((isMirrored ? v.x : aspect - v.x) * scale, v.y * scale) + origin }

    public func camera(_ p: Vec) -> Vec {
        let q = (p - origin) / scale
        return Vec(isMirrored ? q.x : aspect - q.x, q.y)
    }

    /// Where a spot on the screen sits in the camera's own picture, 0...1 from its top left, for reading pixels.
    public func picture(_ p: Vec) -> Vec {
        let v = camera(p)
        return Vec(1 - v.x / aspect, v.y)
    }
}

/// A player's own space: torso lengths from the middle of the shoulders as they stood during calibration, x to the
/// player's right, y up, z away from the TV. z is 0 where the player stands.
public struct PlayerSpace: Sendable, Equatable, Codable {
    public var home: Vec
    public var torso: Double
    public init(home: Vec, torso: Double) { self.home = home; self.torso = max(torso, 0.02) }

    public func camera(_ v: Vec) -> Vec { Vec(home.x + v.x * torso, home.y - v.y * torso) }
    public func own(_ c: Vec) -> Vec { Vec((c.x - home.x) / torso, (home.y - c.y) / torso) }
    /// Depth keeps its sign and is measured in camera-space units.
    public func camera(_ v: SIMD3<Double>) -> SIMD3<Double> { let p = camera(Vec(v.x, v.y)); return SIMD3(p.x, p.y, v.z * torso) }
}

/// Perspective for things in the room. The eye is the real camera, so virtual lines converge like the room's own.
public struct Eye: Sendable, Equatable {
    /// In camera space.
    public var center: Vec
    /// How far in front of the player's plane the eye is, in picture heights.
    public var distance: Double

    public init(aspect: Double, fieldOfView degrees: Double? = nil) {
        center = Vec(aspect / 2, 0.5)
        // `degrees` is the horizontal field of view. A webcam sits near 65, an ultrawide near 105.
        let half = min(max(degrees ?? 68, 30), 125) * .pi / 360
        distance = min(max(aspect / 2 / tan(half), 0.7), 2.2)
    }

    /// At depth 0 a point is exactly where it is. That is what ties graphics to collisions.
    public func project(_ p: SIMD3<Double>) -> Vec {
        let k = size(at: p.z)
        return center + (Vec(p.x, p.y) - center) * k
    }
    public func size(at z: Double) -> Double { distance / max(distance + z, distance * 0.12) }
}
