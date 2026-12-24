import Foundation
import simd

/// Lets a raised hand move a pointer over menus, and spots the few poses that work as buttons. Pure logic.
public struct HandPointer: Sendable {
    public struct Cursor: Sendable, Equatable {
        /// 0...1 across the screen, from the top left.
        public var at: Vec
        public var player: Int
        public var side: Side
    }
    public private(set) var cursor: Cursor?
    private var raised: [Int: Double] = [:]
    private var lostAt = 0.0
    private var last = 0.0

    public init() {}

    /// A hand counts once it has been held up in front for a moment. Whoever pointed first keeps the pointer until they lower it.
    @discardableResult
    public mutating func update(_ poses: [PlayerPose], time: Double) -> Cursor? {
        let dt = min(max(time - last, 0), 0.1); last = time
        var best: (cursor: Cursor, score: Double)?
        for p in poses where p.isVisible {
            guard let neck = p.position(.neck), let hip = p.position(.root) ?? p.position(.leftHip) else { continue }
            for s in Side.allCases {
                let key = p.id * 2 + s.rawValue
                guard let wrist = p.joints[s.wrist], !wrist.isInferred, wrist.confidence > 0.25, let hand = p.hand(s) else { raised[key] = nil; continue }
                let isMine = cursor?.player == p.id && cursor?.side == s
                // Above the middle of the trunk to begin, and a little lower is still fine afterwards.
                let line = neck.y + (hip.y - neck.y) * (isMine ? 0.95 : 0.55)
                guard hand.y < line else { raised[key] = nil; continue }
                let since = raised[key] ?? time; raised[key] = since
                guard isMine || time - since > 0.35 else { continue }
                // A comfortable patch in front of the shoulder covers the whole screen, so nobody has to stretch.
                let shoulder = p.position(s.shoulder) ?? neck, out = s == .left ? -1.0 : 1.0
                let v = (hand - shoulder) / p.torso
                let x = 0.5 + (v.x - out * 0.25) / 1.7, y = 0.5 + (v.y - 0.02) / 1.15
                let c = Cursor(at: Vec(min(max(x, 0), 1), min(max(y, 0), 1)), player: p.id, side: s)
                let score = (isMine ? 10 : 0) + (cursor?.player == p.id ? 2 : 0) + (neck.y - hand.y) / p.torso
                if score > best?.score ?? -.infinity { best = (c, score) }
            }
        }
        if let b = best?.cursor {
            if let old = cursor, old.player == b.player, old.side == b.side {
                // Steady when the hand rests, quick when it moves.
                let d = simd_distance(old.at, b.at), k = min(1, dt * (5 + 90 * d))
                cursor = Cursor(at: old.at + (b.at - old.at) * k, player: b.player, side: b.side)
            } else { cursor = b }
            lostAt = time
        } else if time - lostAt > 0.3 { cursor = nil }
        return cursor
    }
}

/// Fills up while the pointer rests on one thing. Needs to leave before the same thing can be chosen again.
public struct DwellSelector: Sendable {
    public var duration = 1.1
    public private(set) var target: String?
    public private(set) var progress = 0.0
    private var spent: String?
    private var last = 0.0
    private var since = 0.0
    public init(duration: Double = 1.1) { self.duration = duration }

    /// Returns the target once it is chosen.
    public mutating func update(over: String?, time: Double) -> String? {
        let dt = min(max(time - last, 0), 0.1); last = time
        if over != spent { spent = nil }
        guard let over, spent == nil else {
            // A short slip off the edge only costs a little.
            progress = max(0, progress - dt / duration * 3)
            if progress == 0 { target = nil }
            return nil
        }
        if over != target { target = over; progress = 0; since = time }
        // The first quarter second does not count, so passing over things does nothing.
        guard time - since > 0.25 else { return nil }
        progress = min(1, progress + dt / duration)
        guard progress >= 1 else { return nil }
        spent = over; progress = 0; target = nil
        return over
    }
}

/// Poses that work as buttons during a game. They have to be held, and are unlike anything the games ask for.
public struct PoseButtons: Sendable {
    public enum Button: String, Sendable { case pause, again }
    public struct Held: Sendable, Equatable { public var button: Button; public var player: Int; public var progress: Double }
    public private(set) var held: Held?
    public var duration = 1.4
    private var since = 0.0, spent = false, seenAt = 0.0
    public init() {}

    /// Returns a button once, when it has been held long enough.
    public mutating func update(_ poses: [PlayerPose], time: Double) -> Button? {
        guard let (b, p) = poses.lazy.compactMap({ p in Self.read(p).map { ($0, p.id) } }).first else {
            if time - seenAt > 0.2 { held = nil; spent = false }
            return nil
        }
        seenAt = time
        if held?.button != b || held?.player != p { held = Held(button: b, player: p, progress: 0); since = time; spent = false }
        guard !spent else { return nil }
        held!.progress = min(1, (time - since) / duration)
        if held!.progress >= 1 { spent = true; held!.progress = 0; return b }
        return nil
    }

    static func read(_ p: PlayerPose) -> Button? {
        guard p.isVisible, let la = arm(p, .left), let ra = arm(p, .right) else { return nil }
        // Left arm straight out, halfway down, and the right one hanging: pause.
        if la.isStraight, (28...62).contains(la.below), ra.below > 72 { return .pause }
        // Both arms straight up.
        if la.below < -62, ra.below < -62, la.isStraight, ra.isStraight, la.length > 0.7 * p.torso, ra.length > 0.7 * p.torso { return .again }
        return nil
    }
    /// Degrees below horizontal, pointing away from the body.
    private static func arm(_ p: PlayerPose, _ s: Side) -> (below: Double, isStraight: Bool, length: Double)? {
        guard let a = p.joints[s.shoulder], let b = p.joints[s.elbow], let c = p.joints[s.wrist], !b.isInferred, !c.isInferred, c.confidence > 0.25 else { return nil }
        let out = s == .left ? -1.0 : 1.0, d = c.position - a.position, u = b.position - a.position, f = c.position - b.position
        let below = atan2(d.y, max(d.x * out, 0.0001)) * 180 / .pi
        let bend = simd_dot(simd_normalize(u), simd_normalize(f))
        return (below, bend > 0.88, simd_length(d))
    }
}
