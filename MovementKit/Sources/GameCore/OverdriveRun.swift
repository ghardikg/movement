import Arena
import Foundation
import MotionCore
import simd

public enum OverdriveMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case tutorial, classic, endless, timeAttack, precision, versus, coop
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .tutorial: "Tutorial"; case .classic: "Classic"; case .endless: "Endless"; case .timeAttack: "Time Attack"
        case .precision: "Precision"; case .versus: "Versus"; case .coop: "Co-op"
        }
    }
    public var detail: String {
        switch self {
        case .tutorial: "Learn every move, one at a time. Nothing can hurt you."
        case .classic: "Three lives. It keeps getting faster."
        case .endless: "Three lives, and every 15 clean dodges earn one back."
        case .timeAttack: "90 seconds. Every hit costs points, not lives."
        case .precision: "24 tight openings. The closer to perfect, the higher the score."
        case .versus: "Two players, the same course, three lives each. Best of three."
        case .coop: "Two players share five lives and get more for dodging together."
        }
    }
    public var players: Int { self == .versus || self == .coop ? 2 : 1 }
    /// Nil when hits do not cost lives.
    public var lives: Int? {
        switch self { case .classic, .endless, .versus: 3; case .coop: 5; case .tutorial, .timeAttack, .precision: nil }
    }
    public var seconds: Double? { self == .timeAttack ? 90 : nil }
}

public struct OverdriveSettings: Sendable, Codable, Equatable {
    public var mode = OverdriveMode.classic
    public var difficulty = Difficulty.normal
    public var intensity = MovementLimits.Intensity.normal
    public var isSmallRoom = false
    public var allowsJump = false
    /// Room to each side of a player before the picture, or the other player, begins. In torsos.
    public var room = 1.2
    public var rules = ContactRules()
    public init(mode: OverdriveMode = .classic, difficulty: Difficulty = .normal, intensity: MovementLimits.Intensity = .normal, isSmallRoom: Bool = false, allowsJump: Bool = false, room: Double = 1.2) {
        self.mode = mode; self.difficulty = difficulty; self.intensity = intensity; self.isSmallRoom = isSmallRoom; self.allowsJump = allowsJump; self.room = room
    }
    public var limits: MovementLimits { MovementLimits(intensity, smallRoom: isSmallRoom, jumps: allowsJump, room: room) }
}

/// How one obstacle went for one player.
public enum Passing: String, Sendable, Codable {
    case dodge, near, perfect, hit
    /// Passed while the player could not be hit, or could not be seen. Worth nothing either way.
    case ghost, unseen
    public var isDodge: Bool { self == .dodge || self == .near || self == .perfect }
}

public struct OverdriveEvent: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case passed(Passing, points: Int)
        /// Where in player space, and which part.
        case hit(BodyPart, Vec, piece: Int)
        case lifeGained, streak(Int), out, lesson(Bool)
    }
    public var id: Int
    public var player: Int
    /// Game time.
    public var time: Double
    public var obstacle: Int
    public var kind: Kind
}

public struct OverdriveScore: Sendable, Equatable {
    public internal(set) var score = 0
    public internal(set) var combo = 0
    public internal(set) var bestCombo = 0
    public internal(set) var lives: Int?
    public internal(set) var dodges = 0, nears = 0, perfects = 0, hits = 0, unseen = 0
    public internal(set) var hitParts: [BodyPart: Int] = [:]
    public internal(set) var byPattern: [Pattern: (faced: Int, hit: Int)] = [:]
    public internal(set) var isOut = false
    /// Game time until which nothing can hurt.
    public internal(set) var safeUntil = -Double.infinity
    public init() {}
    /// Everything avoided, however neatly.
    public var avoided: Int { dodges + nears + perfects }
    public var faced: Int { avoided + hits }
    public var multiplier: Int { min(8, 1 + combo / 5) }
    public var dodgeRate: Double { faced == 0 ? 0 : Double(avoided) / Double(faced) }
    /// For the precision mode: a perfect counts fully, an untidy dodge two thirds.
    public var precision: Double { faced == 0 ? 0 : (Double(perfects) + 0.66 * Double(dodges + nears)) / Double(faced) }

