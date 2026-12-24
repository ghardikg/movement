import CoreVideo
import Foundation
import MediaPipeTasksVision
import MotionCapture
import MotionCore
import VideoToolbox

/// Google MediaPipe Pose Landmarker behind the same interface as Apple Vision.
public final class MediaPipeBodyDetector: BodyDetecting {
    public enum Model: String, CaseIterable, Sendable { case lite, full }
    enum Failure: Error { case missingModel, conversion }

    public let name: String
    private let landmarker: PoseLandmarker
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var lastStamp = 0

    public init(_ model: Model) throws {
        guard let path = Bundle.module.path(forResource: model.rawValue, ofType: "task", inDirectory: "Models") else { throw Failure.missingModel }
        var options = PoseLandmarkerOptions()
        options.baseOptions.modelAssetPath = path
        options.runningMode = .video
        options.numPoses = 2
        landmarker = try PoseLandmarker(options: options)
        name = "MediaPipe \(model.rawValue.capitalized)"
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
    }

    private static let map: [(Int, Joint)] = [
        (0, .nose), (11, .leftShoulder), (12, .rightShoulder), (13, .leftElbow), (14, .rightElbow),
        (15, .leftWrist), (16, .rightWrist), (23, .leftHip), (24, .rightHip),
        (25, .leftKnee), (26, .rightKnee), (27, .leftAnkle), (28, .rightAnkle),
    ]

    public func detect(_ buffer: CVPixelBuffer) throws -> [RawPose] {
        // It wants strictly rising timestamps, in whole milliseconds.
        lastStamp = max(lastStamp + 1, Int(hostTime() * 1000))
        let result = try landmarker.detect(videoFrame: MPImage(pixelBuffer: bgra(buffer)), timestampInMilliseconds: lastStamp)
        let aspect = Double(CVPixelBufferGetWidth(buffer)) / Double(CVPixelBufferGetHeight(buffer))
        return result.landmarks.map { marks in
            var pose = RawPose()
            for (i, joint) in Self.map where i < marks.count {
                let m = marks[i]
                pose.joints[joint] = JointSample(.mirrored(x: Double(m.x), y: Double(m.y), aspect: aspect), confidence: m.visibility.map(Double.init) ?? 0)
            }
            func middle(_ a: Joint, _ b: Joint) -> JointSample? {
                guard let a = pose.joints[a], let b = pose.joints[b] else { return nil }
                return JointSample((a.position + b.position) / 2, confidence: min(a.confidence, b.confidence))
            }
            pose.joints[.neck] = middle(.leftShoulder, .rightShoulder)
            pose.joints[.root] = middle(.leftHip, .rightHip)
            pose.signature = ShirtColour.sample(pose, in: buffer, aspect: aspect)
            return pose
        }
    }

    /// MediaPipe takes BGRA only, so its timings include this conversion.
    private func bgra(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        let w = CVPixelBufferGetWidth(source), h = CVPixelBufferGetHeight(source)
        if let p = pool, let a = CVPixelBufferPoolGetPixelBufferAttributes(p) as? [String: Any],
           a[kCVPixelBufferWidthKey as String] as? Int != w || a[kCVPixelBufferHeightKey as String] as? Int != h { pool = nil }
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ] as CFDictionary, &pool)
        }
        var out: CVPixelBuffer?
        guard let pool, let transfer, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out,
              VTPixelTransferSessionTransferImage(transfer, from: source, to: out) == noErr else { throw Failure.conversion }
        return out
    }
}
