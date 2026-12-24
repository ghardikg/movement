import Arena
import CoreVideo
import Foundation
import GameCore
import MotionCore
import simd

/// How everything virtual looks over the camera picture.
public struct StageLook: Sendable, Codable, Equatable {
    public enum Theme: String, CaseIterable, Sendable, Codable, Identifiable {
        case neon, ember, glacier, gold
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        /// Fill and edge for sideways things, then for things to duck or jump, then for shapes.
        var colors: [(RGB, RGB)] {
            switch self {
            case .neon: [(Tone.violet, RGB(0.55, 0.45, 1)), (Tone.cyan, RGB(0.2, 0.95, 1)), (Tone.pink, RGB(1, 0.45, 0.85))]
            case .ember: [(RGB(1, 0.35, 0.12), RGB(1, 0.55, 0.2)), (RGB(1, 0.65, 0.15), RGB(1, 0.8, 0.35)), (RGB(0.95, 0.2, 0.3), RGB(1, 0.4, 0.4))]
            case .glacier: [(RGB(0.25, 0.55, 1), RGB(0.55, 0.8, 1)), (RGB(0.5, 0.95, 1), RGB(0.8, 1, 1)), (RGB(0.35, 0.45, 0.95), RGB(0.65, 0.75, 1))]
            case .gold: [(RGB(0.85, 0.62, 0.15), RGB(1, 0.85, 0.4)), (RGB(1, 0.92, 0.65), RGB(1, 0.97, 0.8)), (RGB(0.75, 0.45, 0.1), RGB(1, 0.7, 0.3))]
            }
        }
    }
    public var dim = 0.16
    public var blur = 0.0
    public var brightness = 1.0
    public var fit = ScreenMap.Fit.whole
    public var isMirrored = true
    public var showsTrails = true
    /// Fewer flashes and moving lines.
    public var isCalm = false
    public var theme = Theme.neon
    /// Things farther away than the player pass behind them. Nil means off, which saved settings from before also mean.
    public var hidesBehindPlayer: Bool?
    public init() {}
}

extension StageScene {
    public init(image: CVPixelBuffer?, mask: CVPixelBuffer? = nil, aspect: Double, fieldOfView: Double? = nil, look: StageLook, time: Double) {
        self.init()
        self.image = image; self.mask = mask; self.aspect = aspect; eye = Eye(aspect: aspect, fieldOfView: fieldOfView)
        dim = look.dim; blur = look.blur; brightness = look.brightness; fit = look.fit; isMirrored = look.isMirrored; self.time = time
    }

    /// A body part, or any collision shape, as a glowing silhouette.
    public mutating func shape(_ s: Shape, in space: PlayerSpace, color: RGB, alpha: Double, glow: Double = 0.6, z: Double = 0) {
        func at(_ v: Vec) -> SIMD3<Double> { let c = space.camera(v); return SIMD3(c.x, c.y, z) }
        if s.points.count == 1 { sprite(.disc, at: at(s.points[0]), radius: s.radius * space.torso, color: color, alpha: alpha, glow: glow); return }
        for i in s.points.indices.dropLast(s.points.count == 2 ? 1 : 0) { line(at(s.points[i]), at(s.points[(i + 1) % s.points.count]), radius: max(s.radius, 0.02) * space.torso, color: color, alpha: alpha, glow: glow) }
    }

    /// Lines on the floor that run toward the players.
    public mutating func floorGrid(y: Double, moved: Double, color: RGB, alpha: Double) {
        floor(.grid, x: -2.2...(aspect + 2.2), y: y, z: -0.5...4.5, color: color, alpha: alpha, glow: 0.35, a: 22, b: moved.truncatingRemainder(dividingBy: 1000))
    }

    /// Sparks flying from a point. The same seed gives the same sparks, so nothing has to be remembered between frames.
    public mutating func burst(at p: SIMD3<Double>, age: Double, life: Double = 0.7, size: Double, count: Int, color: RGB, seed: UInt64) {
        guard age >= 0, age < life else { return }
        var rng = SeededRandom(seed)
        let k = age / life, open = 1 - pow(1 - k, 3)
        sprite(.glow, at: p, radius: size * (1.6 + open), color: color, alpha: 0.8 * pow(1 - k, 3), glow: 1)
        for i in 0..<count {
            let a = Double.random(in: 0...2 * .pi, using: &rng), r = size * .random(in: 0.7...2.8, using: &rng), s = size * .random(in: 0.05...0.13, using: &rng), lift = Double.random(in: -0.6...0.2, using: &rng)
            let d = Vec(cos(a), sin(a)), here = d * r * open + Vec(0, size * (lift * k + 1.5 * k * k)), before = d * r * (1 - pow(1 - max(0, k - 0.05), 3)) + Vec(0, size * (lift * k + 1.5 * k * k))
            line(p + SIMD3(before.x, before.y, -0.01), p + SIMD3(here.x, here.y, -0.01), radius: s * (1 - k), color: i % 3 == 0 ? Tone.white : color, alpha: 1 - k * k, glow: 0.8)
        }
    }
}