    public static func == (a: Self, b: Self) -> Bool {
        a.score == b.score && a.combo == b.combo && a.bestCombo == b.bestCombo && a.lives == b.lives && a.dodges == b.dodges && a.nears == b.nears
            && a.perfects == b.perfects && a.hits == b.hits && a.unseen == b.unseen && a.hitParts == b.hitParts && a.isOut == b.isOut
    }
}

/// The rules of Overdrive. Feed it tracked players and the time, draw what it says.
///
/// An obstacle is judged against the body in the camera picture that is on screen with it, so whatever the delay of the
/// camera or the TV, a hit is exactly what the player sees as a touch.
public final class OverdriveRun {
    public enum State: Sendable, Equatable {
        /// Host time at which it starts moving.
        case countdown(until: Double)
        case running
        /// Frozen until this player can be seen again.
        case waiting(for: Int)
        case paused, over
    }

    public let settings: OverdriveSettings
    public let seed: UInt64
    public let spaces: [Int: PlayerSpace]
    public private(set) var state: State
    public private(set) var scores: [Int: OverdriveScore] = [:]
    /// Everything on its way or just past.
    public private(set) var obstacles: [Obstacle] = []
    public private(set) var events: [OverdriveEvent] = []
    /// Seconds really played, without pauses and repeats.
    public private(set) var played = 0.0
    public private(set) var lesson = 0
    /// Lives of a team that shares them.
    public private(set) var teamLives: Int?

    private var course: Course
    private var clock = 0.0, clockHost: Double
    private var nextArrival = 0.0
    private var made = 0
    private var adjust = 0.0, cleanRow = 0
    private var nextEvent = 0
    private var bodies: [Int: (body: Body, clock: Double)] = [:]
    private var seenSince: [Int: Double] = [:], lostSince: [Int: Double] = [:]
    private var unseenRow: [Int: Int] = [:]
    private var progress: [Int: [Int: Progress]] = [:]
    private var attempts = 0
    private struct Progress { var tracker = ContactTracker(); var isEarly = false; var checkedEarly = false; var outcome: Passing? }

    public static let precisionCount = 24
    /// How long a player may be out of sight before the game stops for them.
    public static let patience = 0.7
    public static let safeTime = 1.6
    public static let lessons: [(pattern: Pattern, text: String)] = [
        (.cube, "Step or lean out of the way"), (.duckBar, "Duck under the bar"), (.opening, "Go through the gap"),
        (.closingWalls, "Pull your arms in"), (.armsUp, "Hands up high"), (.bodyShape, "Fit the shape"),
    ]

    /// Players from the left of the TV to the right.
    public var seats: [Int] { spaces.keys.sorted { spaces[$0]!.home.x < spaces[$1]!.home.x } }

    public init(settings: OverdriveSettings, seed: UInt64, spaces: [Int: PlayerSpace], now: Double, countdown: Double = 3) {
        self.settings = settings; self.seed = seed; self.spaces = spaces
        course = Course(seed: seed, limits: settings.limits, isTight: settings.mode == .precision)
        clockHost = now
        state = .countdown(until: now + countdown)
        for p in spaces.keys { var s = OverdriveScore(); s.lives = settings.mode == .coop ? nil : settings.mode.lives; scores[p] = s; progress[p] = [:] }
        if settings.mode == .coop { teamLives = settings.mode.lives }
        nextArrival = Course.lead(0) + 0.4
        extend()
    }

    // MARK: Time

    /// Game time at a moment. Stands still unless the game is running.
    public func time(at host: Double) -> Double { state == .running ? clock + min(max(host - clockHost, 0), 0.25) : clock }

    public var timeLeft: Double? { settings.mode.seconds.map { max(0, $0 - played) } }
    public var isOver: Bool { state == .over }

