import Arena
import GameCore
import MotionCore
import simd
import SwiftUI

/// Scores, lives, words and warnings for Overdrive. Everything else on screen is drawn by the stage.
public struct OverdriveHUD: View {
    let run: @MainActor () -> OverdriveRun?
    let map: @MainActor (Vec) -> StageScene
    let now: @MainActor () -> Double
    let showsDebug: Bool
    let names: [String]
    /// `scene` only supplies the geometry, so its picture can be left out.
    public init(names: [String] = ["Player 1", "Player 2"], showsDebug: Bool = false, now: @escaping @MainActor () -> Double, scene: @escaping @MainActor (Vec) -> StageScene, run: @escaping @MainActor () -> OverdriveRun?) {
        self.run = run; map = scene; self.now = now; self.showsDebug = showsDebug; self.names = names
    }

    public var body: some View {
        TimelineView(.animation) { timeline in
            let _ = timeline.date
            Canvas { g, size in MainActor.assumeIsolated { if let r = run() { Self.draw(g, size, r, map(Vec(size.width, size.height)), now(), names: names, debug: showsDebug) } } }
        }
        .allowsHitTesting(false)
    }

    @MainActor public static func draw(_ g: GraphicsContext, _ size: CGSize, _ run: OverdriveRun, _ scene: StageScene, _ now: Double, names: [String], debug: Bool = false) {
        let ink = Ink(g: g, size: size), h = ink.h, t = run.time(at: now), pad = h * 0.045, W = Vec(size.width, size.height)
        guard run.state != .over else { return }
        let ids = run.seats
        for (n, id) in ids.enumerated() {
            guard let s = run.scores[id], let space = run.spaces[id] else { continue }
            let isLeft = n == 0, x = isLeft ? pad : size.width - pad, a: UnitPoint = isLeft ? .leading : .trailing, dir: CGFloat = isLeft ? 1 : -1, tint = Color(Tone.player(n))
            var y = pad + h * 0.035
            if ids.count > 1 { ink.text(names.indices.contains(n) ? names[n] : "Player \(n + 1)", h * 0.032, CGPoint(x: x, y: y), tint, weight: .bold, anchor: a); y += h * 0.062 }
            ink.text("\(s.score)", h * 0.082, CGPoint(x: x, y: y), anchor: a)
            y += h * 0.072
            if s.combo > 1 {
                ink.text("×\(s.multiplier)", h * 0.052, CGPoint(x: x, y: y), tint, anchor: a)
                // Fills up toward the next multiplier.
                let w = h * 0.2, fill = s.multiplier >= 8 ? 1 : CGFloat(s.combo % 5) / 5, bx = isLeft ? x + h * 0.105 : x - h * 0.105 - w
                ink.pill(CGRect(x: bx, y: y - h * 0.007, width: w, height: h * 0.014), .white.opacity(0.22)); ink.pill(CGRect(x: bx, y: y - h * 0.007, width: max(h * 0.014, w * fill), height: h * 0.014), tint)
                ink.text("\(s.combo) in a row", h * 0.026, CGPoint(x: x, y: y + h * 0.045), .white.opacity(0.85), weight: .semibold, anchor: a)
            }
            // Lives: bright blocks, on the right when playing alone.
            if let lives = s.lives {
                let q = h * 0.05, lx = ids.count == 1 ? size.width - pad : x, ld: CGFloat = ids.count == 1 ? -1 : dir, ly = ids.count == 1 ? pad + h * 0.035 : y + h * 0.1
                for i in 0..<max(3, lives) { life(g, CGPoint(x: lx + ld * (q / 2 + CGFloat(i) * q * 1.35), y: ly), q, i < lives) }
            }
            for p in popups(run, id, t) {
                let c = scene.screen(space.camera(SIMD3(0, 1.35, 0)), W), top = h * (ids.count > 1 ? 0.3 : 0.14), rise = h * 0.09 * CGFloat(p.age), fade = min(1, (0.9 - p.age) * 3), pop = 1 + 0.35 * max(0, 1 - p.age * 8)
                ink.text(p.text, h * 0.05 * pop, CGPoint(x: c.x, y: max(top, c.y - rise)), p.color.opacity(fade))
                if !p.points.isEmpty { ink.text(p.points, h * 0.034, CGPoint(x: c.x, y: max(top, c.y - rise) + h * 0.047), .white.opacity(fade), weight: .bold) }
            }
            if s.isOut { ink.text("Out", h * 0.09, CGPoint(x: scene.screen(space.camera(SIMD3(0, 0, 0)), W).x, y: size.height * 0.45), .white.opacity(0.85)) }
        }
        let mid = size.width / 2
        if let left = run.timeLeft { ink.text(String(format: "%d", Int(left.rounded(.up))), h * 0.075, CGPoint(x: mid, y: pad + h * 0.035), left < 10 ? Color(Tone.coral) : .white) }
        if run.settings.mode == .precision { let faced = run.scores[ids[0]]!.faced; ink.text("\(faced) of \(OverdriveRun.precisionCount)", h * 0.04, CGPoint(x: mid, y: pad + h * 0.03)) }
        if let team = run.teamLives { let q = h * 0.05; for i in 0..<5 { life(g, CGPoint(x: mid + (CGFloat(i) - 2) * q * 1.35, y: pad + h * 0.035), q, i < team) } }

        switch run.state {
        case let .countdown(until):
            let left = until - now, n = max(1, Int(left.rounded(.up))), k = left - left.rounded(.down)
            ink.text("\(n)", h * (0.26 + 0.05 * k), CGPoint(x: mid, y: size.height * 0.42), Color(Tone.cyan).opacity(0.5 + 0.5 * k))
            ink.text(run.settings.mode.title, h * 0.045, CGPoint(x: mid, y: size.height * 0.62))
        case let .waiting(p):
            banner(ink, ids.count > 1 ? "\(names.indices.contains(ids.firstIndex(of: p) ?? 9) ? names[ids.firstIndex(of: p)!] : "Player \(p + 1)"), step back into view" : "Step back into view", "The game waits for you")
        case .paused: banner(ink, "Paused", "Press space to go on")
        case .running:
            if run.settings.mode == .tutorial, run.lesson < OverdriveRun.lessons.count {
                let msg = run.events.last { if case .lesson = $0.kind { t - $0.time < 1.4 } else { false } }
                if case let .lesson(ok)? = msg?.kind { banner(ink, ok ? "Nice!" : "Try that again", "") } else {
                    ink.text(OverdriveRun.lessons[run.lesson].text, h * 0.06, CGPoint(x: mid, y: size.height * 0.91))
                    ink.text("Lesson \(run.lesson + 1) of \(OverdriveRun.lessons.count)", h * 0.03, CGPoint(x: mid, y: pad + h * 0.03), .white.opacity(0.85), weight: .semibold)
                }
            } else if let id = ids.first, let o = run.obstacles.first(where: { $0.arrival > t && run.outcome(id, $0.id) == nil }), o.arrival - t < 1.6, o.isThreat {
                let left = o.arrival - t
                ink.text(o.hint.text, h * 0.062, CGPoint(x: mid, y: size.height * 0.93), Color(Tone.amber).opacity(min(1, (1.6 - left) * 4) * min(1, left * 5)))
            }
        case .over: break
        }
        if debug { numbers(ink, run, ids, t) }
    }

