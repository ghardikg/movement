import GameCore
import MotionCore
import simd
import SwiftUI

public enum Palette {
    public static let night = Color(red: 0.035, green: 0.045, blue: 0.10)
    public static let dusk = Color(red: 0.13, green: 0.09, blue: 0.24)
    public static let left = Color(red: 0.25, green: 0.86, blue: 0.92)
    public static let right = Color(red: 1.0, green: 0.50, blue: 0.36)
    public static let move = Color(red: 1.0, green: 0.80, blue: 0.35)
    public static let ink = Color(red: 0.93, green: 0.95, blue: 1.0)
    public static func hand(_ s: Side) -> Color { s == .left ? left : right }
}

/// Remembers what the snapshots alone do not say: the charts, when each note was hit, and where the hands just were.
final class RenderMemory {
    struct Mark { var result: Judgement; var at: Double; var points: Int }
    var charts: [UInt8: Chart] = [:]
    var key: (UInt32, Difficulty) = (0, .normal)
    private var reaches: [UInt8: Reach] = [:]
    var judged: [UInt8: [Int: Mark]] = [:]
    /// The latest hit of each player's hand, for the pulse.
    var lastHit: [Int: Double] = [:]
    var trails: [Int: [(time: Double, at: Vec)]] = [:]
    var lastSong = 0.0
    var drawn = 0.0

    static func hand(_ player: UInt8, _ side: Side) -> Int { Int(player) * 2 + side.rawValue }

    func absorb(_ s: Snapshot, song: Double) {
        if key != (s.seed, s.difficulty) || song < lastSong - 1 {
            key = (s.seed, s.difficulty)
            charts = [:]; judged = [:]; lastHit = [:]
        }
        lastSong = song
        for p in s.players {
            if charts[p.id] == nil || reaches[p.id] != p.reach {
                charts[p.id] = Chart(seed: s.seed, difficulty: s.difficulty, reach: p.reach); reaches[p.id] = p.reach
            }
            for r in p.recent where judged[p.id]?[Int(r.note)] == nil {
                judged[p.id, default: [:]][Int(r.note)] = Mark(result: r.result, at: song, points: LumenRun.points(r.result, combo: p.combo))
                if r.result != .miss, let notes = charts[p.id]?.notes, Int(r.note) < notes.count, case let .orb(side, _) = notes[Int(r.note)].kind { lastHit[Self.hand(p.id, side)] = song }
            }
        }
    }

    func follow(_ s: Snapshot, clock: Double) {
        for p in s.players { for side in Side.allCases {
            let k = Self.hand(p.id, side)
            var t = trails[k] ?? []
            t.removeAll { clock - $0.time > 0.22 }
            if p.isVisible, let f = p.fists[side.rawValue] { if t.last?.at != f { t.append((clock, f)) } } else { t = [] }
            trails[k] = t
        } }
    }
}

/// The TV picture. Give it a closure that returns the newest snapshot and the song time to draw.
public struct LumenView: View {
    private let current: () -> (Snapshot, Double)
    private let waitingText: String
    private let onDraw: ((Snapshot) -> Void)?
    private let debug: (() -> [HitDebug])?
    @State private var memory = RenderMemory()

    /// `debug` adds the hit debug overlay. `onDraw` runs once for each new snapshot, right after it has been drawn. The display still has to show it.
    public init(waitingText: String = "Start a game on your phone", onDraw: ((Snapshot) -> Void)? = nil, debug: (() -> [HitDebug])? = nil, _ current: @escaping () -> (Snapshot, Double)) {
        self.current = current; self.waitingText = waitingText; self.onDraw = onDraw; self.debug = debug
    }

    public var body: some View {
        TimelineView(.animation) { timeline in
            // Reading the date is what makes the canvas redraw each frame.
            let clock = timeline.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: false) { g, size in
                let (snapshot, song) = current()
                if snapshot.phase == .playing || snapshot.phase == .paused { memory.absorb(snapshot, song: song) }
                memory.follow(snapshot, clock: clock)
                Painter(g: g, size: size, snapshot: snapshot, song: song, memory: memory, clock: clock, waitingText: waitingText, debug: debug?() ?? []).paint()
                if let onDraw, snapshot.capturedAt != memory.drawn { memory.drawn = snapshot.capturedAt; onDraw(snapshot) }
            }
        }
        .background(Palette.night)
        .ignoresSafeArea()
    }
}