    /// From 0 to 1, how fast and dense things are.
    public var heat: Double {
        let (start, pace) = switch settings.difficulty { case .easy: (0.0, 0.6); case .normal: (0.08, 1.0); case .hard: (0.3, 1.25) }
        let base: Double = switch settings.mode {
        case .tutorial: 0
        case .classic, .versus, .coop: start + pace * played / 150
        case .endless: start + pace * played / 220
        case .timeAttack: start + 0.12 + pace * 0.6 * played / 90
        case .precision: start + 0.2 + pace * 0.4 * Double(made) / Double(Self.precisionCount)
        }
        return min(max(base + adjust, 0), settings.difficulty == .easy ? 0.7 : 1)
    }

    public func pause(now: Double) {
        guard state != .over, state != .paused else { return }
        clock = time(at: now); state = .paused
    }
    public func resume(now: Double) {
        guard state == .paused else { return }
        restart(now, countdown: 3)
    }

    /// Counts down again and backs up a little, so whatever was about to arrive comes once more with time to react.
    private func restart(_ now: Double, countdown: Double) {
        state = .countdown(until: now + countdown)
        bodies = [:]; lostSince = [:]
        let open = obstacles.filter { o in active.contains { progress[$0]?[o.id]?.outcome == nil } }
        if let first = open.map(\.arrival).min() { clock = min(clock, first - 1.6) }
        for p in progress.keys { for o in open where progress[p]![o.id]?.outcome == nil { progress[p]![o.id] = nil } }
    }

    private var active: [Int] { scores.filter { !$0.value.isOut }.map(\.key).sorted() }

    // MARK: Playing

    /// `now` is when this picture goes on screen.
    public func update(_ poses: [PlayerPose], now: Double) {
        guard state != .over, state != .paused else { return }
        var seen: [Int: Body] = [:]
        for p in poses { if let space = spaces[p.id] { let b = Body(p, in: space); if p.isVisible, b.isTrackable, isInPlace(b) { seen[p.id] = b } } }
        for p in active { if seen[p] != nil { seenSince[p] = seenSince[p] ?? now; lostSince[p] = nil } else { seenSince[p] = nil; lostSince[p] = lostSince[p] ?? now } }

        switch state {
        case let .countdown(until):
            // Nobody has to start while they are out of the picture.
            if let p = active.first(where: { p in now - (lostSince[p] ?? now) > Self.patience }) { state = .waiting(for: p); return }
            guard now >= until else { return }
            state = .running; clockHost = now
        case .waiting:
            if let p = active.first(where: { seen[$0] == nil }) { state = .waiting(for: p) } else if active.allSatisfy({ now - (seenSince[$0] ?? now) > 0.6 }) { restart(now, countdown: 3) }
            return
        case .running:
            if let p = active.first(where: { p in now - (lostSince[p] ?? now) > Self.patience }) { clock = time(at: now); state = .waiting(for: p); return }
        case .paused, .over: return
        }

        // A long hitch must not swallow an obstacle, so the clock never jumps by more than a quarter second.
        let before = clock
        clock = time(at: now); clockHost = now
        played += clock - before
        for p in active { judge(p, seen[p], from: before) }
        finishPassed()
        extend()
        if let s = settings.mode.seconds, played >= s { state = .over }
        if settings.mode == .precision, made >= Self.precisionCount, obstacles.allSatisfy({ $0.end < clock }) { state = .over }
        if settings.mode == .tutorial, lesson >= Self.lessons.count { state = .over }
    }

    /// Next to the course nothing could ever hit, so that counts as having left.
    private func isInPlace(_ b: Body) -> Bool {
        guard let c = (b[.chest] ?? b[.hips])?.shape.bounds else { return false }
        return abs(c.min.x + c.max.x) / 2 < settings.limits.range + 0.75
    }

