import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Compresses camera pictures on the chip's video encoder, one in, one out, never holding any back.
public final class VideoEncoder: @unchecked Sendable {
    private struct Shape: Equatable { var width: Int32, height: Int32 }

    private let queue = DispatchQueue(label: "movement.video.encode", qos: .userInteractive)
    private let lock = NSLock()
    private let onFrame: @Sendable (EncodedFrame) -> Void
    /// What to try, best first. The first that opens is kept.
    private var choices: [(codec: VideoCodec, lowLatency: Bool)]

    // On the queue
    private var session: VTCompressionSession?
    private var shape = Shape(width: 0, height: 0)
    private var appliedRate = 0
    // Under the lock
    private var rung = VideoRung.ladder[VideoRung.first]
    private var wantsKey = true
    private var pending = 0, submitted = 0.0, generation = 0
    private var sinceNeeded = 0
    /// The first picture of a session can take over a second. Giving up on it then would start the same wait again, for ever.
    private var isWarm = false
    private var counts = (taken: 0, dropped: 0)
    private var opened: (codec: VideoCodec, lowLatency: Bool)?

    /// `onFrame` is called on the encoder's own thread, in order.
    public init(codec: VideoCodec = .hevc, lowLatency: Bool = true, onFrame: @escaping @Sendable (EncodedFrame) -> Void) {
        self.onFrame = onFrame
        // Low-latency rate control keeps keyframes about as small as other frames. Not every chip has it for HEVC.
        choices = (codec == .hevc ? [.hevc, .h264] : [VideoCodec.h264]).flatMap { lowLatency ? [($0, true), ($0, false)] : [($0, false)] }
    }
    deinit { if let session { VTCompressionSessionInvalidate(session) } }

    /// Frames offered and frames refused, since the start.
    public var totals: (taken: Int, dropped: Int) { lock.withLock { counts } }
    /// What the hardware agreed to. Nil before the first picture.
    public var mode: (codec: VideoCodec, lowLatency: Bool)? { lock.withLock { opened } }

    public func requestKeyframe() { lock.withLock { wantsKey = true } }
    /// A new rate applies to the next picture. A new size also starts with a keyframe.
    public func apply(_ r: VideoRung) { lock.withLock { rung = r } }
    /// Gives the hardware back. The next picture opens it again.
    public func stop() { queue.async { [self] in close() } }

    /// Returns at once. False when the encoder is still busy, because the next picture is worth more than a queue.
    @discardableResult
    public func encode(_ buffer: CVPixelBuffer, time: Double) -> Bool {
        let now = videoClock(), picture = VideoPicture(buffer)
        let (isFree, isStuck) = lock.withLock {
            counts.taken += 1
            // One in the hardware and one behind it. A slow encoder then still gets every slot it can use.
            guard pending < 2 else { counts.dropped += 1; return (false, now - submitted > (isWarm ? 1 : 4)) }
            pending += 1; submitted = now
            return (true, false)
        }
        // iOS takes the encoder away in the background, and answers may then never come.
        if isStuck { stop() }
        if isFree { queue.async { [self] in submit(picture, time, now) } }
        return isFree
    }