/// Turns a running game of Overdrive into something to draw. Uses the very same solids as the collisions.
public struct OverdrivePainter {
    public var look: StageLook
    public var showsDebug = false
    public init(look: StageLook) { self.look = look }

    static func category(_ h: MoveHint) -> Int { switch h { case .duck, .jump: 1; case .pose, .armsUp, .armsDown, .armsIn: 2; default: 0 } }

    public func paint(_ run: OverdriveRun, into s: inout StageScene, now: Double) {
        let t = run.time(at: now), colors = look.theme.colors, isLive = run.state != .over
        guard let first = run.spaces.values.first else { return }
        let floorY = run.spaces.values.map { $0.home.y + 2.74 * $0.torso }.max()!, speed = Course.distance / Course.lead(run.heat)
        s.floorGrid(y: floorY, moved: t * speed * first.torso * 22 * 0.9 / 5, color: colors[0].1, alpha: look.isCalm ? 0.16 : 0.3)
        if !look.isCalm, isLive { streaks(&s, t, speed * first.torso, run.heat, floorY, colors[1].1) }

        for (id, space) in run.spaces {
            let out = run.scores[id]?.isOut ?? false
            guard !out else { continue }
            for o in run.obstacles {
                let how = run.outcome(id, o.id), (fill, edge) = colors[Self.category(o.hint)]
                if how == .hit { continue }
                obstacle(&s, o, space, t, fill: fill, edge: edge, how: how, floorY: floorY)
            }
            if isLive { hints(&s, run, id, space, t) }
        }
        for e in run.events { effect(&s, run, e, age: t - e.time, floorY: floorY) }
        // Nothing can hurt right after a hit: a ring on the floor counts that time down.
        for (id, score) in run.scores where score.safeUntil > t && !score.isOut {
            let sp = run.spaces[id]!, k = (score.safeUntil - t) / OverdriveRun.safeTime
            s.floor(.ring, x: (sp.home.x - 0.9 * sp.torso)...(sp.home.x + 0.9 * sp.torso), y: floorY, z: -0.12...0.12, color: Tone.white, alpha: 0.7 * k, glow: 0.7, a: 0.12)
        }
        if showsDebug { for id in run.spaces.keys { debug(&s, run, id, t) } }
    }

    private func obstacle(_ s: inout StageScene, _ o: Obstacle, _ space: PlayerSpace, _ t: Double, fill: RGB, edge: RGB, how: Passing?, floorY: Double) {
        let away = (o.arrival - t) * o.speed
        guard away < Course.distance * 1.15 else { return }
        let appear = min(1, (Course.distance * 1.15 - away) / (Course.distance * 0.2)), near = max(0, 1 - max(away, 0) / 5)
        for (i, solid) in o.solids(at: t).enumerated() {
            let z = solid.center.z * space.torso, gone = z < 0 ? max(0, 1 + z / (s.eye.distance * 0.42)) : 1
            guard gone > 0 else { continue }
            let hot = how == nil ? near : 0
            s.solid(solid, in: space, color: fill, edge: simd_mix(edge, Tone.white, RGB(repeating: Float(0.35 * hot))), alpha: appear * gone * (z < 0 ? 0.75 : 1), glow: 0.45 + 0.55 * hot, phase: Double(o.id * 7 + i), isWarning: o.pattern == .duckBar || o.pattern == .jumpBar)
            if z > -0.05 {
                let c = space.camera(solid.center), hx = solid.half.x * space.torso
                // Nearer the floor means a darker shadow.
                let high = min(1, max(0, (floorY - c.y) / space.torso - solid.half.y) / 3)
                s.floor(.shadow, x: (c.x - hx * 1.15)...(c.x + hx * 1.15), y: floorY, z: (c.z - 0.09)...(c.z + 0.09), color: RGB(0, 0, 0), alpha: 0.55 * (1 - 0.6 * high) * appear)
            }
        }
        // Where it is going to pass, drawn at the player's own depth. This is exactly what the collisions will test.
        let left = o.arrival - t
        if how == nil, left < 1.5, left > -o.crossing {
            let k = 1 - max(left, 0) / 1.5
            // A pose to copy says more than the edges of all its blocks.
            if let pose = o.stance { for p in pose.body().parts where p.part != .neck { s.shape(p.shape, in: space, color: edge, alpha: 0.05 + 0.16 * k, glow: 0.35 + 0.5 * k, z: 0.01) } }
            for solid in o.solids(at: o.arrival + o.crossing / 2) where o.stance == nil {
                let c = space.camera(SIMD3(solid.center.x, solid.center.y, 0)), h = Vec(solid.half.x, solid.half.y) * space.torso
                s.frame(c, half: h, angle: -solid.angle, corner: solid.corner * space.torso, color: edge, alpha: 0.10 + 0.55 * k * k, width: 0.006, glow: 0.3 + 0.5 * k)
                s.frame(c, half: h, angle: -solid.angle, corner: solid.corner * space.torso, color: edge, alpha: 0.10 * k, glow: 0.05)
            }
        }
    }

