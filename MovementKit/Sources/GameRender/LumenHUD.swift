import Arena
import GameCore
import MotionCore
import simd
import SwiftUI

/// Scores and words for Lumen Run, over the stage.
public struct LumenHUD: View {
    let current: @MainActor () -> (Snapshot, Double), spaces: @MainActor () -> [Int: PlayerSpace], scene: @MainActor () -> StageScene, painter: LumenPainter, debug: (@MainActor () -> [HitDebug])?, names: [String]
    public init(painter: LumenPainter, names: [String], spaces: @escaping @MainActor () -> [Int: PlayerSpace], scene: @escaping @MainActor () -> StageScene, debug: (@MainActor () -> [HitDebug])? = nil, _ current: @escaping @MainActor () -> (Snapshot, Double)) {
        self.painter = painter; self.names = names; self.spaces = spaces; self.scene = scene; self.debug = debug; self.current = current
    }
    public var body: some View {
        TimelineView(.animation) { t in
            let _ = t.date
            Canvas { g, size in MainActor.assumeIsolated { let (s, song) = current(); Self.draw(g, size, s, song, spaces: spaces(), scene: scene(), painter: painter, names: names, debug: debug?() ?? []) } }
        }.allowsHitTesting(false)
    }

    @MainActor public static func draw(_ g: GraphicsContext, _ size: CGSize, _ snap: Snapshot, _ song: Double, spaces: [Int: PlayerSpace], scene: StageScene, painter: LumenPainter, names: [String], debug: [HitDebug] = []) {
        let ink = Ink(g: g, size: size), h = ink.h, pad = h * 0.045, W = Vec(size.width, size.height), mid = size.width / 2
        guard snap.phase == .playing || snap.phase == .paused else { return }
        let players = snap.players.sorted { (spaces[Int($0.id)]?.home.x ?? 0) < (spaces[Int($1.id)]?.home.x ?? 0) }
        for (n, p) in players.enumerated() {
            let isLeft = n == 0, x = isLeft ? pad : size.width - pad, a: UnitPoint = isLeft ? .leading : .trailing
            var y = pad + h * 0.035
            if players.count > 1 { ink.text(names.indices.contains(n) ? names[n] : "Player \(n + 1)", h * 0.032, CGPoint(x: x, y: y), Color(Tone.player(n)), weight: .bold, anchor: a); y += h * 0.062 }
            ink.text("\(p.score)", h * 0.082, CGPoint(x: x, y: y), anchor: a)
            if p.combo >= 5 { ink.text("\(p.combo) in a row", h * 0.036, CGPoint(x: x, y: y + h * 0.075), Color(Tone.amber), anchor: a) }
            if !p.isVisible { ink.text("Step back into view", h * 0.06, CGPoint(x: mid, y: size.height * 0.5)) }
        }
        for p in painter.popups(snap, song: song, spaces: spaces) {
            let c = scene.screen(p.at, W), fade = min(1, (0.75 - p.age) * 4), rise = h * (0.075 + 0.07 * p.age), pop = 1 + 0.3 * max(0, 1 - p.age * 8)
            ink.text(p.text, h * 0.036 * (p.points.isEmpty ? 1 : pop), CGPoint(x: c.x, y: c.y - rise), Color(p.color).opacity(fade))
            if !p.points.isEmpty { ink.text(p.points, h * 0.028, CGPoint(x: c.x, y: c.y - rise + h * 0.033), .white.opacity(fade), weight: .bold) }
        }
        if snap.phase == .paused { ink.g.fill(Path(CGRect(x: 0, y: size.height * 0.45 - h * 0.12, width: size.width, height: h * 0.25)), with: .color(.black.opacity(0.55))); ink.text("Paused", h * 0.085, CGPoint(x: mid, y: size.height * 0.45)) } else if song < 0 {
            let left = -song, k = left - left.rounded(.down)
            ink.text("\(Int(left.rounded(.up)))", h * (0.26 + 0.05 * k), CGPoint(x: mid, y: size.height * 0.42), Color(Tone.cyan).opacity(0.5 + 0.5 * k))
            ink.text("Hit each orb when its ring closes", h * 0.042, CGPoint(x: mid, y: size.height * 0.62), weight: .bold)
            ink.text("Cyan with your left hand, orange with your right", h * 0.032, CGPoint(x: mid, y: size.height * 0.68), .white.opacity(0.9), weight: .semibold)
        }
        for d in debug { if let sp = spaces[d.player] { overlay(ink, snap, song, d, sp, scene, painter, W, isLeft: Int(players.first?.id ?? 0) == d.player) } }
    }

