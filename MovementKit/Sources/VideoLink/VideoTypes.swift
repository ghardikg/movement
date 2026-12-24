import CoreVideo
import Foundation

public enum VideoCodec: UInt8, Sendable, CaseIterable { case hevc, h264 }

/// A decoded or captured picture. Nobody writes to it any more, so it can cross threads.
public struct VideoPicture: @unchecked Sendable {
    public let buffer: CVPixelBuffer
    public init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
    public var width: Int { CVPixelBufferGetWidth(buffer) }
    public var height: Int { CVPixelBufferGetHeight(buffer) }
}

/// One step of the quality ladder.
public struct VideoRung: Sendable, Equatable {
    /// Pixels along the picture's short side. Pictures are never enlarged.
    public var side: Int
    /// Bits per second.
    public var bitrate: Int
    public init(side: Int, bitrate: Int) { self.side = side; self.bitrate = bitrate }

    public static let ladder = [
        VideoRung(side: 720, bitrate: 4_000_000), VideoRung(side: 720, bitrate: 6_000_000), VideoRung(side: 720, bitrate: 9_000_000),
        VideoRung(side: 1080, bitrate: 12_000_000), VideoRung(side: 1080, bitrate: 16_000_000), VideoRung(side: 1080, bitrate: 20_000_000),
    ]
    /// A size and rate that ordinary home Wi-Fi should carry from the first second.
    public static let first = 2
}

/// One compressed picture.
public struct EncodedFrame: Sendable, Equatable {
    /// Capture time on the sender's clock, bit for bit the time in the body packet, so the two pair exactly.
    public var time: Double
    public var codec: VideoCodec
    /// Decodable without any earlier frame.
    public var isKey: Bool
    /// How many frames back the frame this one builds on is. Frames in between can be lost without harm.
    public var back: UInt8
    /// Keyframes start with their parameter sets, so nothing else has to arrive first.
    public var data: Data
    /// Seconds.
    public var encodeTime: Double
    public init(time: Double, codec: VideoCodec, isKey: Bool, back: UInt8 = 1, data: Data, encodeTime: Double = 0) {
        self.time = time; self.codec = codec; self.isKey = isKey; self.back = back; self.data = data; self.encodeTime = encodeTime
    }
}

/// Seconds on the clock camera timestamps use.
public func videoClock() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// Parameter sets in front of the picture data: a count, then each with its length.
enum ParameterSets {
    static func pack(_ sets: [Data]) -> Data {
        var d = Data([UInt8(sets.count)])
        for s in sets { d.append(UInt8(s.count >> 8)); d.append(UInt8(s.count & 255)); d.append(s) }
        return d
    }
    /// The sets and what follows them. Nil for anything malformed.
    static func unpack(_ data: Data) -> (sets: [Data], rest: Data)? {
        var d = data[...]
        guard let n = d.popFirst(), n <= 8 else { return nil }
        var sets: [Data] = []
        for _ in 0..<n {
            guard let a = d.popFirst(), let b = d.popFirst() else { return nil }
            let size = Int(a) << 8 | Int(b)
            guard size > 0, d.count >= size else { return nil }
            sets.append(Data(d.prefix(size))); d = d.dropFirst(size)
        }
        return (sets, Data(d))
    }
}
