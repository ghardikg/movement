import Arena
import Foundation
import MotionCore
import simd

/// What to do about an obstacle, for the arrows and the tutorial.
public enum MoveHint: String, Sendable, Codable, CaseIterable {
    case left, right, duck, jump, armsIn, armsUp, armsDown, pose
    public var text: String {
        switch self {
        case .left: "Move left"; case .right: "Move right"; case .duck: "Duck"; case .jump: "Jump"
        case .armsIn: "Arms in"; case .armsUp: "Hands up"; case .armsDown: "Arms down"; case .pose: "Match the shape"
        }
    }
    public var symbol: String {
        switch self {
        case .left: "arrow.left"; case .right: "arrow.right"; case .duck: "arrow.down"; case .jump: "arrow.up"
        case .armsIn: "arrow.right.and.line.vertical.and.arrow.left"; case .armsUp: "figure.arms.open"; case .armsDown: "arrow.down.to.line"; case .pose: "figure.stand"
        }
    }
}

public enum Pattern: String, Sendable, Codable, CaseIterable {
    case cube, cubes, duckBar, jumpBar, opening, movingGap, closingWalls, diagonal, rotating, bodyShape, alternating, multiStage, armsUp, armsDown
    public var title: String {
        switch self {
        case .cube: "Single cube"; case .cubes: "Cube group"; case .duckBar: "Duck bar"; case .jumpBar: "Jump bar"; case .opening: "Wall with a gap"
        case .movingGap: "Moving gap"; case .closingWalls: "Closing walls"; case .diagonal: "Diagonal cubes"; case .rotating: "Spinning bars"
        case .bodyShape: "Body shape"; case .alternating: "Left-right combo"; case .multiStage: "Three-stage run"; case .armsUp: "Low shelves"; case .armsDown: "High shelves"
        }
    }
}

/// A box that belongs to an obstacle, and how it moves on the way in. Player space.
public struct Piece: Sendable, Equatable, Codable {
    public var at: Vec
    public var half: Vec
    /// Half its thickness along the direction of travel, and how far it trails behind the front.
    public var depth = 0.2
    public var behind = 0.0
    public var angle = 0.0
    /// Turning around `pivot`, radians per second. `angle` is where it is as it crosses the player.
    public var spin = 0.0
    public var pivot = Vec.zero
    /// Starts this far off and slides into place well before it arrives.
    public var slide = Vec.zero
    /// Keeps moving like this, torsos per second, being at `at` when it reaches the player.
    public var drift = Vec.zero
    public init(_ at: Vec, half: Vec, depth: Double = 0.2, behind: Double = 0, angle: Double = 0, spin: Double = 0, pivot: Vec = .zero, slide: Vec = .zero, drift: Vec = .zero) {
        self.at = at; self.half = half; self.depth = depth; self.behind = behind; self.angle = angle; self.spin = spin; self.pivot = pivot; self.slide = slide; self.drift = drift
    }
}

/// One thing to avoid. Its shape at any moment comes from one function that both the drawing and the collisions use.
public struct Obstacle: Moving, Sendable, Equatable, Codable, Identifiable {
    public var id: Int
    public var pattern: Pattern
    /// Game time at which its front reaches the player.
    public var arrival: Double
    /// Torsos per second.
    public var speed: Double
    public var pieces: [Piece]
    public var hint: MoveHint
    /// A neutral stance would be hit, so getting past it takes a move and earns points.
    public var isThreat = true
    /// For walls with a hole in the shape of a pose: that pose.
    public var stance: Stance?

    public init(id: Int = 0, pattern: Pattern, arrival: Double = 0, speed: Double = 6, pieces: [Piece], hint: MoveHint) {
        self.id = id; self.pattern = pattern; self.arrival = arrival; self.speed = speed; self.pieces = pieces; self.hint = hint
    }