    /// Everything the hit rules see: the measured hands, their paths, the live hit areas, and why orbs were refused.
    @MainActor private static func overlay(_ ink: Ink, _ snap: Snapshot, _ song: Double, _ d: HitDebug, _ sp: PlayerSpace, _ scene: StageScene, _ painter: LumenPainter, _ W: Vec, isLeft: Bool) {
        let g = ink.g, thin = ink.h / 450, small = ink.h * 0.021, unit = CGFloat(scene.map(W).scale * sp.torso)
        func at(_ v: Vec) -> CGPoint { let c = scene.screen(sp.camera(SIMD3(v.x, v.y, 0)), W); return CGPoint(x: c.x, y: c.y) }
        func ring(_ v: Vec, _ r: Double) -> Path { let c = at(v), q = CGFloat(r) * unit; return Path(ellipseIn: CGRect(x: c.x - q, y: c.y - q, width: q * 2, height: q * 2)) }
        func line(_ a: Vec, _ b: Vec, _ c: Color, dash: [CGFloat] = []) { var p = Path(); p.move(to: at(a)); p.addLine(to: at(b)); g.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: thin * 1.4, dash: dash)) }
        for (i, note) in (painter.memory.charts[UInt8(d.player)]?.notes ?? []).enumerated() {
            guard case let .orb(side, pos) = note.kind, painter.memory.judged[UInt8(d.player)]?[i] == nil else { continue }
            let left = note.time - song
            guard left < 0.6, left > -snap.late else { continue }
            let open = left <= snap.early
            g.stroke(ring(pos, snap.hitRadius), with: .color(open ? .green : .white.opacity(0.4)), style: StrokeStyle(lineWidth: thin * (open ? 2.5 : 1), dash: open ? [] : [6, 6]))
            if open, let hand = d.paths[side]?.last { line(hand.fist, pos, .white.opacity(0.6)); let m = at((hand.fist + pos) / 2); ink.text(String(format: "%.2f", simd_distance(hand.fist, pos)), small, m, weight: .semibold) }
        }
        let x = isLeft ? ink.h * 0.045 : ink.size.width - ink.h * 0.045, a: UnitPoint = isLeft ? .leading : .trailing
        var y = ink.size.height * 0.56
        func say(_ s: String, _ c: Color = .white) { ink.text(s, small, CGPoint(x: x, y: y), c, weight: .semibold, anchor: a); y += small * 1.5 }
        for side in Side.allCases {
            let path = d.paths[side] ?? [], name = side == .left ? "Left" : "Right"
            for (p, q) in zip(path, path.dropFirst()) { line(p.fist, q.fist, .white.opacity(0.8), dash: q.sight == .guessed ? [3, 5] : []) }
            for q in path { g.fill(ring(q.fist, 0.025), with: .color(q.sight == .seen ? .green : q.sight == .doubtful ? .yellow : .red)) }
            guard let h = path.last else { say("\(name) hand: not seen", .red); continue }
            let w = at(h.wrist), f = at(h.fist), k = ink.h * 0.012
            g.stroke(Path(CGRect(x: w.x - k, y: w.y - k, width: k * 2, height: k * 2)), with: .color(.white), lineWidth: thin * 1.5)
            var cross = Path(); cross.move(to: CGPoint(x: f.x - k, y: f.y - k)); cross.addLine(to: CGPoint(x: f.x + k, y: f.y + k)); cross.move(to: CGPoint(x: f.x + k, y: f.y - k)); cross.addLine(to: CGPoint(x: f.x - k, y: f.y + k))
            g.stroke(cross, with: .color(.white), lineWidth: thin * 1.5)
            say(String(format: "%@ hand: %.0f%% sure, speed %.1f", name, h.confidence * 100, h.speed), h.sight == .seen ? .green : h.sight == .doubtful ? .yellow : .red)
        }
        say(String(format: "square: wrist, cross: fist, circle: hit area %.2f", snap.hitRadius))
        for r in d.recent {
            let far = r.distance.map { String(format: ", %.2f away", $0) } ?? "", off = r.offset.map { String(format: ", %+.0f ms", $0 * 1000) } ?? ""
            say("\(r.side == .left ? "Left" : "Right") missed: \(r.reason?.text ?? "missed")\(far)\(off)", r.isSuspicious ? .orange : .white)
        }
    }
}
