import Foundation
import MotionCore
import simd

/// What counts as hitting an orb. Distances are in torsos, times in seconds.
public struct HitRules: Sendable, Equatable, Codable {
    public var name: String
    /// How close the middle of the fist has to come to the middle of the orb. The drawn orb and fist touch at 0.47.
    public var radius: Double
    /// How long before and after the beat a hit still counts.
    public var early: Double
    public var late: Double
    /// A punch: this fast at some point within `speedMemory`, and moved this far towards the orb.
    public var minSpeed: Double
    public var speedMemory: Double
    public var minTravel: Double
    public var minApproach: Double
    /// Below this the wrist counts as not seen. Up to `doubt` it counts, but with a smaller hitbox.
    public var minConfidence: Double
    public var doubt: Double
    /// How long a hand that vanished mid-punch may keep hitting on momentum.
    public var guessTime: Double
    /// When a hand comes back within this time, the path across the gap counts too. 0 turns that off.
    public var maxGap: Double
    /// How long a newly found hand has to wait before it can score.
    public var settle: Double

    /// The smaller hitbox for guessed or doubtful hands.
    static let doubtScale = 0.8

    public static let standard = HitRules(name: "Standard", radius: 0.42 * 1.3, early: 0.26, late: 0.30, minSpeed: 1.3, speedMemory: 0.16,
                                          minTravel: 0.2, minApproach: 0.15, minConfidence: 0.15, doubt: 0.3, guessTime: 0.07, maxGap: 0.25, settle: 0)
    /// The rules before 24 December 2026, kept for comparison.
    public static let previous = HitRules(name: "Before this fix", radius: 0.42, early: 0.24, late: 0.24, minSpeed: 1.6, speedMemory: 0,
                                          minTravel: 0.22, minApproach: 0, minConfidence: 0.25, doubt: 0, guessTime: 0.05, maxGap: 0, settle: 0.08)
    /// The new detection with the old hitbox and timing: shows what the detection alone changes.
    public static let sameSize = standard.with(name: "New, old hitbox size") { $0.radius = 0.42; $0.early = 0.24; $0.late = 0.24 }
    public static let presets = [previous, sameSize, standard.sized(1.2, "Hitbox +20%"), standard, standard.sized(1.35, "Hitbox +35%"),
                                 standard.with(name: "More timing slack") { $0.early += 0.08; $0.late += 0.08 }]

    public func with(name: String, _ change: (inout HitRules) -> Void) -> HitRules { var r = self; r.name = name; change(&r); return r }
    /// `scale` is relative to the original 0.42 hitbox.
    public func sized(_ scale: Double, _ name: String) -> HitRules { with(name: name) { $0.radius = 0.42 * scale } }
}

/// One moment of a hand's path.
public struct HandPoint: Sendable {
    public enum Sight: Sendable { case seen, doubtful, guessed }
    public var time: Double
    public var wrist: Vec
    public var fist: Vec
    public var fromBody: Vec
    public var speed: Double
    public var confidence: Double
    public var sight: Sight
}

public enum MissReason: String, Codable, Sendable, CaseIterable {
    case tooSlow, notTowards, doubtful, guessed, alreadyUsed, tooEarly, tooLate, handLost, wrongHand, nearMiss, tooFar, noAttempt

    public var text: String {
        switch self {
        case .tooSlow: "touched it too slowly"
        case .notTowards: "was already there, no punch"
        case .doubtful: "camera unsure where the hand was"
        case .guessed: "hand out of sight at that moment"
        case .alreadyUsed: "that punch had already hit another light"
        case .tooEarly: "too early"
        case .tooLate: "too late"
        case .handLost: "tracking lost the hand"
        case .wrongHand: "other hand"
        case .nearMiss: "just past it"
        case .tooFar: "not close enough"
        case .noAttempt: "no punch"
        }
    }
}

