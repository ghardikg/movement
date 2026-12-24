/// Picks the step of the quality ladder. Down at once when the network struggles, up slowly when it has long been fine.
public struct VideoQualityController: Sendable {
    public struct Input: Sendable {
        /// Share of pieces lost, 0...1.
        public var loss: Double
        /// Seconds. How much longer than at its best the network takes now, which is what is waiting in its queues.
        public var queueDelay: Double
        public var roundTrip: Double?
        /// Share of frames the encoder or the sending side had to drop, 0...1.
        public var drops: Double
        public init(loss: Double = 0, queueDelay: Double = 0, roundTrip: Double? = nil, drops: Double = 0) {
            self.loss = loss; self.queueDelay = queueDelay; self.roundTrip = roundTrip; self.drops = drops
        }
    }

    public private(set) var rung: Int
    /// The highest step allowed, for a small camera picture or a hot phone.
    public var top: Int { didSet { rung = min(rung, top) } }
    private var lastDelay = 0.0, bestTrip = Double.infinity
    private var strikes = 0
    private var changed = -Double.infinity, steppedUp = -Double.infinity, calmSince: Double?
    /// Seconds of calm before trying a step up. Doubles each time that turned out to be too much.
    private(set) var patience = 4.0

    public init(rung: Int = VideoRung.first, top: Int = VideoRung.ladder.count - 1) { self.rung = min(rung, top); self.top = top }

    /// Call a few times a second. Returns the step to use from now on.
    public mutating func update(_ i: Input, now: Double) -> Int {
        let isRising = i.queueDelay > lastDelay + 0.002
        lastDelay = i.queueDelay
        if let r = i.roundTrip { bestTrip = min(bestTrip, r) }
        let trip = i.roundTrip.map { $0 - bestTrip } ?? 0

        let isSevere = i.loss > 0.1 || i.queueDelay > 0.06 || trip > 0.12
        let isBad = isSevere || i.loss > 0.025 || i.queueDelay > 0.03 || (i.queueDelay > 0.015 && isRising) || trip > 0.05 || i.drops > 0.15
        // Between good and bad nothing changes, so it cannot swing back and forth.
        let isGood = i.loss < 0.01 && i.queueDelay < 0.01 && trip < 0.025 && i.drops < 0.03

        strikes = isBad ? strikes + 1 : 0
        if !isGood { calmSince = nil } else if calmSince == nil { calmSince = now }

        // One bad moment is a hiccup, two in a row are a trend. After a step down, give it time to show.
        if isBad, isSevere || strikes >= 2, now - changed > 0.5 || (isSevere && now - changed > 0.3) {
            if now - steppedUp < 6 { patience = min(patience * 2, 60) }
            move(isSevere ? -2 : -1, now)
        } else if let since = calmSince, now - max(since, changed) > patience, rung < top {
            // A long stretch without trouble forgives earlier failures.
            if now - steppedUp > 60 { patience = 4 }
            move(1, now); steppedUp = now
        }
        return rung
    }

    private mutating func move(_ by: Int, _ now: Double) { rung = min(max(rung + by, 0), top); changed = now; strikes = 0 }
}
