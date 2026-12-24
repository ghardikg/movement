import Foundation
import MotionCore
import simd

/// Anything that can touch the player: its solid pieces at any moment, in player space.
public protocol Moving {
    func solids(at time: Double) -> [Solid]
}

public struct ContactRules: Sendable, Codable, Equatable {
    /// Overlap that is always forgiven, in torso lengths.
    public var forgiveness = 0.05
    /// Extra for parts the camera is unsure about.
    public var doubtExtra = 0.09
    /// A touch has to last this long, or go this much deeper than what is forgiven.
    public var minTime = 0.028
    public var deep = 0.12
    /// Two sightings further apart than this say nothing about the time between them.
    public var maxGap = 0.13
    public init() {}
    public func margin(_ confidence: Double) -> Double { forgiveness + doubtExtra * (1 - min(max(confidence / 0.6, 0), 1)) }
}

/// Follows one thing past one player and decides whether, where and when it touched them.
public struct ContactTracker: Sendable {
    public struct Hit: Sendable, Equatable {
        public var part: BodyPart
        /// Player space, on the edge of the body part.
        public var at: Vec
        public var time: Double
        public var depth: Double
        /// Which piece did it.
        public var piece: Int
    }
    public enum Rejection: String, Sendable, Codable, CaseIterable {
        case forgiven, tooBrief, notSeen
        public var text: String {
            switch self { case .forgiven: "only grazed it"; case .tooBrief: "too short to be sure"; case .notSeen: "camera could not see that part" }
        }
    }

    /// Smallest space left between the thing and any seen part while it passed. Negative is an overlap.
    public private(set) var closest = Double.infinity
    public private(set) var closestPart: BodyPart?
    /// Seconds during which it was at the player, and how much of that the player was properly tracked.
    public private(set) var crossing = 0.0
    public private(set) var watched = 0.0
    public private(set) var rejections: [BodyPart: Rejection] = [:]
    private var touching: [BodyPart: Double] = [:]

    public init() {}

    /// Share of the crossing in which the player was really seen.
    public var certainty: Double { crossing > 0 ? watched / crossing : 0 }

    /// Tests everything between two poses in steps of 1/120 s, moving both the body and the thing.
    /// Times are game times: the moment each pose is on screen.
    public mutating func update(_ thing: some Moving, from a: Body?, to b: Body, start: Double, end: Double, rules: ContactRules = ContactRules()) -> Hit? {
        guard end > start else { return nil }
        let steps = max(1, Int(((end - start) * 120).rounded(.up))), dt = (end - start) / Double(steps)
        let connected = a != nil && end - start <= rules.maxGap
        for i in 1...steps {
            let u = Double(i) / Double(steps), time = start + (end - start) * u
            let pieces = thing.solids(at: time).enumerated().compactMap { i, s in s.atPlayer.map { (i, $0) } }
            guard !pieces.isEmpty else { continue }
            crossing += dt
            let body = connected ? Body.between(a!, b, u) : b
            guard connected, body.isTrackable else { continue }
            watched += dt
            for p in body.parts {
                let box = p.shape.bounds
                var worst: (Double, Int)?
                for (k, s) in pieces {
                    let other = s.bounds
                    // Far apart: the boxes around them already say how far.
                    let away = max(max(other.min.x - box.max.x, box.min.x - other.max.x), max(other.min.y - box.max.y, box.min.y - other.max.y))
                    let g = away > 0.6 ? away : p.shape.gap(to: s)
                    if worst.map({ g < $0.0 }) ?? true { worst = (g, k) }
                }
                guard let (gap, piece) = worst else { continue }
                guard p.isSeen else { if gap < 0 { rejections[p.part] = .notSeen }; touching[p.part] = nil; continue }
                if gap < closest { closest = gap; closestPart = p.part }
                guard gap < 0 else { touching[p.part] = nil; continue }
                let over = -gap - rules.margin(p.confidence)
                guard over > 0 else { if rejections[p.part] == nil { rejections[p.part] = .forgiven }; touching[p.part] = nil; continue }
                let lasted = (touching[p.part] ?? 0) + dt
                touching[p.part] = lasted
                rejections[p.part] = .tooBrief
                if lasted >= rules.minTime || over > rules.deep {
                    rejections[p.part] = nil
                    return Hit(part: p.part, at: Self.spot(p.shape, pieces.first { $0.0 == piece }!.1), time: time, depth: -gap, piece: piece)
                }
            }
        }
        return nil
    }

    /// The point of the body nearest to the middle of what hit it.
    private static func spot(_ body: Shape, _ thing: Shape) -> Vec {
        let c = thing.points.reduce(.zero, +) / Double(thing.points.count)
        guard body.points.count > 1 else { return body.points[0] }
        // Nearest place on the thing to each body point, then the body point with the smallest distance.
        return body.points.min { thing.gap(to: .circle($0, 0)) + 0.01 * simd_distance($0, c) < thing.gap(to: .circle($1, 0)) + 0.01 * simd_distance($1, c) }!
    }
}
