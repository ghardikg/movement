import Arena
import GameCore
import GameRender
import MotionCapture
import MotionCore
import SwiftUI

extension AppModel {
    /// The camera picture with everything the chosen game draws over it.
    func stageScene() -> StageScene {
        let now = hostTime()
        // A lost picture on the way from the iPhone must not flash the screen black.
        if let i = frame?.image { lastPicture = (i, now) } else if now - lastPicture.time > 1 { lastPicture.image = nil }
        var mask: CameraImage?
        if look.hidesBehindPlayer == true, phase == .playing, let i = lastPicture.image, let t = frame?.time { outline.add(i, time: t); mask = outline.mask(at: t) }
        var s = StageScene(image: lastPicture.image?.buffer, mask: mask?.buffer, aspect: frame?.aspect ?? 16.0 / 9, fieldOfView: fieldOfView, look: look, time: now)
        if phase == .calibrating { s.dim = 0.05; s.blur = 0; zones(&s, now) } else if phase == .results { s.blur = max(s.blur, 0.4) } else if game == .overdrive, let run {
            var p = OverdrivePainter(look: look); p.showsDebug = showsHits
            p.paint(run, into: &s, now: now)
        } else if song != nil {
            let (snap, t) = current()
            lumenPainter.paint(snap, song: t, spaces: spaces, into: &s, clock: now)
        }
        if phase == .results { s.dim = max(s.dim, 0.55) }
        return s
    }

    /// Where to stand, as a frame around the body and a patch on the floor.
    private func zones(_ s: inout StageScene, _ now: Double) {
        guard let g = guide else { return }
        let ok = g.isReady || skipsGuide, pulse = 0.65 + 0.25 * sin(now * 3)
        for z in g.zones {
            let c = z.center, half = (z.max - z.min) / 2, color = ok ? Tone.green : Tone.player(z.index)
            s.frame(SIMD3(c.x, c.y, 0), half: half, corner: 0.05, color: color, alpha: ok ? 0.9 : pulse, width: 0.006, glow: 0.7)
            s.floor(.ring, x: (z.min.x + 0.08)...(z.max.x - 0.08), y: z.max.y, z: -0.1...0.1, color: color, alpha: 0.8, glow: 0.7, a: 0.1)
        }
        for p in frame?.players ?? [] where p.isVisible {
            guard let neck = p.position(.neck), let ready = calibration[p.id], ready > 0, ready < 1 else { continue }
            s.sprite(.ring, at: SIMD3(neck.x, neck.y + p.torso * 0.5, 0), radius: p.torso * (1.6 - 0.9 * ready), color: Tone.cyan, alpha: 0.35 + 0.6 * ready, glow: 0.9, width: 0.05)
        }
    }

    /// The camera as it is, for the diagnostics screen.
    func plainPicture() -> StageScene {
        var s = StageScene(); s.image = frame?.image?.buffer; s.aspect = frame?.aspect ?? 16.0 / 9; s.dim = 0; s.time = 0
        return s
    }

    var seatNames: [String] { [household.profile(0).name, household.profile(1).name] }
}

/// The game as the players see it, on this window or on the TV.
struct StagePane: View {
    @Environment(AppModel.self) private var model
    var key = "main"

    var body: some View {
        GeometryReader { geo in
            let s = Scale(geo.size)
            ZStack {
                LiveStage(key: key, quality: model.quality, onDraw: { model.stageDrawn() }) { model.stageScene() }
                switch model.phase {
                case .calibrating: SetupOverlay(s: s)
                case .results: results(s)
                default:
                    if model.game == .overdrive {
                        OverdriveHUD(names: model.seatNames, showsDebug: model.showsHits, now: { hostTime() }, scene: { _ in model.geometry }) { model.run }
                    } else {
                        LumenHUD(painter: model.lumenPainter, names: model.seatNames, spaces: { model.spaces }, scene: { model.geometry }, debug: model.showsHits ? { model.hitDebug() } : nil) { model.current() }
                    }
                    if model.phase == .paused { pauseMenu(s) }
                }
                if let h = model.hands.held, h.progress > 0.12, h.button == .pause && model.phase == .playing || h.button == .again && model.phase == .paused { hold(h, s) }
            }
        }
        .background(Tint.base).ignoresSafeArea()
    }

