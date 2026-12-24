import Foundation

/// One real lens. Never a virtual camera, which would switch lenses by itself in the middle of a game.
public enum Lens: String, CaseIterable, Codable, Sendable {
    case ultraWide, wide, telephoto, front

    public var name: String {
        switch self {
        case .ultraWide: "Rear 0.5x ultrawide"
        case .wide: "Rear 1x"
        case .telephoto: "Rear telephoto"
        case .front: "Front"
        }
    }

    /// The 0.5x lens sees a whole body from closest by, which is what a living room needs.
    public static let preferred = Lens.ultraWide

    /// Lenses to try, best first, when `wanted` may be missing on this phone.
    public static func order(from wanted: Lens?) -> [Lens] {
        let first = wanted ?? preferred
        return [first] + [.wide, .front, .ultraWide, .telephoto].filter { $0 != first }
    }
}

public enum CameraQuality: String, CaseIterable, Codable, Sendable {
    case automatic, p720x30, p720x60, p1080x30, p1080x60

    public var height: Int { self == .p720x30 || self == .p720x60 ? 720 : 1080 }
    public var fps: Int { self == .p720x30 || self == .p1080x30 ? 30 : 60 }

    /// From most to least heat. The detector runs once per frame, so frame rate costs more than pixels.
    static let ladder: [CameraQuality] = [.p1080x60, .p720x60, .p1080x30, .p720x30]

    /// The next cooler setting, or nil at the bottom.
    public var lower: CameraQuality? {
        let i = Self.ladder.firstIndex(of: self) ?? 0
        return i + 1 < Self.ladder.count ? Self.ladder[i + 1] : nil
    }
}

/// What matters about a camera format, free of AVFoundation so the choice can be tested.
public struct FormatChoice: Sendable, Equatable {
    public var width: Int, height: Int
    public var maxFPS: Double
    /// Horizontal, in degrees, after any distortion correction the camera will do.
    public var fieldOfView: Double
    public var isBinned: Bool
    /// 8-bit 420f, which the detectors read as it is. Anything else would need a conversion.
    public var fullRange420: Bool

    public init(width: Int, height: Int, maxFPS: Double, fieldOfView: Double, isBinned: Bool = false, fullRange420: Bool = true) {
        self.width = width; self.height = height; self.maxFPS = maxFPS
        self.fieldOfView = fieldOfView; self.isBinned = isBinned; self.fullRange420 = fullRange420
    }

    var isWidescreen: Bool { abs(Double(width) / Double(max(height, 1)) - 16.0 / 9) < 0.02 }
}

public enum FormatChooser {
    public struct Pick: Sendable, Equatable {
        /// Position in the list that was given.
        public var index: Int
        /// The setting it satisfies, which is lower than asked when the camera cannot do better.
        public var quality: CameraQuality
    }

    public static func best(from formats: [FormatChoice], preference: CameraQuality) -> FormatChoice? {
        pick(from: formats, preference: preference).map { formats[$0.index] }
    }

    /// The asked setting, else the nearest cooler one, else a hotter one. Never above 1080p: it only adds heat, the detector scales down anyway.
    public static func pick(from formats: [FormatChoice], preference: CameraQuality) -> Pick? {
        let ladder = CameraQuality.ladder, start = ladder.firstIndex(of: preference) ?? 0
        let order = Array(ladder[start...]) + ladder[..<start].reversed()
        for widescreen in [true, false] {
            for q in order {
                let fits = formats.indices.filter { i in
                    let f = formats[i]
                    // 59.94 counts as 60.
                    return f.fullRange420 && f.height == q.height && f.width <= 1920 && f.maxFPS >= Double(q.fps) - 0.5 && (f.isWidescreen || !widescreen)
                }
                if let best = fits.max(by: { worse(formats[$0], formats[$1]) }) { return Pick(index: best, quality: q) }
            }
        }
        return nil
    }

    /// Widest first. Among equals the slowest format that is fast enough, because the 120 and 240 fps ones trade picture quality for speed we do not use.
    private static func worse(_ a: FormatChoice, _ b: FormatChoice) -> Bool {
        let wa = a.fieldOfView.rounded(), wb = b.fieldOfView.rounded()
        if wa != wb { return wa < wb }
        if a.maxFPS != b.maxFPS { return a.maxFPS > b.maxFPS }
        return a.isBinned && !b.isBinned
    }
}