/// What happened to one orb.
public struct OrbRecord: Codable, Sendable {
    public var note: Int
    public var side: Side
    public var time: Double
    /// Judgement raw value; 0 is a miss.
    public var result: Int
    public var reason: MissReason?
    /// Closest the fist came to the middle of the orb while it could be hit. Nil when the hand was never seen.
    public var distance: Double?
    /// Seconds from the beat to when the fist reached the orb, or to the closest touch outside the allowed time. Negative is early.
    public var offset: Double?
    /// Fastest the hand moved while the orb could be hit.
    public var speed: Double
    public var confidence: Double
    /// Share of that time in which the hand was not seen.
    public var lost: Double
    /// Looks like a real hit that the game refused.
    public var isSuspicious: Bool
    public var isHit: Bool { result > 0 }
}

/// Decides which orbs one player hits, and keeps the reasons for everything it refuses.
struct HitDetector {
    struct Orb { var index: Int; var side: Side; var at: Vec; var time: Double }

    private struct Hand {
        var path: [HandPoint] = []
        var lastSeen: HandPoint?
        var foundAt = 0.0
        /// When this hand last scored. Only movement after that can score again.
        var spentAt = -Double.infinity
        var isSolid = false
        /// Set by a hit until that punch is over, with where and in which direction the hand was going.
        var spent: (at: Vec, going: Vec)?
    }

    /// Notes on one orb while it is near.
    private struct Watch {
        var orb: Orb
        var result: Judgement?
        var hitOffset: Double?
        var closest = Double.infinity
        var otherHand = Double.infinity
        var outside: Double? // Offset of the touch nearest to the allowed time, but outside it.
        var refusal: (reason: MissReason, speed: Double)?
        var frames = 0, lost = 0
        var speed = 0.0, confidence = 0.0
    }

    let rules: HitRules
    private var hands: [Side: Hand] = [.left: Hand(), .right: Hand()]
    private var watches: [Int: Watch] = [:]
    private(set) var records: [OrbRecord] = []

    init(rules: HitRules) { self.rules = rules }

    func path(_ side: Side) -> [HandPoint] { hands[side]!.path }

    /// How long after the beat an orb must be kept open. A hand that is out of sight right now may still turn out to have hit.
    func patience(_ side: Side) -> Double { rules.late + (rules.maxGap > 0 && !hands[side]!.isSolid ? min(rules.maxGap, 0.15) : 0) }