    private func pauseMenu(_ s: Scale) -> some View {
        HStack(spacing: s(0.025)) {
            StageButton(id: "resume", action: { model.togglePause() }) { BigLabel(text: "Resume", symbol: "play.fill", s: s, isOver: $0) }
            StageButton(id: "restart", action: { model.restart() }) { ChipLabel(text: "Start over", symbol: "arrow.counterclockwise", s: s, isOver: $0) }
            StageButton(id: "leave", action: { model.goHome() }) { ChipLabel(text: "Leave", symbol: "house.fill", s: s, isOver: $0) }
        }
        .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, s(0.22))
    }

    private func hold(_ h: PoseButtons.Held, _ s: Scale) -> some View {
        VStack(spacing: s(0.012)) {
            ZStack {
                Circle().stroke(.white.opacity(0.25), lineWidth: s(0.012))
                Circle().trim(to: h.progress).stroke(Tint.cyan, style: .init(lineWidth: s(0.012), lineCap: .round)).rotationEffect(.degrees(-90))
                Image(systemName: h.button == .pause ? "pause.fill" : "play.fill").font(.system(size: s(0.05)))
            }.frame(width: s(0.13), height: s(0.13))
            Text(h.button == .pause ? "Hold to pause" : "Hold to go on").font(s.text(0.03, .bold))
        }
        .foregroundStyle(.white).padding(s(0.03)).background(.black.opacity(0.6), in: .rect(cornerRadius: s(0.03)))
        .frame(maxHeight: .infinity, alignment: .top).padding(.top, s(0.14))
    }

    private var banner: String {
        guard model.game == .overdrive, let run = model.run else { return "" }
        if run.settings.mode == .versus {
            if let c = model.match?.champion { return "\(name(c, run)) wins the match" }
            let wins = model.match.map { m in "   " + run.seats.map { String(m.wins[$0] ?? 0) }.joined(separator: " : ") } ?? ""
            return run.winner.map { "\(name($0, run)) takes this round\(wins)" } ?? "A tie. This round is played again"
        }
        if run.settings.mode == .coop { return "Team score \(run.scores.values.map(\.score).reduce(0, +))" }
        return run.settings.mode == .tutorial ? "Tutorial done" : ""
    }
    private func name(_ id: Int, _ run: OverdriveRun) -> String {
        let seat = run.seats.firstIndex(of: id) ?? 0
        return model.seatNames[seat]
    }

    private func results(_ s: Scale) -> some View {
        VStack(spacing: s(0.02)) {
            ResultsBoard(cards: model.cards, banner: banner, footer: news)
            HStack(spacing: s(0.025)) {
                StageButton(id: "again", action: { model.playAgain() }) { BigLabel(text: again, symbol: "arrow.clockwise", s: s, isOver: $0) }
                StageButton(id: "lobby", action: { model.goHome() }) { ChipLabel(text: "All games", symbol: "square.grid.2x2.fill", s: s, isOver: $0) }
            }
            Text("Or raise both hands to play again").font(s.text(0.026)).foregroundStyle(.white.opacity(0.85)).padding(.bottom, s(0.03))
        }
    }
    private var again: String { if let m = model.match { m.champion == nil ? "Round \(m.round)" : "Rematch" } else { "Play again" } }
    /// Levels, achievements and the like, in one line.
    private var news: String {
        var out: [String] = []
        for (i, g) in model.gains.enumerated() {
            let who = model.gains.count > 1 ? "\(model.seatNames[i]): " : ""
            if g.levels > 0 { out.append(who + "Level \(model.household.profile(i).level)") }
            if g.finishedDaily { out.append(who + "daily challenge done") }
            for a in g.achievements.prefix(2) { if let a = Achievement.all.first(where: { $0.id == a }) { out.append(who + "achievement, \(a.title)") } }
            for t in g.themes { out.append(who + "new look, \(t.capitalized)") }
            if out.isEmpty, g.xp > 0, model.gains.count == 1 { out.append("+\(g.xp) experience") }
        }
        return out.joined(separator: "  •  ")
    }
}