    private func submit(_ p: VideoPicture, _ time: Double, _ start: Double) {
        let r = lock.withLock { rung }
        let scale = min(1, Double(r.side) / Double(max(1, min(p.width, p.height))))
        func even(_ v: Int) -> Int32 { Int32((Double(v) * scale / 2).rounded()) * 2 }
        let wanted = Shape(width: even(p.width), height: even(p.height))
        if session == nil || shape != wanted {
            close(); lock.withLock { pending = 1 }
            guard open(wanted, r) else { lock.withLock { pending = 0; counts.dropped += 1 }; return }
        }
        guard let session, let codec = mode?.codec else { return }
        if appliedRate != r.bitrate { setRate(session, r.bitrate) }
        let (isKey, mine) = lock.withLock { let k = wantsKey; wantsKey = false; return (k, generation) }
        // Pictures of another size are scaled by the session itself, on the hardware.
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: p.buffer, presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 1_000_000), duration: .invalid,
            frameProperties: isKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil
        ) { [weak self] status, _, sample in self?.finish(status, sample, codec, time, start, mine, isKey) }
        if status != noErr { close() }
    }

    private func finish(_ status: OSStatus, _ sample: CMSampleBuffer?, _ codec: VideoCodec, _ time: Double, _ start: Double, _ from: Int, _ askedKey: Bool) {
        guard lock.withLock({ if generation == from { pending = max(0, pending - 1); isWarm = true }; return generation == from }) else { return }
        guard status == noErr, let sample, let (body, isKey, isNeeded) = Self.unpack(sample, codec) else {
            lock.withLock { counts.dropped += 1; if askedKey { wantsKey = true } }
            if status != noErr { stop() }
            return
        }
        let back = lock.withLock {
            sinceNeeded = isKey ? 1 : sinceNeeded + 1
            defer { if isNeeded { sinceNeeded = 0 } }
            return UInt8(clamping: sinceNeeded)
        }
        onFrame(EncodedFrame(time: time, codec: codec, isKey: isKey, back: back, data: body, encodeTime: videoClock() - start))
    }

    private func close() {
        if let session { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid); VTCompressionSessionInvalidate(session) }
        session = nil
        lock.withLock { pending = 0; generation += 1; wantsKey = true; isWarm = false }
    }

    private func open(_ s: Shape, _ r: VideoRung) -> Bool {
        while let c = choices.first {
            var spec: [CFString: Any] = [:]
            #if os(macOS)
            // Phones have no other kind. A Mac could quietly fall back to its processor.
            spec[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder] = true
            #endif
            if c.lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
            var made: VTCompressionSession?
            let type = c.codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
            let status = VTCompressionSessionCreate(allocator: nil, width: s.width, height: s.height, codecType: type, encoderSpecification: spec as CFDictionary,
                                                    imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
            if status == noErr, let made {
                // Not every encoder knows every setting, and the ones it does not know are only refinements.
                for (key, value) in [
                    (kVTCompressionPropertyKey_RealTime, true), (kVTCompressionPropertyKey_AllowFrameReordering, false),
                    (kVTCompressionPropertyKey_MaxFrameDelayCount, 0), (kVTCompressionPropertyKey_ExpectedFrameRate, 60),
                    // Keyframes only when the other side asks. A regular one would be a regular spike.
                    (kVTCompressionPropertyKey_MaxKeyFrameInterval, 1_000_000),
                    (kVTCompressionPropertyKey_ProfileLevel, c.codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel),
                ] as [(CFString, Any)] { VTSessionSetProperty(made, key: key, value: value as CFTypeRef) }
                if c.lowLatency {
                    // Every second frame is one nothing else builds on, so losing it costs one picture and no keyframe.
                    VTSessionSetProperty(made, key: kVTCompressionPropertyKey_BaseLayerFrameRateFraction, value: 0.5 as CFTypeRef)
                    // Left alone, the other half gets nearly all the bits, and those big frames take twice as long to arrive.
                    VTSessionSetProperty(made, key: kVTCompressionPropertyKey_BaseLayerBitRateFraction, value: 0.6 as CFTypeRef)
                } else { VTSessionSetProperty(made, key: kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, value: kCFBooleanTrue) }
                setRate(made, r.bitrate)
                VTCompressionSessionPrepareToEncodeFrames(made)
                session = made; shape = s
                lock.withLock { opened = c; wantsKey = true; sinceNeeded = 0 }
                return true
            }
            // Try the last choice again next time: the hardware may only be busy.
            if choices.count == 1 { return false }
            choices.removeFirst()
        }
        return false
    }

    private func setRate(_ s: VTCompressionSession, _ bits: Int) {
        appliedRate = bits
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bits as CFTypeRef)
        // At most half as much again in any quarter second.
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_DataRateLimits, value: [Double(bits) / 8 * 0.25 * 1.5, 0.25] as CFArray)
    }

    private static func unpack(_ s: CMSampleBuffer, _ codec: VideoCodec) -> (Data, isKey: Bool, isNeeded: Bool)? {
        guard let block = CMSampleBufferGetDataBuffer(s), let format = CMSampleBufferGetFormatDescription(s) else { return nil }
        let info = (CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]])?.first
        let isKey = info?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        var sets: [Data] = []
        if isKey {
            var count = 0, i = 0
            repeat {
                var p: UnsafePointer<UInt8>?, size = 0
                let ok = codec == .hevc
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                guard ok == noErr, let p, size > 0, size < 65_536, count <= 8 else { return nil }
                sets.append(Data(bytes: p, count: size)); i += 1
            } while i < count
        }
        var d = ParameterSets.pack(sets)
        let head = d.count, size = CMBlockBufferGetDataLength(block)
        d.count += size
        let copied = d.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress! + head) }
        return copied == noErr ? (d, isKey, info?[kCMSampleAttachmentKey_IsDependedOnByOthers] as? Bool != false) : nil
    }
}