    /// How long it takes to pass the player.
    public var crossing: Double { (pieces.map { $0.behind + $0.depth * 2 }.max() ?? 0) / speed }
    public var end: Double { arrival + crossing }

    public func solids(at time: Double) -> [Solid] {
        let tau = time - arrival
        return pieces.map { p in
            let center = (p.behind + p.depth) / speed, turn = p.spin * (tau - center)
            // Sliding pieces rest for the last 0.55 s, so the way through is settled in time to take it.
            let k = min(max((-tau - 0.55) / 1.1, 0), 1), ease = k * k * (3 - 2 * k)
            var at = p.at - p.pivot
            if turn != 0 { at = Vec(at.x * cos(turn) - at.y * sin(turn), at.x * sin(turn) + at.y * cos(turn)) }
            at += p.pivot + p.slide * ease + p.drift * min(max(tau - center, -3), 1)
            return Solid(center: SIMD3(at.x, at.y, p.behind + p.depth - speed * tau), half: SIMD3(p.half.x, p.half.y, p.depth), angle: p.angle + turn)
        }
    }

    /// Whether a body standing still would come through with `margin` to spare.
    public func misses(_ b: Body, margin: Double = 0) -> Bool {
        let n = max(3, Int((crossing * 40).rounded(.up)))
        for i in 0...n {
            let shapes = solids(at: arrival + crossing * Double(i) / Double(n)).compactMap(\.atPlayer).map { ($0, $0.bounds) }
            for p in b.parts {
                let box = p.shape.bounds
                for (s, o) in shapes where o.min.x - box.max.x < margin && box.min.x - o.max.x < margin && o.min.y - box.max.y < margin && box.min.y - o.max.y < margin {
                    if p.shape.gap(to: s) < margin { return false }
                }
            }
        }
        return true
    }
}

/// What a player can and wants to do.
public struct MovementLimits: Sendable, Codable, Equatable {
    public enum Intensity: String, Sendable, Codable, CaseIterable { case gentle, normal, intense }
    /// Room to each side, in torsos.
    public var range = 1.0
    public var maxSquat = 0.75
    public var allowsJump = false
    public init(range: Double = 1.0, maxSquat: Double = 0.75, allowsJump: Bool = false) { self.range = range; self.maxSquat = maxSquat; self.allowsJump = allowsJump }

    public init(_ i: Intensity, smallRoom: Bool, jumps: Bool, room: Double = 1.2) {
        range = min(room, smallRoom ? 0.6 : i == .gentle ? 0.8 : 1.2)
        maxSquat = i == .gentle ? 0.4 : 0.75
        allowsJump = jumps
    }
}

/// Builds obstacles and lets through only those a person can get past in the time there is.
public struct Course: Sendable {
    public let limits: MovementLimits
    /// Tighter openings, for the precision mode.
    public let isTight: Bool
    private var rng: SeededRandom
    private var nextID = 0
    private let stances: [(stance: Stance, body: Body)]
    /// Everywhere a player who made it this far could be, and since when.
    private var reachable: [Int]
    private var freeFrom = 0.0
    private var lately: [Pattern] = []
    private static let floor = -2.8

    public init(seed: UInt64, limits: MovementLimits, isTight: Bool = false) {
        self.limits = limits; self.isTight = isTight
        rng = SeededRandom(seed)
        stances = Stance.all(range: limits.range, jumps: limits.allowsJump).filter { $0.squat <= limits.maxSquat + 0.01 }.map { ($0, $0.body()) }
        reachable = [stances.firstIndex { $0.stance == Stance() } ?? 0]
    }

    /// Patterns that fit how far into the game we are. `heat` runs from 0 to 1.
    static func choices(_ heat: Double, jumps: Bool) -> [Pattern] {
        var p: [Pattern] = [.cube, .duckBar, .opening, .cube]
        if heat > 0.08 { p += [.cubes, .armsUp, .closingWalls] }
        if heat > 0.18 { p += [.movingGap, .diagonal, .bodyShape, .alternating, .armsDown] }
        if heat > 0.32 { p += [.rotating, .multiStage, .bodyShape, .movingGap] }
        if jumps, heat > 0.1 { p.append(.jumpBar) }
        return p
    }