private struct Painter {
    let g: GraphicsContext
    let size: CGSize
    let snapshot: Snapshot
    let song: Double
    let memory: RenderMemory
    let clock: Double
    let waitingText: String
    let debug: [HitDebug]

    /// Seconds a note is visible before it arrives.
    let travel = 1.9
    var u: CGFloat { size.height * 0.165 }

    struct Lane { var center: CGFloat; var width: CGFloat }

    func paint() {
        background()
        let n = max(snapshot.players.count, 1)
        let width = size.width / CGFloat(n)
        for i in 0..<n {
            let lane = Lane(center: width * (CGFloat(i) + 0.5), width: width)
            floor(lane, pulse: i < snapshot.players.count ? pulse(snapshot.players[i]) : 0)
            guard i < snapshot.players.count else { continue }
            let p = snapshot.players[i]
            if snapshot.phase == .playing || snapshot.phase == .paused { notes(lane, p) }
            trails(lane, p)
            avatar(lane, p)
            if let d = debug.first(where: { $0.player == Int(p.id) }) { overlay(lane, p, d) }
            hud(lane, p)
        }
        banner()
    }

    // MARK: Space

    /// Torsos from the player's shoulder centre; z is 0 at the player and 1 where notes appear.
    func point(_ lane: Lane, _ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        let s = scale(z)
        let vx = lane.center, vy = size.height * 0.30
        let px = lane.center + CGFloat(x) * u, py = size.height * 0.43 - CGFloat(y) * u
        return CGPoint(x: vx + (px - vx) * s, y: vy + (py - vy) * s)
    }

    func scale(_ z: Double) -> CGFloat { CGFloat(1 / (1 + max(z, -0.12) * 6)) }

    // MARK: Scene

