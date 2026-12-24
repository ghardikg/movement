import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Turns compressed frames back into pictures the graphics chip can use without copying. Call it from one queue.
public final class VideoDecoder: @unchecked Sendable {
    public struct Decoded: Sendable { public var picture: VideoPicture; public var time: Double; public var decodeTime: Double }

    private let onPicture: @Sendable (Decoded) -> Void
    private let onFailure: @Sendable () -> Void
    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var isBroken = true

    /// Both are called on the decoder's own thread. After `onFailure`, everything up to the next keyframe is ignored.
    public init(onPicture: @escaping @Sendable (Decoded) -> Void, onFailure: @escaping @Sendable () -> Void) {
        self.onPicture = onPicture; self.onFailure = onFailure
    }
    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    public func decode(_ f: EncodedFrame) {
        guard let (sets, body) = ParameterSets.unpack(f.data), !body.isEmpty else { return fail() }
        if f.isKey {
            guard prepare(sets, f.codec) else { return fail() }
            lock.withLock { isBroken = false }
        }
        guard !lock.withLock({ isBroken }), let session, let format, let sample = Self.sample(body, format, f.time) else { return fail() }
        let start = videoClock()
        // No temporal processing: every picture comes out as soon as it is ready.
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: ._EnableAsynchronousDecompression, infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard let self else { return }
            guard status == noErr, let image else { return self.fail() }
            self.onPicture(Decoded(picture: VideoPicture(image), time: f.time, decodeTime: videoClock() - start))
        }
        if status != noErr { fail() }
    }

    private func fail() { lock.withLock { isBroken = true }; onFailure() }

    private func prepare(_ sets: [Data], _ codec: VideoCodec) -> Bool {
        guard !sets.isEmpty, let new = Self.describe(sets, codec) else { return false }
        if let session, let format, CMFormatDescriptionEqual(format, otherFormatDescription: new) || VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: new) {
            self.format = new
            return true
        }
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session); VTDecompressionSessionInvalidate(session) }
        session = nil
        let picture: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                        kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]]
        let hardware = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: new, decoderSpecification: hardware, imageBufferAttributes: picture as CFDictionary,
                                           outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { return false }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = new
        return true
    }

    private static func describe(_ sets: [Data], _ codec: VideoCodec) -> CMVideoFormatDescription? {
        // One block of memory, so every pointer stays valid during the call.
        let all = sets.reduce(Data(), +)
        return all.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            var at = 0, out: CMVideoFormatDescription?
            let pointers = sets.map { s in defer { at += s.count }; return base + at }, sizes = sets.map(\.count)
            let status = codec == .hevc
                ? CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &out)
                : CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers, parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &out)
            return status == noErr ? out : nil
        }
    }

    private static func sample(_ body: Data, _ format: CMVideoFormatDescription, _ time: Double) -> CMSampleBuffer? {
        var block: CMBlockBuffer?, out: CMSampleBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: body.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: body.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              body.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: body.count) }) == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 1_000_000), decodeTimeStamp: .invalid), size = body.count
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &out)
        return out
    }
}