    /// Arrows beside the player that point the easy way.
    private func hints(_ s: inout StageScene, _ run: OverdriveRun, _ id: Int, _ space: PlayerSpace, _ t: Double) {
        guard let o = run.obstacles.first(where: { $0.arrival > t && run.outcome(id, $0.id) == nil }), o.isThreat, o.arrival - t < 1.7 else { return }
        let left = o.arrival - t, fade = min(1, (1.7 - left) * 3) * min(1, left * 4)
        var at = Vec(0, -0.3), angle = 0.0
        switch o.hint {
        case .left: at = Vec(-0.95, -0.2); angle = .pi
        case .right: at = Vec(0.95, -0.2)
        case .duck: at = Vec(-1, 0.5); angle = .pi / 2
        case .jump: at = Vec(-1, -1.6); angle = -.pi / 2
        case .armsUp: at = Vec(-1, 0.1); angle = -.pi / 2
        case .armsDown: at = Vec(-1, 0.1); angle = .pi / 2
        case .armsIn, .pose: return
        }
        // On the screen, not in the room: a picture that is not mirrored turns left and right around, and so does the arrow.
        let dir = Vec(cos(angle), sin(angle))
        for i in 0..<3 {
            let run = (t * 2.2 + Double(i) / 3).truncatingRemainder(dividingBy: 1), c = space.camera(at + Vec(dir.x, -dir.y) * (run * 0.75))
            s.sprite(.chevron, at: SIMD3(c.x, c.y, 0), radius: 0.19 * space.torso, color: Tone.amber, alpha: fade * sin(run * .pi), glow: 0.8, turned: angle)
            // Up and down arrows stand on both sides of the player, clear of the face.
            if abs(dir.x) < 0.1 { s.sprite(.chevron, at: SIMD3(c.x + 2 * space.torso, c.y, 0), radius: 0.19 * space.torso, color: Tone.amber, alpha: fade * sin(run * .pi), glow: 0.8, turned: angle) }
        }
    }

    private func streaks(_ s: inout StageScene, _ t: Double, _ speed: Double, _ heat: Double, _ floorY: Double, _ color: RGB) {
        var rng = SeededRandom(4)
        for i in 0..<18 {
            let side = i % 2 == 0 ? -1.0 : 1.0, x = s.aspect / 2 + side * .random(in: 1.05...2.0, using: &rng), y = Double.random(in: 0.02...floorY, using: &rng), start = Double.random(in: 0...4, using: &rng)
            let z = 4 - (t * speed * 1.2 + start).truncatingRemainder(dividingBy: 4.4)
            s.line(SIMD3(x, y, z), SIMD3(x, y, z + 0.25 + 0.5 * heat), radius: 0.0035, color: color, alpha: 0.5 * min(1, (4 - z) / 1.5) * min(1, max(0, (z + 0.4) * 3)), glow: 0.8)
        }
    }