    public static func gap(_ heat: Double) -> Double { 2.5 + (1.05 - 2.5) * min(max(heat, 0), 1) }
    /// Seconds from appearing to arriving.
    public static func lead(_ heat: Double) -> Double { 3.1 + (1.9 - 3.1) * min(max(heat, 0), 1) }
    public static let distance = 15.0

    /// The next obstacle, or several when they belong together. `after` is the earliest arrival.
    /// `aim` is where the player tends to stand, so nobody can wait next to the course.
    public mutating func next(after: Double, heat: Double, only: Pattern? = nil, aim: Double = 0) -> [Obstacle] {
        let aim = min(max(aim, -limits.range * 0.6), limits.range * 0.6)
        let neutral = Stance(step: aim).body()
        let gap = Self.gap(heat), speed = Self.distance / Self.lead(heat)
        for attempt in 0..<40 {
            var pattern = only ?? Self.choices(heat, jumps: limits.allowsJump).filter { !lately.suffix(2).contains($0) }.randomElement(using: &rng) ?? .cube
            if only == nil, attempt > 30 { pattern = .cube }
            var group = make(pattern, heat: heat, speed: speed)
            if aim != 0, [.cube, .cubes, .diagonal, .rotating].contains(pattern) {
                for i in group.indices { for k in group[i].pieces.indices { group[i].pieces[k].at.x += aim; group[i].pieces[k].pivot.x += aim } }
            }
            // Give more time after a hard start, less inside a combination.
            let inside = max(0.95, gap * 0.62)
            for i in group.indices { group[i].arrival = after + Double(i) * inside; group[i].id = nextID + i }
            guard let end = check(&group, neutral, aim) else { continue }
            reachable = end; freeFrom = group.last!.end
            nextID += group.count
            lately.append(pattern)
            return group
        }
        // Nothing fitted: leave a pause. The caller asks again later.
        reachable = Array(stances.indices)
        return []
    }

    /// Where a player can be after the group, or nil if someone doing everything right could still be hit.
    private func check(_ group: inout [Obstacle], _ neutral: Body, _ aim: Double) -> [Int]? {
        var from = reachable, since = freeFrom
        for g in group.indices {
            let o = group[g]
            // 7 cm to spare for an average person.
            let free = stances.indices.filter { o.misses(stances[$0].body, margin: 0.13) }
            guard !free.isEmpty else { return nil }
            let time = o.arrival - since - 0.3
            let ok = free.filter { i in from.contains { stances[$0].stance.time(to: stances[i].stance) <= time } }
            guard !ok.isEmpty else { return nil }
            // Inside a combination the move before it is what makes the next one count.
            group[g].isThreat = g > 0 || !o.misses(neutral, margin: 0.02)
            guard group[g].isThreat else { return nil }
            from = ok; since = o.end
            group[g].hint = hint(o, ok, aim)
        }
        return from
    }

    /// The easiest way past decides the arrow.
    private func hint(_ o: Obstacle, _ ok: [Int], _ aim: Double) -> MoveHint {
        guard ![.bodyShape, .armsUp, .armsDown, .closingWalls, .jumpBar].contains(o.pattern) else { return o.hint }
        func effort(_ s: Stance) -> Double { abs(s.step - aim) / 1.5 + abs(s.lean) / 2 + s.squat / 1.7 + (s.arms == .down ? 0 : 0.35) + (s.isJumping ? 0.8 : 0) }
        let s = ok.map { stances[$0].stance }.min { effort($0) < effort($1) }!
        let side = s.step + s.lean - aim
        if s.squat > 0, abs(side) < 0.3 { return .duck }
        if abs(side) > 0.05 { return side < 0 ? .left : .right }
        return s.arms == .up ? .armsUp : s.arms == .tucked ? .armsIn : o.hint
    }