    /// `t` is the song time this frame answers to. `orbs` are the ones near enough to matter, `isOpen` those not yet judged.
    mutating func update(_ state: BodyState, at t: Double, orbs: [Orb], isOpen: (Int) -> Bool) -> [(index: Int, result: Judgement)] {
        var hits: [(Int, Judgement)] = []
        for o in orbs where watches[o.index] == nil && t - o.time < rules.late { watches[o.index] = Watch(orb: o) }
        for side in Side.allCases {
            let step = add(state.samples[side], side, at: t)
            let hand = hands[side]!
            let now = hand.path.last
            var best: (index: Int, offset: Double, arrival: Double)?
            for i in watches.keys.sorted() {
                var w = watches[i]!
                defer { watches[i] = w }
                let o = w.orb, inTime = t - o.time >= -rules.early && t - o.time <= rules.late
                guard o.side == side else {
                    if inTime, step != nil, let now, now.speed > rules.minSpeed { w.otherHand = min(w.otherHand, simd_distance(now.fist, o.at)) }
                    continue
                }
                if inTime {
                    w.frames += 1
                    if !hand.isSolid { w.lost += 1 }
                    if step != nil, let now { w.speed = max(w.speed, now.speed); w.confidence += now.confidence }
                }
                guard let step, let now else { continue }
                let radius = now.sight == .seen ? rules.radius : rules.radius * (rules.doubt > 0 ? HitRules.doubtScale : 1)
                guard let touch = Self.closest(step.from, now, to: o, from: -rules.early, to: rules.late) else {
                    // Outside the allowed time. Remember a real punch there, to tell bad timing from bad aim.
                    if simd_distance(now.fist, o.at) < rules.radius, now.speed > rules.minSpeed, abs(t - o.time) < abs(w.outside ?? .infinity) { w.outside = t - o.time }
                    continue
                }
                w.closest = min(w.closest, touch.distance)
                guard isOpen(i), touch.distance < rules.radius else { continue }
                if let why = refusal(hand, now, touch.distance, radius: radius, target: o.at) {
                    if w.refusal.map({ now.speed >= $0.speed }) ?? true { w.refusal = (why, now.speed) }
                } else if best.map({ abs(touch.offset) < abs($0.offset) }) ?? true { 
                    // Points come at the first touch, so nobody waits for them. Timing is rated by when the fist would reach
                    // the middle, or every well timed punch would look early.
                    best = (i, touch.offset, touch.offset + min(touch.distance / max(now.speed, 1), 0.12))
                }
            }
            // One punch, one orb.
            if let best {
                let miss = abs(best.arrival), result: Judgement = miss < 0.08 ? .perfect : miss < 0.15 ? .great : .good
                hits.append((best.index, result))
                watches[best.index]!.result = result; watches[best.index]!.hitOffset = best.arrival
                hands[side]!.spentAt = t
                if rules.minApproach > 0, let now { hands[side]!.spent = (now.fromBody, now.fromBody - (hand.path.dropLast().last?.fromBody ?? now.fromBody)) }
            }
        }
        for i in watches.keys.sorted() where t - watches[i]!.orb.time > rules.late + 0.35 { close(i) }
        return hits
    }

    /// Writes down whatever is still pending, at the end of a song.
    mutating func finish() { for i in watches.keys.sorted() { close(i) } }

    // MARK: Following a hand

    private struct Step { var from: HandPoint? }

    /// Adds a sample and returns the piece of path it completes. Nil when the hand is out of sight.
    private mutating func add(_ s: HandSample?, _ side: Side, at t: Double) -> Step? {
        var hand = hands[side]!
        defer { hands[side] = hand }
        hand.path.removeAll { $0.time < t - 0.5 }
        guard let s else { hand.isSolid = false; return nil }
        let sight: HandPoint.Sight = s.isGuess || s.confidence < rules.minConfidence ? .guessed : s.confidence < rules.doubt ? .doubtful : .seen
        if sight == .guessed {
            hand.isSolid = false
            guard let seen = hand.lastSeen, t - seen.time <= rules.guessTime else { return nil }
        }
        // Speed over about 50 ms: long enough to ignore wobble, short enough for a jab. Across a gap, between the two sightings.
        let gap = hand.lastSeen.map { t - $0.time } ?? .infinity
        let back = hand.path.last { $0.time <= t - 0.045 && $0.sight != .guessed } ?? hand.path.first
        let speed = back.map { t > $0.time ? simd_distance($0.fromBody, s.fromBody) / (t - $0.time) : 0 } ?? 0
        let now = HandPoint(time: t, wrist: s.wrist, fist: s.fist, fromBody: s.fromBody, speed: speed, confidence: s.confidence, sight: sight)
        var from = hand.path.last
        if sight != .guessed {
            if gap > max(rules.maxGap, 0.05) { hand.foundAt = t; if gap > 0.3 { hand.path = []; from = nil } }
            // Two real sightings with guesses in between: trust the line between the sightings, not the guesses.
            if rules.maxGap > 0 { from = gap <= rules.maxGap ? hand.lastSeen : nil }
            hand.lastSeen = now
            hand.isSolid = true
        }
        // The punch that scored is over once the hand slows down, turns around, or sweeps on well past the orb.
        if let spent = hand.spent, sight != .guessed, let before = hand.path.last {
            let slowed = speed < 1, turned = simd_dot(s.fromBody - before.fromBody, spent.going) < 0
            if slowed || turned { hand.spent = nil; hand.spentAt = t } else if simd_distance(s.fromBody, spent.at) > 0.75 { hand.spent = nil }
        }
        hand.path.append(now)
        return Step(from: from)
    }

