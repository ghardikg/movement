import CoreVideo
import Foundation
import MotionCore

/// A camera picture. Nobody writes to it after capture, so it can cross threads.
public struct CameraImage: @unchecked Sendable {
    public let buffer: CVPixelBuffer
    public init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
    public var aspect: Double { Double(CVPixelBufferGetWidth(buffer)) / Double(max(1, CVPixelBufferGetHeight(buffer))) }
}

/// One processed camera frame.
public struct TrackingFrame: Sendable {
    /// The very picture these bodies were found in, so graphics drawn from both always line up. Not mirrored.
    public var image: CameraImage?
    public var time: Double
    public var raw: [RawPose]
    public var players: [PlayerPose]
    public var aspect: Double
    public var report: TrackingReport
    /// Seconds from the shutter to the frame reaching the app, and spent finding bodies in it.
    public var cameraDelay = 0.0, inference = 0.0
    /// Average picture brightness, 0...1.
    public var light = 0.0
    /// When the bodies in this frame reached the tracker, on this device's clock.
    public var ingestedAt = 0.0
}

/// Camera -> detector -> tracker -> metrics. The only tracking class an app needs to touch.
public final class TrackingEngine: @unchecked Sendable {
    public let camera = CameraSource()
    /// Called on the camera queue once per processed frame.
    public var onFrame: (@Sendable (TrackingFrame) -> Void)?
    /// Sees every camera frame before detection, for recording a comparison clip.
    public var onCameraFrame: (@Sendable (CVPixelBuffer, Double) -> Void)?

    private let lock = NSLock()
    private var detector: BodyDetecting
    private let tracker = BodyTracker()
    private var metrics = TrackingMetrics()
    private var skip = false
    private var isDetecting = true

    public init(detector: BodyDetecting = VisionBodyDetector()) {
        self.detector = detector
        camera.onFrame = { [weak self] in self?.process($0, time: $1, delay: $2) }
        camera.onDrop = { [weak self] in self?.locked { $0.metrics.frameDropped() } }
    }

    private func locked<T>(_ body: (TrackingEngine) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(self) }

    public var detectorName: String { locked { $0.detector.name } }
    public func use(_ detector: BodyDetecting) { locked { $0.detector = detector; $0.metrics = TrackingMetrics() } }
    public func setMaxPlayers(_ n: Int) { locked { $0.tracker.config.maxPlayers = n; $0.tracker.reset() } }
    /// Keep the current players and ignore everyone else until `reset`.
    public func lockPlayers() { locked { $0.tracker.lock() } }
    /// Off while recording, so detection cannot cost any frames.
    public func setDetecting(_ on: Bool) { locked { $0.isDetecting = on } }
    public func reset() { locked { $0.tracker.reset(); $0.metrics = TrackingMetrics() } }

    /// Also the way in for pictures that come from somewhere else than this device's camera.
    public func process(_ buffer: CVPixelBuffer, time: Double, delay: Double) {
        onCameraFrame?(buffer, time)
        guard locked({ $0.isDetecting }) else { return }
        // When the phone is about to throttle, halve the work ourselves and stay even.
        if ProcessInfo.processInfo.thermalState == .critical { skip.toggle(); if skip { return } }
        let detector = locked { $0.detector }
        let start = hostTime()
        guard let raw = try? detector.detect(buffer) else { return }
        let aspect = Double(CVPixelBufferGetWidth(buffer)) / Double(CVPixelBufferGetHeight(buffer))
        ingest(raw, time: time, aspect: aspect, inference: hostTime() - start, cameraDelay: delay, light: Self.brightness(buffer), image: CameraImage(buffer))
    }

    /// Everything after detection. Also the way in for recorded or scripted bodies.
    public func ingest(_ raw: [RawPose], time: Double, aspect: Double, inference: Double, cameraDelay: Double = 0, light: Double = 0, image: CameraImage? = nil) {
        let arrived = hostTime()
        let frame = locked { e in
            let players = e.tracker.update(raw, time: time)
            e.metrics.add(raw: raw, players: players, time: time, inference: inference, latency: hostTime() - time)
            return TrackingFrame(image: image, time: time, raw: raw, players: players, aspect: aspect, report: e.metrics.report(), cameraDelay: cameraDelay, inference: inference, light: light, ingestedAt: arrived)
        }
        onFrame?(frame)
    }

    /// A sparse average of the brightness plane, cheap enough for every frame.
    static func brightness(_ buffer: CVPixelBuffer) -> Double {
        guard CVPixelBufferIsPlanar(buffer), CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return 0 }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        let w = CVPixelBufferGetWidthOfPlane(buffer, 0), h = CVPixelBufferGetHeightOfPlane(buffer, 0), row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var sum = 0, n = 0
        for y in stride(from: h / 64, to: h, by: max(1, h / 32)) { for x in stride(from: w / 96, to: w, by: max(1, w / 48)) { sum += Int(base[y * row + x]); n += 1 } }
        return n == 0 ? 0 : Double(sum) / Double(n) / 255
    }
}
