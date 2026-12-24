/// Holds bodies until the picture they were found in has arrived, and pictures until their bodies have.
///
/// Every body comes out exactly once and in order, because the tracker wants all of them. One comes out without a picture
/// when its picture was overtaken by a newer pair, or when the video has been gone for longer than `patience`.
public struct FramePairer<Body: Sendable, Picture: Sendable>: Sendable {
    public struct Output: Sendable {
        public var body: Body
        public var picture: Picture?
        /// How much older than this body the newest picture handed out is, in seconds. 0 for a pair, nil before the first
        /// picture. Bodies must not be drawn over a picture that is noticeably older.
        public var pictureAge: Double?
    }

    public static var pictureLimit: Int { 3 }
    static var bodyLimit: Int { 12 }
    let patience: Double
    /// False while bodies go straight through.
    public private(set) var isPairing = false
    /// Pictures that came too late for their body, or never got one.
    public private(set) var stalePictures = 0

    private var bodies: [(time: Double, body: Body, arrived: Double)] = []
    private var pictures: [(time: Double, picture: Picture)] = []
    /// Bodies that went out alone lately, to see how far behind the video runs.
    private var alone: [(time: Double, arrived: Double)] = []
    private var lastBody = -Double.infinity, lastPicture: Double?
    private var newestPicture = -Double.infinity
    private var punctual = 0

    public init(patience: Double = 0.15) { self.patience = patience }

    public mutating func add(body: Body, time: Double, now: Double) -> [Output] {
        guard time > max(lastBody, bodies.last?.time ?? -.infinity) else { return [] }
        bodies.append((time, body, now))
        var out = match()
        if !isPairing || bodies.count > Self.bodyLimit || bodies.first.map({ now - $0.arrived > patience }) == true {
            if isPairing { isPairing = false; punctual = 0 }
            for b in bodies {
                out.append(Output(body: b.body, picture: nil, pictureAge: lastPicture.map { b.time - $0 }))
                lastBody = b.time
                alone.append((b.time, b.arrived))
            }
            if alone.count > 32 { alone.removeFirst(alone.count - 32) }
            bodies = []
        }
        return out
    }

    public mutating func add(picture: Picture, time: Double, now: Double) -> [Output] {
        guard time > newestPicture else { stalePictures += 1; return [] }
        newestPicture = time
        if time <= lastBody {
            stalePictures += 1
            // The video is back. Wait for it again once it has kept up a few times, with some room to spare.
            if !isPairing, let b = alone.last(where: { $0.time == time }) {
                punctual = now - b.arrived < patience * 0.6 ? punctual + 1 : 0
                if punctual >= 3 { isPairing = true }
            }
            return []
        }
        pictures.append((time, picture))
        if pictures.count > Self.pictureLimit { pictures.removeFirst(); stalePictures += 1 }
        return match()
    }

    /// A different phone, whose clock has nothing to do with the last one's.
    public mutating func reset() { self = Self(patience: patience) }

    private mutating func match() -> [Output] {
        guard let last = bodies.lastIndex(where: { b in pictures.contains { $0.time == b.time } }) else { return [] }
        var out: [Output] = []
        for b in bodies[...last] {
            let p = pictures.first { $0.time == b.time }
            if p != nil { lastPicture = b.time }
            out.append(Output(body: b.body, picture: p?.picture, pictureAge: lastPicture.map { b.time - $0 }))
            lastBody = b.time
        }
        bodies.removeSubrange(...last)
        let before = pictures.count
        pictures.removeAll { $0.time <= lastBody }
        stalePictures += before - pictures.count - out.count { $0.picture != nil }
        isPairing = true
        return out
    }
}