    func background() {
        g.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
            Gradient(colors: [Palette.night, Palette.dusk, Palette.night]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        var rng = SeededRandom(3)
        for _ in 0..<70 {
            let x = Double.random(in: 0...1, using: &rng), y = Double.random(in: 0...0.62, using: &rng)
            let r = Double.random(in: 0.6...1.8, using: &rng) * size.height / 720
            let twinkle = 0.35 + 0.25 * sin(clock * Double.random(in: 0.4...1.4, using: &rng) + x * 20)
            g.fill(Path(ellipseIn: CGRect(x: x * size.width, y: y * size.height, width: r * 2, height: r * 2)),
                   with: .color(Palette.ink.opacity(twinkle)))
        }
    }

    /// 1 right after a hit, gone a quarter second later.
    func pulse(_ p: Snapshot.Player, _ side: Side? = nil) -> Double {
        let sides = side.map { [$0] } ?? Side.allCases
        guard snapshot.phase == .playing, let at = sides.compactMap({ memory.lastHit[RenderMemory.hand(p.id, $0)] }).max() else { return 0 }
        return max(0, 1 - (song - at) / 0.25)
    }

    func floor(_ lane: Lane, pulse: Double) {
        let depth = -2.72, half = Double(lane.width / u) / 2
        var rails = Path()
        for i in -4...4 {
            let x = Double(i) * half / 4
            rails.move(to: point(lane, x, depth, 0)); rails.addLine(to: point(lane, x, depth, 1.6))
        }
        g.stroke(rails, with: .color(Palette.left.opacity(0.22 + 0.35 * pulse)), lineWidth: size.height / 480 * (1 + pulse))
        // Bars roll toward the player on the beat.
        let beat = snapshot.phase == .playing ? song / Chart.beat : 0
        let step = Chart.beat / travel
        for k in 0..<8 {
            let z = (Double(k) + 1 - (beat - beat.rounded(.down))) * step
            guard z < 1.6 else { continue }
            var bar = Path()
            bar.move(to: point(lane, -half, depth, z)); bar.addLine(to: point(lane, half, depth, z))
            g.stroke(bar, with: .color(Palette.left.opacity(0.4 * (1 - z / 1.6))), lineWidth: max(1, 5 * scale(z) * size.height / 720))
        }
    }

    func notes(_ lane: Lane, _ p: Snapshot.Player) {
        let done = memory.judged[p.id] ?? [:]
        // Far notes first, so near ones cover them.
        for (i, note) in (memory.charts[p.id]?.notes ?? []).enumerated().reversed() {
            if let d = done[i] { burst(lane, note, d, age: song - d.at); continue }
            if case let .orb(side, at) = note.kind {
                // An orb reaches the player when it can first be hit, then waits there until it no longer can. What you
                // see is where you hit: perspective would otherwise draw it up to half a torso away from its hitbox.
                let left = note.time - song, z = max(0, (left - snapshot.early) / travel)
                guard z < 1, left > -snapshot.late - 0.1 else { continue }
                orb(lane, side, at, z, left, min(1, (1 - z) * 5) * (left < 0 ? max(0.25, 1 + left / (snapshot.late + 0.1)) : 1))
                continue
            }
            let z = (note.time - song) / travel
            guard z < 1, z > -0.12 else { continue }
            let fade = min(1, (1 - z) * 5)
            switch note.kind {
            case .orb: break
            case .beamHigh: beam(lane, y: 0.25...0.62, z, fade, "DUCK")
            case .beamLow: beam(lane, y: -2.65 ... -2.3, z, fade, "JUMP")
            case let .wall(side): wall(lane, side, z, fade)
            }
        }
    }

    func orb(_ lane: Lane, _ side: Side, _ at: Vec, _ z: Double, _ left: Double, _ fade: Double) {
        let c = point(lane, at.x, at.y, z), r = u * 0.30 * scale(z), color = Palette.hand(side)
        // Where and when to hit: a ring that waits at the player and closes on the orb exactly on the beat.
        if left < 0.9, left > 0 {
            let target = point(lane, at.x, at.y, 0), rr = u * (0.32 + 0.6 * left)
            g.stroke(Path(ellipseIn: CGRect(x: target.x - rr, y: target.y - rr, width: rr * 2, height: rr * 2)),
                     with: .color(color.opacity(0.85 * (1 - left / 0.9))), lineWidth: size.height / 260)
        }
        g.fill(Path(ellipseIn: CGRect(x: c.x - r * 2.1, y: c.y - r * 2.1, width: r * 4.2, height: r * 4.2)),
               with: .radialGradient(Gradient(colors: [color.opacity(0.55 * fade), .clear]), center: c, startRadius: r * 0.5, endRadius: r * 2.1))
        g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
               with: .radialGradient(Gradient(colors: [.white.opacity(fade), color.opacity(fade)]),
                                     center: CGPoint(x: c.x - r * 0.3, y: c.y - r * 0.35), startRadius: 0, endRadius: r * 1.2))
        // Hands differ by shape as well as colour: a bar for left, a cross for right.
        var mark = Path()
        mark.move(to: CGPoint(x: c.x, y: c.y - r * 0.45)); mark.addLine(to: CGPoint(x: c.x, y: c.y + r * 0.45))
        if side == .right { mark.move(to: CGPoint(x: c.x - r * 0.45, y: c.y)); mark.addLine(to: CGPoint(x: c.x + r * 0.45, y: c.y)) }
        g.stroke(mark, with: .color(Palette.night.opacity(0.7 * fade)), style: StrokeStyle(lineWidth: r * 0.2, lineCap: .round))
    }