    private static func banner(_ ink: Ink, _ big: String, _ small: String) {
        let y = ink.size.height * 0.45
        ink.g.fill(Path(CGRect(x: 0, y: y - ink.h * 0.12, width: ink.size.width, height: ink.h * 0.25)), with: .color(.black.opacity(0.55)))
        ink.text(big, ink.h * 0.085, CGPoint(x: ink.size.width / 2, y: small.isEmpty ? y : y - ink.h * 0.025))
        ink.text(small, ink.h * 0.034, CGPoint(x: ink.size.width / 2, y: y + ink.h * 0.06), .white.opacity(0.85), weight: .semibold)
    }

    private static func life(_ g: GraphicsContext, _ c: CGPoint, _ q: CGFloat, _ on: Bool) {
        let r = CGRect(x: c.x - q / 2, y: c.y - q / 2, width: q, height: q), p = Path(roundedRect: r, cornerRadius: q * 0.24)
        g.fill(p, with: .color(on ? Color(Tone.cyan, 0.9) : .black.opacity(0.35)))
        g.stroke(p, with: .color(.white.opacity(on ? 0.95 : 0.4)), lineWidth: q * 0.07)
    }

    struct Popup { var text: String, points: String, color: Color, age: Double }
    static func popups(_ run: OverdriveRun, _ id: Int, _ t: Double) -> [Popup] {
        run.events.filter { $0.player == id && t - $0.time < 0.9 && t >= $0.time }.compactMap { e in
            let age = t - e.time
            switch e.kind {
            case let .passed(how, points):
                let word = how == .perfect ? "Perfect" : how == .near ? "Close call" : "Dodged"
                return Popup(text: word, points: "+\(points)", color: how == .perfect ? Color(Tone.cyan) : how == .near ? Color(Tone.amber) : .white, age: age)
            case let .hit(part, _, _): return Popup(text: "Hit on the \(part.name)", points: "", color: Color(Tone.coral), age: age)
            case .lifeGained: return Popup(text: "Extra life", points: "", color: Color(Tone.green), age: age)
            default: return nil
            }
        }.suffix(1)
    }