    private func effect(_ s: inout StageScene, _ run: OverdriveRun, _ e: OverdriveEvent, age: Double, floorY: Double) {
        guard age >= 0, let space = run.spaces[e.player] else { return }
        let tor = space.torso
        switch e.kind {
        case let .hit(part, at, piece):
            let c = space.camera(at), p = SIMD3(c.x, c.y, -0.02)
            s.burst(at: p, age: age, size: tor * 0.32, count: look.isCalm ? 12 : 34, color: Tone.red, seed: UInt64(e.id))
            if age < 0.5 { s.sprite(.ring, at: p, radius: tor * (0.2 + 1.5 * age), color: Tone.red, alpha: 1 - age / 0.5, glow: 1, width: 0.14) }
            // The body part that was touched, on the player.
            if age < 0.9, let shape = run.debug(e.player).body?[part]?.shape { s.shape(shape, in: space, color: Tone.red, alpha: 0.6 * (1 - age / 0.9), glow: 0.9, z: -0.03) }
            if age < 0.6 { s.edge = SIMD4(1, 0.08, 0.16, max(s.edge.w, (look.isCalm ? 0.3 : 0.55) * (1 - age / 0.6))) }
            // What hit breaks into pieces.
            if age < 0.8, let o = run.obstacles.first(where: { $0.id == e.obstacle }) {
                let (fill, edge) = look.theme.colors[Self.category(o.hint)]
                var rng = SeededRandom(UInt64(e.id) &* 31)
                for (i, solid) in o.solids(at: e.time).enumerated() {
                    let n = i == piece ? 12 : 4
                    for _ in 0..<n {
                        let q = Vec(.random(in: -1...1, using: &rng) * solid.half.x, .random(in: -1...1, using: &rng) * solid.half.y), v = Vec(.random(in: -1.6...1.6, using: &rng), .random(in: -0.4...2.2, using: &rng))
                        let size = Double.random(in: 0.05...0.15, using: &rng), k = age / 0.8
                        let from = Vec(solid.center.x, solid.center.y) + q + v * age + Vec(0, -3.2 * age * age)
                        s.solid(Solid(center: SIMD3(from.x, from.y, solid.center.z - o.speed * age * 0.12), half: SIMD3(repeating: size * (1 - k * 0.6)), angle: .random(in: -3...3, using: &rng) * (1 + 3 * age)), in: space, color: fill, edge: edge, alpha: 1 - k, glow: 0.8)
                    }
                }
            }
        case let .passed(how, _):
            let life = 0.6
            guard age < life else { return }
            let k = age / life, color = how == .perfect ? Tone.cyan : how == .near ? Tone.amber : Tone.white
            // A wave over the floor for every dodge, brighter for good ones.
            let r = tor * (0.5 + 2.4 * k)
            s.floor(.ring, x: (space.home.x - r)...(space.home.x + r), y: floorY, z: (-r * 0.35)...(r * 0.35), color: color, alpha: (how == .dodge ? 0.35 : 0.9) * (1 - k), glow: 0.9, a: 0.09)
            if how == .near, let part = run.debug(e.player).body?[.chest]?.shape.points { for (i, p) in part.enumerated().prefix(4) { let c = space.camera(p); s.burst(at: SIMD3(c.x, c.y, 0), age: age, life: life, size: tor * 0.16, count: 7, color: Tone.amber, seed: UInt64(e.id * 9 + i)) } }
        case .streak:
            guard age < 1 else { return }
            for i in 0..<10 { let a = Double(i) / 10 * 2 * .pi, c = space.camera(Vec(cos(a) * 1.3, -0.7 + sin(a) * 1.6)); s.burst(at: SIMD3(c.x, c.y, 0.1), age: age - Double(i) * 0.02, life: 0.8, size: tor * 0.2, count: 8, color: i % 2 == 0 ? Tone.violet : Tone.cyan, seed: UInt64(e.id * 17 + i)) }
        case .lifeGained:
            let c = space.camera(Vec(0, 0.2)); s.burst(at: SIMD3(c.x, c.y, 0), age: age, life: 1, size: tor * 0.5, count: 24, color: Tone.green, seed: UInt64(e.id))
        case .out: if age < 1.5 { s.edge = SIMD4(1, 0.05, 0.1, max(s.edge.w, 0.6 * (1 - age / 1.5))) }
        case .lesson: break
        }
    }

    /// Everything the collisions know: green parts are trusted, yellow doubtful, grey ones guessed and never hit.
    private func debug(_ s: inout StageScene, _ run: OverdriveRun, _ id: Int, _ t: Double) {
        guard let space = run.spaces[id] else { return }
        let d = run.debug(id)
        for p in d.body?.parts ?? [] { s.shape(p.shape, in: space, color: !p.isSeen ? RGB(0.5, 0.5, 0.5) : p.confidence < 0.4 ? Tone.amber : Tone.green, alpha: 0.38, glow: 0.05, z: -0.02) }
        for o in run.obstacles { for solid in o.solids(at: t) { if let shape = solid.atPlayer { s.shape(Shape(shape.points, radius: 0.015), in: space, color: Tone.red, alpha: 0.9, glow: 0.5, z: -0.03) } } }
        let home = space.camera(Vec.zero); s.sprite(.ring, at: SIMD3(home.x, home.y, 0), radius: 0.06 * space.torso, color: Tone.white, glow: 0)
    }
}