    private func judge(_ p: Int, _ body: Body?, from before: Double) {
        let last = bodies[p]
        if let body { bodies[p] = (body, clock) }
        for o in obstacles where o.arrival - 0.32 < clock {
            var g = progress[p]![o.id] ?? Progress()
            guard g.outcome == nil else { continue }
            if !g.checkedEarly, let body { g.checkedEarly = true; g.isEarly = clock < o.arrival - 0.12 && o.misses(body, margin: 0.06) }
            if let body {
                // From the last picture in which the player was seen, so a skipped frame does not open a hole.
                let from = last?.clock ?? before
                if let h = g.tracker.update(o, from: last?.body, to: body, start: from, end: clock, rules: settings.rules) {
                    g.outcome = clock < scores[p]!.safeUntil ? .ghost : .hit
                    if g.outcome == .hit { struck(p, o, h) }
                }
            }
            progress[p]![o.id] = g
            if scores[p]!.isOut || state == .over { break }
        }
    }

    private func struck(_ p: Int, _ o: Obstacle, _ h: ContactTracker.Hit) {
        var s = scores[p]!
        s.hits += 1; s.combo = 0; s.safeUntil = clock + Self.safeTime
        s.hitParts[h.part, default: 0] += 1
        var n = s.byPattern[o.pattern] ?? (0, 0); n.faced += 1; n.hit += 1; s.byPattern[o.pattern] = n
        if settings.mode == .timeAttack || settings.mode == .precision { s.score = max(0, s.score - 150) }
        emit(p, o.id, .hit(h.part, h.at, piece: h.piece))
        adjust = max(-0.35, adjust - 0.1); cleanRow = 0
        if let l = s.lives { s.lives = l - 1; if l <= 1 { s.isOut = true } }
        scores[p] = s
        if let t = teamLives { teamLives = t - 1; if t <= 1 { state = .over } }
        if s.isOut {
            emit(p, o.id, .out)
            if active.count < (settings.mode == .versus ? 2 : 1) { state = .over }
        }
    }

    private func finishPassed() {
        for o in obstacles where o.end + 0.03 < clock {
            for p in active {
                var g = progress[p]![o.id] ?? Progress()
                guard g.outcome == nil else { continue }
                var s = scores[p]!
                if o.arrival < s.safeUntil { g.outcome = .ghost } else if g.tracker.certainty < 0.6 {
                    // Not enough was seen to say anything: no points, no damage.
                    g.outcome = .unseen; s.unseen += 1; unseenRow[p, default: 0] += 1
                } else {
                    let how: Passing = g.tracker.closest < 0.1 ? .near : g.isEarly ? .perfect : .dodge
                    g.outcome = how; unseenRow[p] = 0
                    if o.isThreat {
                        s.combo += 1; s.bestCombo = max(s.bestCombo, s.combo)
                        switch how { case .near: s.nears += 1; case .perfect: s.perfects += 1; default: s.dodges += 1 }
                        var points = (how == .dodge ? 100 : how == .near ? 150 : 200) * s.multiplier
                        if settings.mode == .coop, spaces.keys.allSatisfy({ $0 == p || progress[$0]?[o.id]?.outcome?.isDodge == true }) { points += 100 }
                        s.score += points
                        var n = s.byPattern[o.pattern] ?? (0, 0); n.faced += 1; s.byPattern[o.pattern] = n
                        emit(p, o.id, .passed(how, points: points))
                        if s.combo % 10 == 0 { emit(p, o.id, .streak(s.combo)) }
                        if settings.mode == .endless, s.avoided % 15 == 0, let l = s.lives, l < 5 { s.lives = l + 1; emit(p, o.id, .lifeGained) }
                        cleanRow += 1
                        if cleanRow % 6 == 0 { adjust = min(0.2, adjust + 0.04) }
                    }
                }
                progress[p]![o.id] = g; scores[p] = s
                // Several in a row unseen is not play any more.
                if unseenRow[p, default: 0] >= 3 { unseenRow[p] = 0; state = .waiting(for: p); seenSince[p] = nil }
            }
        }
        if settings.mode == .tutorial { teach() }
        let gone = obstacles.filter { $0.end < clock - 1.2 }.map(\.id)
        if !gone.isEmpty { obstacles.removeAll { gone.contains($0.id) }; for p in progress.keys { for g in gone { progress[p]![g] = nil } } }
        events.removeAll { $0.time < clock - 4 }
    }