    /// Debug mode: numbers behind every decision.
    private static func numbers(_ ink: Ink, _ run: OverdriveRun, _ ids: [Int], _ t: Double) {
        for (n, id) in ids.enumerated() {
            let d = run.debug(id), px = max(11, ink.h * 0.021), x = n == 0 ? ink.h * 0.045 : ink.size.width - ink.h * 0.045, a: UnitPoint = n == 0 ? .leading : .trailing
            var y = ink.size.height * 0.52
            func line(_ s: String, _ c: Color = .white) { ink.text(s, px, CGPoint(x: x, y: y), c, weight: .semibold, anchor: a); y += px * 1.5 }
            line(String(format: "game time %.2f, heat %.2f, %d on the way", t, run.heat, run.obstacles.count))
            if let o = d.nearest { line("\(o.pattern.title): " + (d.contactIn > 0 ? String(format: "%.2f s to contact", d.contactIn) : "at the player")) }
            if let c = d.closest { line(String(format: "closest %.2f at %@, seen %.0f%%", c, d.closestPart?.name ?? "", d.certainty * 100), c < 0.1 ? .orange : .white) }
            for (p, r) in d.rejections.sorted(by: { $0.key.rawValue < $1.key.rawValue }).prefix(4) { line("no hit on \(p.name): \(r.text)", .yellow) }
            for q in (d.body?.parts ?? []).filter({ !$0.isSeen }).prefix(3) { line("\(q.part.name) is a guess", .gray) }
        }
    }
}

/// The numbers of a finished round, ready to show and to save.
public struct RoundSummary: Equatable, Sendable {
    public struct Line: Equatable, Sendable { public var label: String, value: String; public init(_ l: String, _ v: String) { label = l; value = v } }
    public var title: String
    public var headline: String
    public var score: Int
    public var isRecord = false
    public var stars: Int
    public var lines: [Line]
    public var note = ""
    public init(title: String, headline: String, score: Int, isRecord: Bool = false, stars: Int, lines: [Line], note: String = "") { self.title = title; self.headline = headline; self.score = score; self.isRecord = isRecord; self.stars = stars; self.lines = lines; self.note = note }