    func beam(_ lane: Lane, y: ClosedRange<Double>, _ z: Double, _ fade: Double, _ word: String) {
        let a = point(lane, -1.6, y.upperBound, z), b = point(lane, 1.6, y.lowerBound, z)
        slab(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), z, fade, word)
    }

    func wall(_ lane: Lane, _ side: Side, _ z: Double, _ fade: Double) {
        let x = side == .left ? (-1.6, -0.12) : (0.12, 1.6)
        let a = point(lane, x.0, 0.75, z), b = point(lane, x.1, -2.7, z)
        slab(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), z, fade, side == .left ? "LEAN ▶" : "◀ LEAN")
    }

    func slab(_ r: CGRect, _ z: Double, _ fade: Double, _ word: String) {
        let shape = Path(roundedRect: r, cornerRadius: u * 0.09 * scale(z))
        g.fill(shape, with: .color(Palette.move.opacity(0.34 * fade)))
        g.stroke(shape, with: .color(Palette.move.opacity(fade)), lineWidth: max(1, u * 0.045 * scale(z)))
        g.draw(Text(word).font(.system(size: max(6, u * 0.3 * scale(z)), weight: .heavy, design: .rounded))
            .foregroundStyle(Palette.ink.opacity(fade)), at: CGPoint(x: r.midX, y: r.midY))
    }

    func burst(_ lane: Lane, _ note: Note, _ mark: RenderMemory.Mark, age: Double) {
        guard age >= 0, age < 0.6 else { return }
        let k = age / 0.6, result = mark.result
        var at = Vec(0, 0.95), color = Palette.move
        if case let .orb(side, p) = note.kind { at = p; color = Palette.hand(side) }
        let c = point(lane, at.x, at.y, 0)
        if result == .miss {
            g.draw(Text("miss").font(.system(size: u * 0.24, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.ink.opacity(0.6 * (1 - k))), at: CGPoint(x: c.x, y: c.y + u * 0.4 * k))
            return
        }
        func disc(_ p: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)) }
        // A flash on the spot, a ring running outwards, and sparks that fall a little.
        if k < 0.25 { g.fill(disc(c, u * 0.42), with: .radialGradient(Gradient(colors: [.white.opacity(0.9 * (1 - k * 4)), .clear]), center: c, startRadius: 0, endRadius: u * 0.42)) }
        let open = 1 - pow(1 - k, 3)
        g.stroke(disc(c, u * (0.3 + 0.75 * open)), with: .color(color.opacity(0.8 * (1 - k))), lineWidth: u * 0.07 * (1 - k))
        var rng = SeededRandom(UInt64(note.time * 1000))
        for i in 0..<18 {
            let a = (Double(i) + .random(in: -0.4...0.4, using: &rng)) / 18 * 2 * .pi, d = u * (0.25 + .random(in: 0.5...1.1, using: &rng) * open)
            let q = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d + u * 0.35 * k * k)
            g.fill(disc(q, u * 0.075 * (1 - k)), with: .color(i % 3 == 0 ? .white : color))
        }
        let word = [Judgement.good: "good", .great: "great", .perfect: "perfect"][result] ?? ""
        let y = c.y - u * (0.38 + 0.35 * open), fade = min(1, (1 - k) * 2)
        text(word, u * 0.25, CGPoint(x: c.x, y: y), Palette.ink.opacity(fade))
        text("+\(mark.points)", u * 0.3 * (1 + 0.3 * max(0, 1 - k * 5)), CGPoint(x: c.x, y: y - u * 0.28), color.opacity(fade))
    }

    /// A glowing tail behind each fist. It ends exactly where the game has the hand.
    func trails(_ lane: Lane, _ p: Snapshot.Player) {
        for side in Side.allCases {
            let t = memory.trails[RenderMemory.hand(p.id, side)] ?? []
            for (a, b) in zip(t, t.dropFirst()) {
                let fresh = max(0, 1 - (clock - b.time) / 0.22)
                var line = Path(); line.move(to: point(lane, a.at.x, a.at.y, 0)); line.addLine(to: point(lane, b.at.x, b.at.y, 0))
                g.stroke(line, with: .color(Palette.hand(side).opacity(0.55 * fresh)), style: StrokeStyle(lineWidth: u * 0.3 * fresh, lineCap: .round))
            }
        }
    }

    func avatar(_ lane: Lane, _ p: Snapshot.Player) {
        guard p.isVisible else { return }
        func at(_ j: Joint) -> CGPoint? { p[j].map { point(lane, $0.x, $0.y, 0) } }
        func bone(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat, _ c: Color) {
            var path = Path(); path.move(to: a); path.addLine(to: b)
            g.stroke(path, with: .color(c.opacity(0.22)), style: StrokeStyle(lineWidth: w * 2.2, lineCap: .round))
            g.stroke(path, with: .color(c), style: StrokeStyle(lineWidth: w, lineCap: .round))
        }
        for (a, b) in Joint.bones {
            guard let pa = at(a), let pb = at(b) else { continue }
            let left: Set<Joint> = [.leftElbow, .leftWrist], right: Set<Joint> = [.rightElbow, .rightWrist]
            bone(pa, pb, u * 0.07, left.contains(b) ? Palette.left : right.contains(b) ? Palette.right : Palette.ink.opacity(0.85))
        }
        if let n = at(.nose) {
            let r = u * 0.24
            g.fill(Path(ellipseIn: CGRect(x: n.x - r, y: n.y - r, width: r * 2, height: r * 2)), with: .color(Palette.ink.opacity(0.9)))
        }
        for side in Side.allCases {
            guard let fist = p.fists[side.rawValue] else { continue }
            let c = point(lane, fist.x, fist.y, 0), r = u * 0.17 * (1 + 0.35 * pulse(p, side))
            g.fill(Path(ellipseIn: CGRect(x: c.x - r * 2, y: c.y - r * 2, width: r * 4, height: r * 4)),
                   with: .radialGradient(Gradient(colors: [Palette.hand(side).opacity(0.7), .clear]), center: c, startRadius: r * 0.4, endRadius: r * 2))
            g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Palette.hand(side)))
        }
    }

    // MARK: Debug

    /// Everything the hit rules see: real (not predicted) hands, their paths, the live hitboxes, and why orbs were refused.
    func overlay(_ lane: Lane, _ p: Snapshot.Player, _ d: HitDebug) {
        func ring(_ at: Vec, _ r: Double) -> Path { let c = point(lane, at.x, at.y, 0), q = CGFloat(r) * u; return Path(ellipseIn: CGRect(x: c.x - q, y: c.y - q, width: q * 2, height: q * 2)) }
        let thin = size.height / 500, small = size.height * 0.02
        for (i, note) in (memory.charts[p.id]?.notes ?? []).enumerated() {
            guard case let .orb(side, at) = note.kind, memory.judged[p.id]?[i] == nil else { continue }
            let left = note.time - song
            guard left < 0.6, left > -snapshot.late else { continue }
            let open = left <= snapshot.early
            g.stroke(ring(at, snapshot.hitRadius), with: .color(open ? .green : .white.opacity(0.35)), style: StrokeStyle(lineWidth: thin * (open ? 2 : 1), dash: open ? [] : [6, 6]))
            if open, let h = d.paths[side]?.last {
                var line = Path(); line.move(to: point(lane, h.fist.x, h.fist.y, 0)); line.addLine(to: point(lane, at.x, at.y, 0))
                g.stroke(line, with: .color(.white.opacity(0.5)), lineWidth: thin)
                text(String(format: "%.2f", simd_distance(h.fist, at)), small, point(lane, (h.fist.x + at.x) / 2, (h.fist.y + at.y) / 2, 0), .white, weight: .semibold)
            }
        }
        let x = lane.center - lane.width / 2 + size.height * 0.05
        var y = size.height * 0.62
        func line(_ s: String, _ c: Color = Palette.ink) { text(s, small, CGPoint(x: x, y: y), c, weight: .semibold, anchor: .leading); y += small * 1.45 }
        for side in Side.allCases {
            let path = d.paths[side] ?? []
            for (a, b) in zip(path, path.dropFirst()) {
                var l = Path(); l.move(to: point(lane, a.fist.x, a.fist.y, 0)); l.addLine(to: point(lane, b.fist.x, b.fist.y, 0))
                g.stroke(l, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: thin, dash: b.sight == .guessed ? [3, 5] : []))
            }
            for q in path { g.fill(ring(q.fist, 0.022), with: .color(q.sight == .seen ? .green : q.sight == .doubtful ? .yellow : .red)) }
            let name = side == .left ? "Left" : "Right"
            guard let h = path.last else { line("\(name) hand: not seen", .red); continue }
            // A square for the tracked wrist, a cross for the estimated fist.
            let w = point(lane, h.wrist.x, h.wrist.y, 0), f = point(lane, h.fist.x, h.fist.y, 0), k = size.height * 0.011
            g.stroke(Path(CGRect(x: w.x - k, y: w.y - k, width: k * 2, height: k * 2)), with: .color(.white), lineWidth: thin * 1.5)
            var cross = Path()
            cross.move(to: CGPoint(x: f.x - k, y: f.y - k)); cross.addLine(to: CGPoint(x: f.x + k, y: f.y + k)); cross.move(to: CGPoint(x: f.x + k, y: f.y - k)); cross.addLine(to: CGPoint(x: f.x - k, y: f.y + k))
            g.stroke(cross, with: .color(.white), lineWidth: thin * 1.5)
            line(String(format: "%@ hand: %.0f%% sure, speed %.1f", name, h.confidence * 100, h.speed), h.sight == .seen ? .green : h.sight == .doubtful ? .yellow : .red)
        }
        line(String(format: "□ wrist  ✕ fist  ○ hitbox %.2f", snapshot.hitRadius), Palette.ink.opacity(0.7))
        for r in d.recent {
            let how = r.reason?.text ?? "missed"
            let far = r.distance.map { String(format: ", %.2f away", $0) } ?? "", off = r.offset.map { String(format: ", %+.0f ms", $0 * 1000) } ?? ""
            line("\(r.side == .left ? "Left" : "Right") missed: \(how)\(far)\(off)", r.isSuspicious ? .orange : Palette.ink)
        }
    }

    // MARK: Words

    func text(_ s: String, _ size: CGFloat, _ at: CGPoint, _ color: Color = Palette.ink, weight: Font.Weight = .heavy, anchor: UnitPoint = .center) {
        g.draw(Text(s).font(.system(size: size, weight: weight, design: .rounded)).monospacedDigit().foregroundStyle(color), at: at, anchor: anchor)
    }

    func hud(_ lane: Lane, _ p: Snapshot.Player) {
        let h = size.height, left = lane.center - lane.width / 2 + h * 0.05
        if snapshot.players.count > 1 { text("Player \(p.id + 1)", h * 0.028, CGPoint(x: left, y: h * 0.055), Palette.ink.opacity(0.7), weight: .semibold, anchor: .leading) }
        switch snapshot.phase {
        case .playing, .paused:
            text("\(p.score)", h * 0.07, CGPoint(x: left, y: h * 0.115), anchor: .leading)
            if p.combo >= 5 { text("\(p.combo) in a row", h * 0.034, CGPoint(x: left, y: h * 0.175), Palette.move, anchor: .leading) }
            if !p.isVisible { text("Step back into view", h * 0.045, CGPoint(x: lane.center, y: h * 0.5)) }
        case .calibrating:
            let r = u * 0.55, c = CGPoint(x: lane.center, y: h * 0.14)
            var ring = Path(); ring.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * p.ready), clockwise: false)
            g.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Palette.ink.opacity(0.2)), lineWidth: h * 0.012)
            g.stroke(ring, with: .color(Palette.move), style: StrokeStyle(lineWidth: h * 0.012, lineCap: .round))
            if p.ready >= 1 { text("✓", h * 0.06, c, Palette.move) }
        case .results:
            let y = h * 0.075
            for i in 0..<5 {
                text(i < p.stars ? "★" : "☆", h * 0.06, CGPoint(x: lane.center + CGFloat(i - 2) * h * 0.075, y: y), Palette.move)
            }
            text("\(p.score)", h * 0.1, CGPoint(x: lane.center, y: h * 0.17))
            text("Best run: \(p.bestCombo) in a row", h * 0.034, CGPoint(x: lane.center, y: h * 0.255), Palette.ink.opacity(0.8), weight: .semibold)
        case .waiting: break
        }
    }

    func banner() {
        let h = size.height, mid = size.width / 2
        switch snapshot.phase {
        case .waiting:
            text("Lumen Run", h * 0.13, CGPoint(x: mid, y: h * 0.42))
            text(waitingText, h * 0.04, CGPoint(x: mid, y: h * 0.54), Palette.ink.opacity(0.75), weight: .semibold)
        case .calibrating:
            text(!snapshot.players.isEmpty && snapshot.players.allSatisfy { $0.ready >= 1 } ? "Now stretch both arms out to the sides" : "Stand still with your whole body in view", h * 0.042, CGPoint(x: mid, y: h * 0.945), weight: .semibold)
        case .playing:
            if song < 0 { text("\(Int(ceil(-song)))", h * 0.3, CGPoint(x: mid, y: h * 0.4), Palette.move) }
        case .paused:
            text("Paused", h * 0.12, CGPoint(x: mid, y: h * 0.4))
        case .results:
            text("Raise both hands to play again", h * 0.045, CGPoint(x: mid, y: h * 0.945), weight: .semibold)
        }
    }
}