    /// The next lesson starts once this one was done right, or was tried three times.
    private func teach() {
        guard let o = obstacles.last, o.id >= made - 1, o.end + 0.03 < clock, let p = spaces.keys.min(), let how = progress[p]?[o.id]?.outcome, nextArrival < clock else { return }
        let ok = how.isDodge
        attempts += 1
        emit(p, o.id, .lesson(ok))
        if ok || attempts >= 3 { lesson += 1; attempts = 0 }
        nextArrival = clock + Course.lead(0) + 0.8
    }

    private func emit(_ p: Int, _ o: Int, _ k: OverdriveEvent.Kind) { events.append(.init(id: nextEvent, player: p, time: clock, obstacle: o, kind: k)); nextEvent += 1 }

    /// Keeps the road ahead filled. At most one group each time, because checking that it can be beaten takes a few milliseconds.
    private func extend() {
        guard state != .over else { return }
        if settings.mode == .tutorial {
            guard lesson < Self.lessons.count, nextArrival > clock, obstacles.last.map({ $0.arrival < clock }) ?? true else { return }
            append(course.next(after: nextArrival, heat: 0, only: Self.lessons[lesson].pattern))
            nextArrival = -1
            return
        }
        if settings.mode == .precision, made >= Self.precisionCount { return }
        let h = heat
        guard nextArrival - clock < Course.lead(h) + 1.5 else { return }
        // In a match everyone gets the same course. Alone, it follows the player.
        let aim = spaces.count == 1 ? bodies.values.first?.body[.hips].map { ($0.shape.bounds.min.x + $0.shape.bounds.max.x) / 2 } ?? 0 : 0
        let only: Pattern? = settings.mode == .precision ? [.opening, .bodyShape, .movingGap, .closingWalls, .armsUp][made % 5] : nil
        var group = course.next(after: nextArrival, heat: h, only: only, aim: abs(aim) < 0.35 ? 0 : aim)
        if group.isEmpty, only != nil { group = course.next(after: nextArrival, heat: h) }
        append(group)
        nextArrival = (group.last?.end ?? nextArrival) + Course.gap(h)
    }
    private func append(_ g: [Obstacle]) { obstacles += g; made += g.count }

    // MARK: For drawing and debugging

    public func outcome(_ player: Int, _ obstacle: Int) -> Passing? { progress[player]?[obstacle]?.outcome }
    /// What a dodging puppet should do about an obstacle.
    public func ways(past o: Obstacle) -> [Stance] { course.ways(past: o) }

    public struct Debug: Sendable {
        public var body: Body?
        public var nearest: Obstacle?
        /// Seconds until it reaches the player.
        public var contactIn = 0.0
        public var closest: Double?
        public var closestPart: BodyPart?
        public var certainty = 1.0
        public var rejections: [BodyPart: ContactTracker.Rejection] = [:]
    }
    public func debug(_ p: Int) -> Debug {
        var d = Debug(); d.body = bodies[p]?.body
        guard let o = obstacles.first(where: { $0.end > clock - 0.4 }) else { return d }
        d.nearest = o; d.contactIn = o.arrival - clock
        if let t = progress[p]?[o.id]?.tracker { d.closest = t.closest.isFinite ? t.closest : nil; d.closestPart = t.closestPart; d.certainty = t.crossing > 0 ? t.certainty : 1; d.rejections = t.rejections }
        return d
    }

    /// The best of two in a match: more lives, then more points. Nil for a tie.
    public var winner: Int? {
        guard spaces.count == 2 else { return nil }
        let r = scores.sorted { ($0.value.isOut ? 0 : 1, $0.value.lives ?? 0, $0.value.score) > ($1.value.isOut ? 0 : 1, $1.value.lives ?? 0, $1.value.score) }
        return (r[0].value.isOut, r[0].value.lives ?? 0, r[0].value.score) == (r[1].value.isOut, r[1].value.lives ?? 0, r[1].value.score) ? nil : r[0].key
    }
}