    public static func overdrive(_ run: OverdriveRun, player: Int, name: String) -> RoundSummary {
        let s = run.scores[player] ?? OverdriveScore(), rate = s.dodgeRate
        var lines = [Line("Dodged", "\(s.avoided) of \(s.faced)"), Line("Perfect", "\(s.perfects)"), Line("Close calls", "\(s.nears)"), Line("Longest streak", "\(s.bestCombo)"), Line("Time", "\(Int(run.played)) s")]
        if run.settings.mode == .precision { lines.insert(Line("Precision", "\(Int((s.precision * 100).rounded()))%"), at: 0) }
        if let (part, n) = s.hitParts.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }) { lines.append(Line("Hit most on", "\(part.name), \(n) time\(n == 1 ? "" : "s")")) }
        var note = ""
        if let worst = s.byPattern.filter({ $0.value.hit > 0 }).max(by: { (Double($0.value.hit) / Double($0.value.faced), $1.key.rawValue) < (Double($1.value.hit) / Double($1.value.faced), $0.key.rawValue) }) { note = "Hardest for you: \(worst.key.title.lowercased())" }
        if s.unseen > 0 { note += (note.isEmpty ? "" : ". ") + "\(s.unseen) passed while the camera could not see you, and did not count" }
        return RoundSummary(title: run.settings.mode == .tutorial ? "You are ready" : name, headline: "Overdrive, \(run.settings.mode.title)", score: s.score, stars: s.faced == 0 ? 0 : rate > 0.95 ? 5 : rate > 0.88 ? 4 : rate > 0.75 ? 3 : rate > 0.5 ? 2 : 1, lines: lines, note: note)
    }
}

/// The end of a round, large enough for the TV.
public struct ResultsBoard: View {
    let cards: [RoundSummary], banner: String, footer: String
    public init(cards: [RoundSummary], banner: String = "", footer: String) { self.cards = cards; self.banner = banner; self.footer = footer }
    public var body: some View {
        GeometryReader { geo in
            let h = min(geo.size.height, geo.size.width * (cards.count > 1 ? 0.56 : 0.62))
            VStack(spacing: h * 0.025) {
                if !banner.isEmpty { Text(banner).font(.system(size: h * 0.075, weight: .heavy).width(.expanded)).foregroundStyle(Color(Tone.cyan)) }
                HStack(alignment: .top, spacing: h * 0.03) { ForEach(cards.indices, id: \.self) { card(cards[$0], h) } }
                Text(footer).font(.system(size: h * 0.034, weight: .semibold)).foregroundStyle(.white.opacity(0.9)).shadow(color: .black, radius: 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private func card(_ c: RoundSummary, _ h: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: h * 0.014) {
            HStack(alignment: .firstTextBaseline) {
                Text(c.title).font(.system(size: h * 0.045, weight: .bold)); Spacer(minLength: h * 0.03)
                HStack(spacing: h * 0.006) { ForEach(0..<5, id: \.self) { Image(systemName: $0 < c.stars ? "star.fill" : "star").font(.system(size: h * 0.028)).foregroundStyle(Color(Tone.amber)) } }
            }
            Text(c.headline).font(.system(size: h * 0.026, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            HStack(alignment: .firstTextBaseline, spacing: h * 0.02) {
                Text("\(c.score)").font(.system(size: h * 0.12, weight: .heavy).width(.expanded)).monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                if c.isRecord { Text("New record").font(.system(size: h * 0.028, weight: .bold)).foregroundStyle(.black).padding(.horizontal, h * 0.016).padding(.vertical, h * 0.007).background(Color(Tone.cyan), in: .capsule) }
            }
            ForEach(c.lines, id: \.label) { l in
                HStack { Text(l.label).foregroundStyle(.white.opacity(0.75)); Spacer(); Text(l.value).fontWeight(.bold).monospacedDigit() }.font(.system(size: h * 0.032))
            }
            if !c.note.isEmpty { Text(c.note).font(.system(size: h * 0.025)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true) }
        }
        .foregroundStyle(.white).padding(h * 0.04).frame(width: h * (cards.count > 1 ? 0.8 : 0.9))
        .background(Color(red: 0.05, green: 0.055, blue: 0.08).opacity(0.86), in: .rect(cornerRadius: h * 0.03))
        .overlay(RoundedRectangle(cornerRadius: h * 0.03).strokeBorder(.white.opacity(0.14)))
    }
}
