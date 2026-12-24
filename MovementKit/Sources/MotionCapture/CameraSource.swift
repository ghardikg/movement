import AVFoundation
import CoreMedia
import MotionCore

/// Runs the camera at a high frame rate and hands over only the newest frame, so latency never piles up.
public final class CameraSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public enum Failure: Error { case noPermission, noCamera, noFormat }
    public enum Position: String, CaseIterable, Sendable { case front, back }
    public struct Camera: Sendable, Identifiable, Equatable {
        public var id: String, name: String
        /// An iPhone used as a camera by macOS itself, with nothing installed on it.
        public var isPhone: Bool
    }

    public typealias Lens = MotionCore.Lens

    /// What the camera is really doing, which can differ from what was asked.
    public struct Status: Sendable, Equatable {
        public var summary = ""
        public var id: String?
        public var lens: Lens?
        /// True when the wanted lens is missing and another one took its place.
        public var isFallback = false
        /// Ask `needsCorrection` before correcting any point.
        public var distortion = DistortionHandling.notNeeded
        /// Degrees across the delivered picture, after correction and turned with the phone. Nil on a Mac, which does not say.
        public var fieldOfView: Double?
        public var format: FormatChoice?
        public var fps = 0
    }

    public let session = AVCaptureSession()
    /// Called on the camera queue with the frame, its capture time on the host clock, and how long it took to arrive.
    public var onFrame: ((CVPixelBuffer, Double, Double) -> Void)?
    public var onDrop: (() -> Void)?
    /// Called on the camera queue: true when a call, another app or heat takes the camera away, false when it is back. iOS only.
    public var onInterruption: ((Bool) -> Void)?

    /// Safe to read from any thread. Heat, dim light and turning the phone change it while running.
    public var status: Status { lock.withLock { _status } }
    /// What the camera was actually set to, for the diagnostics screen.
    public var summary: String { status.summary }
    /// The camera in use.
    public var currentID: String? { status.id }
    public var currentLens: Lens? { status.lens }
    public var isLensFallback: Bool { status.isFallback }
    public var distortion: DistortionHandling { status.distortion }
    public var horizontalFieldOfView: Double? { status.fieldOfView }

    private let lock = NSLock()
    private var _status = Status()
    private let queue = DispatchQueue(label: "movement.camera", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    /// Between `start` and `stop`, even while something else has the camera.
    private var wanted = false
    #if os(iOS)
    private var quality = CameraQuality.automatic
    private var thermal = ThermalStepper(), shutter = ShutterGovernor()
    private var appliedSteps = 0, lastCheck = 0.0
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationWatch: NSKeyValueObservation?
    #endif

    public override init() {
        super.init()
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted), name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(interruptionEnded), name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(failed), name: AVCaptureSession.runtimeErrorNotification, object: session)
        #endif
    }

    /// The real lenses this iPhone has. Empty on a Mac and in the simulator. Looking does not turn any of them on.
    public static func lenses() -> [Lens] {
        #if os(iOS) && !targetEnvironment(simulator)
        Lens.allCases.filter { device(for: $0) != nil }
        #else
        []
        #endif
    }

    /// Cameras to choose from. Looking does not turn any of them on.
    public static func cameras() -> [Camera] {
        #if os(macOS)
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified)
            .devices.map { Camera(id: $0.uniqueID, name: $0.localizedName, isPhone: $0.isContinuityCamera) }
        #else
        []
        #endif
    }

    /// `id` picks one of `cameras()`. If it is unplugged, the default camera is used.
    public func start(_ position: Position, id: String? = nil) async throws {
        try await start(lens: position == .front ? .front : .wide, id: id)
    }

    /// Nil means the widest rear lens. If the lens is missing, see `Lens.order`, and `currentLens` tells which one it became.
    /// A Mac has no lens choice and only looks at `id`.
    public func start(lens: Lens?, id: String? = nil) async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw Failure.noPermission }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.configure(lens, id); done.resume() } catch { done.resume(throwing: error) }
            }
        }
    }

    /// Also while interrupted: otherwise the system would turn the camera back on when the interruption ends.
    public func stop() {
        queue.async {
            if self.session.isRunning || self.wanted { self.session.stopRunning() }
            self.wanted = false
        }
    }

    #if !os(iOS)
    private func configure(_ lens: Lens?, _ id: String?) throws {
        let position: Position = lens ?? .front == .front ? .front : .back
        guard let device = id.flatMap({ AVCaptureDevice(uniqueID: $0) }) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position == .front ? .front : .back)
                ?? AVCaptureDevice.default(for: .video) else { throw Failure.noCamera }
        self.device = device
        lock.withLock { _status = Status(id: device.uniqueID) }
        try arrange(device)
        wanted = true
        #if os(macOS)
        // macOS falls back to the preset's format unless the device stays locked until the session runs.
        if let fast = Self.fastFormat(device), (try? device.lockForConfiguration()) != nil {
            device.activeFormat = fast.format
            device.activeVideoMinFrameDuration = fast.duration
            device.activeVideoMaxFrameDuration = fast.duration
            session.startRunning()
            device.unlockForConfiguration()
        } else { session.startRunning() }
        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let fps = device.activeVideoMinFrameDuration.seconds > 0 ? 1 / device.activeVideoMinFrameDuration.seconds : 30
        // macOS gives apps no control over the shutter.
        lock.withLock { _status.summary = "\(device.localizedName), \(size.width)×\(size.height), up to \(Int(fps.rounded())) fps" }
        #else
        session.startRunning()
        #endif
    }
    #endif

    private func arrange(_ device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw Failure.noCamera }
        session.addInput(input)
        if session.outputs.isEmpty {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(output)
        }
        // Center Stage pans and zooms on its own, which the tracker would read as the player moving.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
        #if os(iOS)
        session.sessionPreset = .inputPriority
        try applyFormat(device)

        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        self.rotation = rotation
        applyRotation(rotation.videoRotationAngleForHorizonLevelCapture)
        rotationWatch = rotation.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] _, change in
            guard let self, let angle = change.newValue else { return }
            self.queue.async { self.applyRotation(angle) }
        }
        #else
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        #endif
        if let c = output.connection(with: .video), c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false
        }
        #if os(iOS)
        // Stabilization holds frames back, and crops and warps them.
        if let c = output.connection(with: .video), c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .off }
        #endif
    }

    #if os(macOS)
    /// A 50 to 60 fps format when the camera has one. Many Mac cameras stop at 30, and then the preset is right.
    private static func fastFormat(_ device: AVCaptureDevice) -> (format: AVCaptureDevice.Format, duration: CMTime)? {
        device.formats.compactMap { f -> (format: AVCaptureDevice.Format, duration: CMTime, width: Int32)? in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard d.height >= 720, d.width <= 1920, d.width * 9 >= d.height * 14,
                  let r = f.videoSupportedFrameRateRanges.filter({ $0.maxFrameRate >= 49 && $0.minFrameRate <= 61 }).max(by: { $0.maxFrameRate < $1.maxFrameRate }) else { return nil }
            return (f, r.maxFrameRate > 61 ? CMTime(value: 1, timescale: 60) : r.minFrameDuration, d.width)
        }.min { $0.width < $1.width }.map { ($0.format, $0.duration) }
    }
    #endif

    #if os(iOS)
    /// Only physical cameras. The dual and triple cameras would change lens on their own.
    private static func device(for lens: Lens) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = switch lens {
        case .ultraWide: [.builtInUltraWideCamera]
        case .wide: [.builtInWideAngleCamera]
        case .telephoto: [.builtInTelephotoCamera]
        // The widest first. TrueDepth pairs one lens with an infrared camera, so it cannot switch either.
        case .front: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTrueDepthCamera]
        }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: lens == .front ? .front : .back).devices.first
    }

    private static func find(_ lens: Lens?, _ id: String?) -> (device: AVCaptureDevice, lens: Lens, isFallback: Bool)? {
        if let id, let d = AVCaptureDevice(uniqueID: id), !d.isVirtualDevice || d.deviceType == .builtInTrueDepthCamera {
            return (d, d.position == .front ? .front : d.deviceType == .builtInUltraWideCamera ? .ultraWide : d.deviceType == .builtInTelephotoCamera ? .telephoto : .wide, false)
        }
        return Lens.order(from: lens).lazy.compactMap { l in device(for: l).map { ($0, l, l != lens ?? .preferred) } }.first
    }

    private func configure(_ lens: Lens?, _ id: String?) throws {
        guard let found = Self.find(lens, id) else { throw Failure.noCamera }
        device = found.device
        lock.withLock { _status = Status(id: found.device.uniqueID, lens: found.lens, isFallback: found.isFallback) }
        shutter = ShutterGovernor()
        thermal.update(Self.heat, at: hostTime())
        try arrange(found.device)
        wanted = true
        session.startRunning()
    }

    /// Takes effect at once when the camera is running.
    public func setQuality(_ q: CameraQuality) {
        queue.async {
            self.quality = q
            if self.wanted, let d = self.device { self.reformat(d) }
        }
    }

    private static var heat: HeatLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .serious
        }
    }

    /// Runs on the camera queue four times a second: cooler settings for a hot phone, a longer shutter for a dark room.
    private func adapt() {
        guard wanted, session.isRunning, let device else { return }
        let now = hostTime()
        if thermal.update(Self.heat, at: now) != appliedSteps { return reformat(device) }
        let old = shutter.limit
        guard shutter.update(iso: Double(device.iso), maxISO: Double(device.activeFormat.maxISO), offset: Double(device.exposureTargetOffset), at: now) != old,
              (try? device.lockForConfiguration()) != nil else { return }
        applyShutter(device)
        device.unlockForConfiguration()
        describe()
    }

    /// On failure the camera keeps its old format, and the next check tries again.
    private func reformat(_ device: AVCaptureDevice) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        try? applyFormat(device)
    }

    private func applyFormat(_ device: AVCaptureDevice) throws {
        // The camera's own correction is the only one, so the picture and the points found in it agree.
        let corrects = device.isGeometricDistortionCorrectionSupported
        let choices = device.formats.map { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return FormatChoice(width: Int(d.width), height: Int(d.height), maxFPS: f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0,
                                // Correction cuts off a little of the edges, and Apple reports what is left separately.
                                fieldOfView: Double(corrects ? f.geometricDistortionCorrectedVideoFieldOfView : f.videoFieldOfView), isBinned: f.isVideoBinned,
                                fullRange420: CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        }
        guard let cool = FormatChooser.pick(from: choices, preference: quality),
              let pick = FormatChooser.pick(from: choices, preference: thermal.quality(from: cool.quality)) else { throw Failure.noFormat }
        let format = device.formats[pick.index]

        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if device.activeFormat != format { device.activeFormat = format }
        if corrects { device.isGeometricDistortionCorrectionEnabled = true }
        // Fixed frame rate: it must not drop in dim light.
        let fps = Double(pick.quality.fps)
        var frame = CMTime(value: 1, timescale: CMTimeScale(fps))
        if let range = format.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) { frame = CMTimeMaximum(frame, range.minFrameDuration) }
        device.activeVideoMinFrameDuration = frame
        device.activeVideoMaxFrameDuration = frame
        tune(device)
        applyShutter(device)
        appliedSteps = thermal.steps

        let distortion: DistortionHandling = corrects ? (device.isGeometricDistortionCorrectionEnabled ? .correctedByCamera : .uncorrected)
            : device.deviceType == .builtInUltraWideCamera ? .uncorrected : .notNeeded
        lock.withLock { _status.format = choices[pick.index]; _status.fps = Int((1 / frame.seconds).rounded()); _status.distortion = distortion }
        describe()
    }

    /// The device must be locked. Each setting is skipped where the lens lacks it.
    private func tune(_ device: AVCaptureDevice) {
        // 0.5x comes from the lens itself, never from zoom.
        device.videoZoomFactor = 1
        // Many ultrawide lenses have fixed focus and support no focus mode that moves.
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isSmoothAutoFocusSupported { device.isSmoothAutoFocusEnabled = false }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        // HDR may merge two exposures, which doubles the edges of a fast hand.
        device.automaticallyAdjustsVideoHDREnabled = false
        if device.activeFormat.isVideoHDRSupported { device.isVideoHDREnabled = false }
        // Switching the boost on or off can drop frames.
        if device.isLowLightBoostSupported { device.automaticallyEnablesLowLightBoostWhenAvailable = false }
    }

    /// The device must be locked. The camera raises its sensitivity to make up for a short shutter. A new format resets this.
    private func applyShutter(_ device: AVCaptureDevice) {
        let limit = CMTime(value: 1, timescale: CMTimeScale((1 / shutter.limit).rounded())), f = device.activeFormat
        device.activeMaxExposureDuration = CMTimeMinimum(CMTimeMaximum(limit, f.minExposureDuration), f.maxExposureDuration)
    }

    /// Brings the field of view and the summary up to date.
    private func describe() {
        let turned = Int(output.connection(with: .video)?.videoRotationAngle ?? 0) % 180 == 90
        let limit = Int((1 / shutter.limit).rounded()), hot = appliedSteps > 0
        lock.withLock {
            guard let f = _status.format, let lens = _status.lens else { return }
            _status.fieldOfView = f.fieldOfView > 0 ? FieldOfView.across(sensor: f.fieldOfView, width: f.width, height: f.height, turned: turned) : nil
            var s = "\(lens.name)\(_status.isFallback ? " (the wanted lens is missing)" : ""), \(f.width)×\(f.height) at \(_status.fps) fps, \(Int(f.fieldOfView.rounded()))° wide"
            switch _status.distortion {
            case .correctedByCamera: s += ", straightened by the camera"
            case .uncorrected: s += ", edges not straightened"
            case .notNeeded: break
            }
            _status.summary = s + ", shutter up to 1/\(limit) s" + (hot ? ", lowered because the phone is hot" : "")
        }
    }

    private func applyRotation(_ angle: CGFloat) {
        guard let c = output.connection(with: .video), c.isVideoRotationAngleSupported(angle) else { return }
        c.videoRotationAngle = angle
        describe()
    }

    @objc private func interrupted(_ n: Notification) { queue.async { self.onInterruption?(true) } }

    /// The system restarts the session by itself.
    @objc private func interruptionEnded(_ n: Notification) { queue.async { self.onInterruption?(false) } }

    @objc private func failed(_ n: Notification) {
        let wasReset = (n.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code == .mediaServicesWereReset
        queue.async {
            guard self.wanted, !self.session.isRunning else { return }
            self.onInterruption?(true)
            // Only this error is known to go away by starting again. Others could loop.
            guard wasReset else { return }
            self.session.startRunning()
            if self.session.isRunning { self.onInterruption?(false) }
        }
    }
    #endif

    public func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        var time = CMSampleBufferGetPresentationTimeStamp(sample)
        if let clock = session.synchronizationClock { time = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock()) }
        #if os(iOS)
        // After this frame, not inside its callback: a new format has to wait for the callback to finish.
        if abs(time.seconds - lastCheck) >= 0.25 { lastCheck = time.seconds; queue.async { self.adapt() } }
        #endif
        onFrame?(buffer, time.seconds, hostTime() - time.seconds)
    }

    public func captureOutput(_ output: AVCaptureOutput, didDrop sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        onDrop?()
    }
}

/// Seconds on the clock that camera timestamps use.
public func hostTime() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