    /// Nil when this is a real punch.
    private func refusal(_ hand: Hand, _ now: HandPoint, _ distance: Double, radius: Double, target: Vec) -> MissReason? {
        if now.time - hand.foundAt < rules.settle { return .handLost }
        if hand.spent != nil { return .alreadyUsed }
        let fresh = hand.path.filter { $0.time >= hand.spentAt }
        let speed = fresh.filter { $0.time >= now.time - rules.speedMemory }.map(\.speed).max() ?? 0
        let recent = fresh.filter { $0.time >= now.time - 0.3 }
        let travel = recent.map { simd_distance($0.fromBody, now.fromBody) }.max() ?? 0
        let approach = (recent.map { simd_distance($0.fist, target) }.max() ?? 0) - distance
        if now.time - hand.spentAt < 0.3, travel < rules.minTravel || approach < rules.minApproach { return .alreadyUsed }
        if speed <= rules.minSpeed { return .tooSlow }
        if travel <= rules.minTravel || approach < rules.minApproach { return .notTowards }
        if distance >= radius { return now.sight == .guessed ? .guessed : .doubtful }
        return nil
    }

    /// The point of the path from `a` to `b` nearest to the orb, looking only at the part that falls inside the allowed time.
    /// Testing the whole path is what stops a fast hand from jumping over an orb between two camera frames.
    private static func closest(_ a: HandPoint?, _ b: HandPoint, to o: Orb, from early: Double, to late: Double) -> (distance: Double, offset: Double)? {
        guard let a, b.time > a.time else {
            let offset = b.time - o.time
            return offset >= early && offset <= late ? (simd_distance(b.fist, o.at), offset) : nil
        }
        let span = b.time - a.time
        let lo = max(0, (o.time + early - a.time) / span), hi = min(1, (o.time + late - a.time) / span)
        guard lo <= hi else { return nil }
        let d = b.fist - a.fist, l = simd_length_squared(d)
        let u = l < 1e-9 ? hi : min(max(simd_dot(o.at - a.fist, d) / l, lo), hi)
        return (simd_distance(o.at, a.fist + d * u), a.time + span * u - o.time)
    }

    // MARK: Explaining

    private mutating func close(_ i: Int) {
        guard let w = watches.removeValue(forKey: i) else { return }
        let lost = w.frames > 0 ? Double(w.lost) / Double(w.frames) : 1
        var reason: MissReason?, suspicious = false, offset = w.hitOffset
        if w.result == nil {
            if let r = w.refusal {
                reason = r.reason
                suspicious = r.reason != .alreadyUsed && r.reason != .notTowards && r.speed > 0.8
            } else if lost > 0.4 {
                reason = .handLost; suspicious = w.speed > rules.minSpeed || w.outside != nil
            } else if let o = w.outside {
                reason = o < 0 ? .tooEarly : .tooLate; offset = o
                suspicious = (o < 0 ? -o - rules.early : o - rules.late) < 0.08
            } else if w.otherHand < rules.radius { reason = .wrongHand
            } else if w.closest < rules.radius * 1.4 { reason = .nearMiss; suspicious = w.speed > rules.minSpeed && w.closest < rules.radius * 1.2
            } else { reason = w.speed > rules.minSpeed ? .tooFar : .noAttempt }
        }
        records.append(OrbRecord(note: i, side: w.orb.side, time: w.orb.time, result: Int((w.result ?? .miss).rawValue), reason: reason,
                                 distance: w.closest.isFinite ? w.closest : nil, offset: offset, speed: w.speed,
                                 confidence: w.confidence / Double(max(1, w.frames - w.lost)), lost: lost, isSuspicious: suspicious))
    }
}