/// Advice while the players get into place.
struct SetupOverlay: View {
    @Environment(AppModel.self) private var model
    let s: Scale

    var body: some View {
        let g = model.guide
        VStack(spacing: s(0.02)) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: s(0.011)) {
                    ForEach(g?.checks ?? [], id: \.kind) { c in
                        HStack(spacing: s(0.012)) {
                            Image(systemName: c.state == .ok ? "checkmark.circle.fill" : c.state == .warn ? "exclamationmark.circle.fill" : "xmark.circle.fill").foregroundStyle(c.state == .ok ? Color(Tone.green) : c.state == .warn ? Tint.amber : Tint.coral)
                            Text(Self.name(c.kind))
                        }
                    }
                    if let d = g?.distances.values.min() { Text(String(format: "About %.1f m away", d)).foregroundStyle(.white.opacity(0.8)) }
                }
                .font(s.text(0.026, .semibold)).padding(s(0.026)).background(.black.opacity(0.55), in: .rect(cornerRadius: s(0.022)))
                Spacer()
                #if os(iOS)
                lenses
                #endif
            }
            Spacer()
            if let text = model.guidance {
                Text(text).font(s.title(0.062)).multilineTextAlignment(.center).minimumScaleFactor(0.5).lineLimit(2)
                    .padding(.horizontal, s(0.05)).padding(.vertical, s(0.024)).background(.black.opacity(0.62), in: .rect(cornerRadius: s(0.03)))
            }
            HStack(spacing: s(0.02)) {
                if model.screen == .playing, g?.isReady != true, !model.skipsGuide {
                    StageButton(id: "skip", action: { model.skipsGuide = true }) { ChipLabel(text: "Start anyway", symbol: "forward.fill", s: s, isOver: $0) }
                }
                if model.screen == .setup { StageButton(id: "done", action: { model.goHome() }) { BigLabel(text: "Done", symbol: "checkmark", s: s, isOver: $0) } }
            }.frame(height: s(0.08))
        }
        .foregroundStyle(.white).padding(s(0.045))
    }

    #if os(iOS)
    private var lenses: some View {
        let found = CameraSource.lenses()
        return VStack(alignment: .trailing, spacing: s(0.012)) {
            ForEach(found, id: \.self) { l in Button { model.switchLens(l) } label: { ChipLabel(text: l.name, s: s, isOn: model.engine.camera.currentLens == l, isOver: false) }.buttonStyle(.plain) }
            if model.engine.camera.isLensFallback { Text("This iPhone does not have the lens you picked").font(s.text(0.024)).foregroundStyle(Tint.amber) }
            if !model.cameraSummary.isEmpty { Text(model.cameraSummary).font(s.text(0.02)).frame(maxWidth: s(0.6), alignment: .trailing).multilineTextAlignment(.trailing) }
        }
    }
    #endif

    static func name(_ k: SetupGuide.Kind) -> String {
        switch k {
        case .bodyInFrame: "Whole body in view"; case .head: "Head in view"; case .feet: "Feet in view"; case .distance: "Distance"
        case .centred: "In your place"; case .light: "Light"; case .angle: "Camera angle"; case .players: "Players"
        }
    }
}

/// The camera and everything over it. For saved pictures of the window it draws into plain images, since those leave out Metal views.
struct LiveStage: View {
    var key = "main", quality = StageQuality.automatic
    var onDraw: (@MainActor () -> Void)?
    let scene: @MainActor () -> StageScene
    static let savesPictures = UserDefaults.standard.string(forKey: "shots") != nil

    var body: some View {
        if Self.savesPictures {
            GeometryReader { geo in
                TimelineView(.periodic(from: .now, by: 0.1)) { t in
                    let _ = t.date
                    if let i = StageRenderer.shared?.image(scene(), width: Int(geo.size.width * 2), height: Int(geo.size.height * 2)) { Image(decorative: i, scale: 2) }
                }
            }
        } else { StageView(key: key, quality: quality, onDraw: onDraw, scene: scene) }
    }
}
