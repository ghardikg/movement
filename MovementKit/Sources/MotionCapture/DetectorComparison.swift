import AVFoundation
import MotionCore
import simd

/// Saves a few seconds of camera video so several detectors can be judged on exactly the same frames.
public final class ClipRecorder: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    public let url: URL

    public init(width: Int, height: Int) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("tracking-\(UUID().uuidString).mov")
        writer = try AVAssetWriter(url: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 30_000_000],
        ])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
    }

    /// Call from one queue only.
    public func add(_ buffer: CVPixelBuffer, time: Double) {
        let t = CMTime(seconds: time, preferredTimescale: 90_000)
        if writer.status == .unknown { writer.startWriting(); writer.startSession(atSourceTime: t) }
        if writer.status == .writing, input.isReadyForMoreMediaData { adaptor.append(buffer, withPresentationTime: t) }
    }

    public func finish() async throws {
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}

public struct DetectorResult: Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var frames = 0
    public var medianMs = 0.0, worstMs = 0.0
    /// Share of frames with at least one body.
    public var found = 0.0
    /// Share of wrists seen, over all frames.
    public var wrists = 0.0
    /// Wobble of slow joints before and after the tracker, thousandths of a torso.
    public var rawJitter: Double?, trackedJitter: Double?
    public var losses = 0
}

public enum DetectorComparison {
    /// Runs each detector alone over the same clip. There is no ground truth here, so this measures speed,
    /// coverage and steadiness, not accuracy.
    public static func run(clip: URL, detectors: [BodyDetecting], progress: (Double) -> Void = { _ in }) async throws -> [DetectorResult] {
        var results: [DetectorResult] = []
        for (n, detector) in detectors.enumerated() {
            let tracker = BodyTracker(), metrics = TrackingMetrics()
            var ms: [Double] = [], found = 0, wrists = 0
            try await eachFrame(of: clip) { buffer, t, share in
                let start = hostTime()
                let raw = try detector.detect(buffer)
                let took = hostTime() - start
                ms.append(took * 1000)
                let players = tracker.update(raw, time: t)
                metrics.add(raw: raw, players: players, time: t, inference: took, latency: took)
                if !raw.isEmpty { found += 1 }
                if let body = raw.max(by: { ($0.joints[.neck]?.confidence ?? 0) < ($1.joints[.neck]?.confidence ?? 0) }) {
                    wrists += [Joint.leftWrist, .rightWrist].count { (body.joints[$0]?.confidence ?? 0) >= 0.3 }
                }
                progress((Double(n) + share) / Double(detectors.count))
            }
            guard !ms.isEmpty else { continue }
            let sorted = ms.sorted(), report = metrics.report()
            results.append(DetectorResult(name: detector.name, frames: ms.count, medianMs: sorted[ms.count / 2],
                                          worstMs: sorted[ms.count * 95 / 100],
                                          found: Double(found) / Double(ms.count), wrists: Double(wrists) / Double(2 * ms.count),
                                          rawJitter: report.rawJitter, trackedJitter: report.trackedJitter, losses: report.losses))
        }
        return results
    }

    /// Hands over every frame of a clip with its time and how far through the clip it is, 0...1.
    static func eachFrame(of clip: URL, _ body: (CVPixelBuffer, Double, Double) throws -> Void) async throws {
        let asset = AVURLAsset(url: clip)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return }
        let length = max(0.1, try await asset.load(.duration).seconds)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        reader.add(output)
        reader.startReading()
        var first: Double?
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if first == nil { first = t }
            try autoreleasepool { try body(buffer, t, min(1, (t - first!) / length)) }
            await Task.yield()
        }
        // A clip that cannot be read to the end must not count as a short one.
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
    }

    /// Marks each detector on the same recorded clips of a person following the prompts.
    public static func benchmark(clips: [(stage: BenchmarkStage, url: URL)], detectors: [BodyDetecting],
                                 progress: (String, Double) -> Void = { _, _ in }) async throws -> (summaries: [BenchmarkSummary], traces: [BenchmarkTrace]) {
        var summaries: [BenchmarkSummary] = [], traces: [BenchmarkTrace] = []
        for (n, detector) in detectors.enumerated() {
            var scores: [BenchmarkScore] = []
            for (k, clip) in clips.enumerated() {
                var frames: [BenchmarkFrame] = []
                try await eachFrame(of: clip.url) { buffer, t, share in
                    let start = hostTime()
                    let bodies = try detector.detect(buffer)
                    frames.append(BenchmarkFrame(time: t, bodies: bodies, inference: hostTime() - start))
                    progress(detector.name, (Double(n) + (Double(k) + share) / Double(clips.count)) / Double(detectors.count))
                }
                scores.append(Benchmark.score(clip.stage, frames: frames))
                traces.append(BenchmarkTrace(detector: detector.name, stage: clip.stage, frames: frames))
            }
            summaries.append(BenchmarkSummary(detector: detector.name, stages: scores))
        }
        return (summaries, traces)
    }
}
