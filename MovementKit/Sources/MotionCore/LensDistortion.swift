import Foundation
import simd

/// Who straightens the picture of a very wide lens.
public enum DistortionHandling: String, Codable, Sendable {
    case correctedByCamera, notNeeded, uncorrected
    /// The only thing to ask before correcting points. Straightening twice bends the picture the other way.
    public var needsCorrection: Bool { self == .uncorrected }
}

/// Radial lens distortion, following the reference code in Apple's AVCameraCalibrationData.h.
///
/// Not used by default. AVCaptureVideoDataOutput does not deliver this table: AVCameraCalibrationData only comes with
/// AVCapturePhoto and AVDepthData, and video frames can carry at most the intrinsic matrix, which has no distortion in it.
/// So the table would have to come from somewhere else, and the camera's own correction is used wherever it exists.
public struct LensDistortion: Sendable {
    /// Relative change of the radius at evenly spaced radii, from the centre to the farthest corner.
    /// `table` leads from the straight picture to the camera's, `inverse` back.
    public let table: [Float], inverse: [Float]?
    /// Distortion centre and picture size, in the same units as the points.
    public let center: Vec, size: Vec
    private let maxRadius: Double

    /// Without `inverse`, the way back is solved from `table`.
    public init?(table: [Float], inverse: [Float]? = nil, center: Vec, size: Vec) {
        guard table.count >= 2, inverse.map({ $0.count >= 2 }) ?? true, table.allSatisfy({ $0 > -0.9 && $0.isFinite }), size.x > 0, size.y > 0 else { return nil }
        self.table = table; self.inverse = inverse; self.center = center; self.size = size
        maxRadius = simd_length(simd_max(center, size - center))
    }

    /// Straightens a camera point only if nobody else has.
    public static func corrected(_ p: Vec, handling: DistortionHandling, lens: LensDistortion?) -> Vec {
        guard handling.needsCorrection, let lens else { return p }
        return lens.undistorted(p)
    }

    /// From the straight picture to the camera's picture.
    public func distorted(_ p: Vec) -> Vec { center + (p - center) * (1 + magnification(table, simd_length(p - center))) }

    /// From the camera's picture to the straight one.
    public func undistorted(_ p: Vec) -> Vec {
        let v = p - center, r = simd_length(v)
        guard r > 0 else { return p }
        if let inverse { return center + v * (1 + magnification(inverse, r)) }
        // The straight radius grows with the camera's, so halving the range always finds it.
        var low = 0.0, high = r / (1 + min(0, Double(table.min()!)))
        for _ in 0..<50 {
            let mid = (low + high) / 2
            if mid * (1 + magnification(table, mid)) < r { low = mid } else { high = mid }
        }
        return center + v * ((low + high) / 2 / r)
    }

    private func magnification(_ t: [Float], _ radius: Double) -> Double {
        guard radius < maxRadius else { return Double(t[t.count - 1]) }
        let place = radius * Double(t.count - 1) / maxRadius
        let i = min(Int(place), t.count - 2), part = place - Double(i)
        return (1 - part) * Double(t[i]) + part * Double(t[i + 1])
    }
}

public enum FieldOfView {
    /// Degrees across the delivered picture. `sensor` is across the long side; a phone held upright turns the picture.
    public static func across(sensor: Double, width: Int, height: Int, turned: Bool) -> Double {
        guard turned, width > 0 else { return sensor }
        return 2 * atan(tan(sensor * .pi / 360) * Double(height) / Double(width)) * 180 / .pi
    }

    /// Rough metres to the player, assuming a 0.5 m torso. For guidance only: people differ, and leaning shortens the torso.
    public static func distance(torso: Double, aspect: Double, degrees: Double, torsoMetres: Double = 0.5) -> Double? {
        guard torso > 0, aspect > 0, degrees > 0, degrees < 180 else { return nil }
        return torsoMetres / torso * aspect / (2 * tan(degrees * .pi / 360))
    }
}
