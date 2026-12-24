import CoreVideo
import Foundation
import Vision

/// Finds which parts of the picture are people, so things can pass behind them. Purely for looks: it runs on its own queue,
/// takes only the newest picture, and tracking and hits never wait for it or use it.
public final class PersonOutline: @unchecked Sendable {
    private let queue = DispatchQueue(label: "movement.outline", qos: .utility)
    private let lock = NSLock()
    private var isBusy = false
    private var latest: (mask: CameraImage, time: Double)?
    private var spent = 0.0
    private let request: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .fast; r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    public init() {}

    /// Returns at once. Pictures that arrive while one is being worked on are skipped.
    public func add(_ image: CameraImage, time: Double) {
        guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return clear() }
        guard lock.withLock({ if isBusy { return false }; isBusy = true; return true }) else { return }
        queue.async { [self] in
            let start = hostTime()
            try? VNImageRequestHandler(cvPixelBuffer: image.buffer, options: [:]).perform([request])
            let mask = request.results?.first?.pixelBuffer
            lock.withLock { isBusy = false; spent = hostTime() - start; if let mask { latest = (CameraImage(mask), time) } }
        }
    }
    /// The outline for a picture, unless it is too old to fit.
    public func mask(at time: Double) -> CameraImage? { lock.withLock { latest.flatMap { abs(time - $0.time) < 0.15 ? $0.mask : nil } } }
    /// Seconds the last one took.
    public var cost: Double { lock.withLock { spent } }
    public func clear() { lock.withLock { latest = nil } }
}