    /// Stances that get past, for puppets and tests.
    public func ways(past o: Obstacle, margin: Double = 0.1) -> [Stance] { stances.filter { o.misses($0.body, margin: margin) }.map(\.stance) }

    // MARK: Patterns

    private mutating func make(_ p: Pattern, heat: Double, speed: Double) -> [Obstacle] {
        let s = Bool.random(using: &rng) ? 1.0 : -1.0, wide = limits.range + 0.85, tight = isTight ? 1.0 : heat
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * min(max(tight, 0), 1) }
        func thing(_ pieces: [Piece], _ h: MoveHint) -> Obstacle { Obstacle(pattern: p, speed: speed, pieces: pieces.filter { $0.half.x > 0.06 && $0.half.y > 0.06 }, hint: h) }
        /// Everything except a way through that is `half` wide on each side of `x`.
        func wall(_ x: Double, _ half: Double, slide: Double = 0, drift: Double = 0) -> [Piece] {
            [(-wide, x - half), (x + half, wide)].map { a, b in
                Piece(Vec((a + b) / 2, (Self.floor + 1.35) / 2), half: Vec(max(0, (b - a) / 2), (1.35 - Self.floor) / 2), depth: 0.18, slide: Vec(slide, 0), drift: Vec(drift, 0))
            }
        }
        /// Blocks one side of the body.
        func side(_ s: Double) -> [Piece] {
            let a = -0.05, low = -1.3
            return [Piece(Vec(s * (a + wide) / 2, (low + 1.2) / 2), half: Vec((wide - a) / 2, (1.2 - low) / 2), depth: 0.18)]
        }
        func bar() -> [Piece] {
            let low = limits.maxSquat < 0.5 ? 0.42 : mix(0.36, 0.14)
            return [Piece(Vec(0, low + 0.3), half: Vec(wide, 0.3), depth: 0.22)]
        }
        /// Two blocks with room for the trunk, but not for hands, between them.
        func shelves(_ y: Double, _ tall: Double, _ h: MoveHint) -> Obstacle {
            thing([-1.0, 1].map { Piece(Vec($0 * (0.56 + wide) / 2, y), half: Vec((wide - 0.56) / 2, tall), depth: 0.2) }, h)
        }
        let reach = min(limits.range, 0.95)
        switch p {
        case .cube:
            let y = Double.random(in: -0.75...0.3, using: &rng), x = Double.random(in: -0.2...0.2, using: &rng)
            return [thing([Piece(Vec(x, y), half: Vec(0.3, 0.3), depth: 0.3, spin: 0)], .left)]
        case .cubes:
            let y = Double.random(in: -0.6...0.2, using: &rng)
            var c = [Piece(Vec(0.05 * s, y), half: Vec(0.28, 0.28), depth: 0.28), Piece(Vec(s * 0.72, y - .random(in: 0.2...0.7, using: &rng)), half: Vec(0.28, 0.28), depth: 0.28, behind: 0.5)]
            if heat > 0.3 { c.append(Piece(Vec(s * 0.5, y + 0.65), half: Vec(0.24, 0.24), depth: 0.24, behind: 0.25)) }
            return [thing(c, s > 0 ? .left : .right)]
        case .duckBar: return [thing(bar(), .duck)]
        case .jumpBar: return [thing([Piece(Vec(0, Self.floor + 0.13), half: Vec(wide, 0.13), depth: 0.16)], .jump)]
        case .opening: return [thing(wall(s * reach * .random(in: 0.75...1, using: &rng), mix(0.92, 0.76)), s < 0 ? .left : .right)]
        case .movingGap:
            return [thing(wall(s * reach * .random(in: 0.6...0.9, using: &rng), mix(0.98, 0.82), slide: -s * .random(in: 0.8...1.5, using: &rng), drift: s * 0.25), s < 0 ? .left : .right)]
        case .closingWalls:
            var w = wall(0, mix(0.63, 0.6)); w[0].slide = Vec(-1.1, 0); w[1].slide = Vec(1.1, 0)
            return [thing(w, .armsIn)]
        case .diagonal:
            let c = (0..<4).map { i -> Piece in
                let k = Double(i) / 3
                return Piece(Vec(s * (-0.75 + 1.25 * k), 0.75 - 1.6 * k), half: Vec(0.22, 0.22), depth: 0.22, behind: k * 0.9, angle: .pi / 4 * 0)
            }
            return [thing(c, .left)]
        case .rotating:
            let pivot = Vec(s * .random(in: 0.35...0.6, using: &rng), -0.1), a = Double.random(in: 0.5...1.1, using: &rng), rate = (Bool.random(using: &rng) ? 1 : -1) * mix(0.8, 1.6)
            return [thing([a, a + .pi / 2].map { Piece(pivot, half: Vec(0.95, 0.11), depth: 0.14, angle: $0, spin: rate, pivot: pivot) }, .left)]
        case .bodyShape:
            var poses = [Stance(arms: .up), Stance(arms: .wide), Stance(step: s * 0.6 * min(1, reach / 0.6), arms: .up), Stance(arms: .tucked)]
            if limits.maxSquat > 0.5 { poses += [Stance(squat: 0.75, arms: .wide), Stance(squat: 0.75, arms: .up)] }
            if reach > 0.5 { poses.append(Stance(lean: s * 0.45, arms: .wide)) }
            let stance = poses.randomElement(using: &rng)!
            var o = thing(Self.cutOut(stance, width: wide, room: mix(0.21, 0.17)), .pose); o.stance = stance
            return [o]
        case .alternating:
            return (0..<(heat > 0.5 ? 4 : 3)).map { thing(side($0 % 2 == 0 ? s : -s), s > 0 ? .left : .right) }
        case .multiStage: return [thing(bar(), .duck), thing(side(s), s > 0 ? .left : .right), thing(wall(0, 0.66), .armsIn)]
        case .armsUp: return [shelves(-1.0, 0.36, .armsUp)]
        case .armsDown: return [shelves(-1.0, 0.36, .armsUp), shelves(0.72, 0.42, .armsDown)]
        }
    }

    /// A wall of blocks with a hole in the shape of a stance.
    static func cutOut(_ stance: Stance, width: Double, room: Double) -> [Piece] {
        let body = stance.body(), size = 0.25, top = 1.45
        var out: [Piece] = []
        /// Blocks that continue the row below become one taller block.
        func add(_ a: Double, _ b: Double, _ y: Double) {
            if let i = out.lastIndex(where: { abs($0.at.x - (a + b) / 2) < 1e-6 && abs($0.half.x - (b - a) / 2) < 1e-6 && abs($0.at.y + $0.half.y - (y - size / 2)) < 1e-6 }) {
                out[i].at.y += size / 2; out[i].half.y += size / 2
            } else { out.append(Piece(Vec((a + b) / 2, y), half: Vec((b - a) / 2, size / 2), depth: 0.16)) }
        }
        var y = floor + size / 2
        while y < top {
            var run: (Double, Double)?
            var x = -width + size / 2
            func close() { if let r = run { add(r.0, r.1, y) }; run = nil }
            while x < width {
                let cell = Shape.box(Vec(x, y), half: Vec(size / 2, size / 2))
                // The hole reaches the floor, so nobody has to worry about their feet.
                let isFree = body.parts.contains { $0.shape.gap(to: cell) < room } || (y < -1.6 && abs(x - stance.step) < 0.62)
                if isFree { close() } else { run = (run?.0 ?? x - size / 2, x + size / 2) }
                x += size
            }
            close()
            y += size
        }
        return out
    }
}
