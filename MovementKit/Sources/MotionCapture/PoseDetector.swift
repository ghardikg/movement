import CoreVideo
import MotionCore
import Vision

/// Any on-device body detector. The tracking engine only sees this, so detectors can be swapped.
public protocol BodyDetecting: AnyObject {
    var name: String { get }
    /// `buffer` must be upright and not mirrored, or left and right come out swapped.
    func detect(_ buffer: CVPixelBuffer) throws -> [RawPose]
}

/// Apple Vision. Runs on the Neural Engine, finds several people at once, needs no bundled model.
public final class VisionBodyDetector: BodyDetecting {
    public let name = "Apple Vision"

    private let request = VNDetectHumanBodyPoseRequest()

    public init() {}

    private static let map: [(VNHumanBodyPoseObservation.JointName, MotionCore.Joint)] = [
        (.nose, .nose), (.neck, .neck), (.root, .root),
        (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
        (.leftElbow, .leftElbow), (.rightElbow, .rightElbow),
        (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
        (.leftHip, .leftHip), (.rightHip, .rightHip),
        (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
        (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle),
    ]

    public func detect(_ buffer: CVPixelBuffer) throws -> [RawPose] {
        try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up).perform([request])
        let aspect = Double(CVPixelBufferGetWidth(buffer)) / Double(CVPixelBufferGetHeight(buffer))
        return try (request.results ?? []).map { body in
            let points = try body.recognizedPoints(.all)
            var pose = RawPose()
            for (name, joint) in Self.map {
                guard let p = points[name], p.confidence > 0.05 else { continue }
                pose.joints[joint] = JointSample(.mirrored(x: p.x, y: 1 - p.y, aspect: aspect), confidence: Double(p.confidence))
            }
            pose.signature = ShirtColour.sample(pose, in: buffer, aspect: aspect)
            return pose
        }
    }

}

public enum ShirtColour {
    /// Average colour of the chest. Needs a bi-planar YCbCr buffer, the camera's native format.
    public static func sample(_ pose: RawPose, in buffer: CVPixelBuffer, aspect: Double) -> SIMD3<Double>? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              let ls = pose.joints[.leftShoulder]?.position, let rs = pose.joints[.rightShoulder]?.position,
              let lh = pose.joints[.leftHip]?.position, let rh = pose.joints[.rightHip]?.position else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        var sum = SIMD3<Double>.zero, n = 0.0
        for i in 0..<8 {
            for k in 0..<8 {
                let u = 0.2 + 0.6 * Double(i) / 7, v = 0.15 + 0.5 * Double(k) / 7
                let p = (ls + (rs - ls) * u) * (1 - v) + (lh + (rh - lh) * u) * v
                let x = Int((1 - p.x / aspect) * Double(w)), y = Int(p.y * Double(h))
                guard x >= 0, x < w - 1, y >= 0, y < h - 1 else { continue }
                let luma = yBase.load(fromByteOffset: y * yRow + x, as: UInt8.self)
                let c = (y / 2) * cRow + (x / 2) * 2
                sum += SIMD3(Double(luma), Double(cBase.load(fromByteOffset: c, as: UInt8.self)),
                             Double(cBase.load(fromByteOffset: c + 1, as: UInt8.self)))
                n += 255
            }
        }
        return n > 0 ? sum / n : nil
    }
}
