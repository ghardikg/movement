import Arena
import GameCore
import GameRender
import MotionCore
import SwiftUI

/// Lobby, statistics and settings. Shown on this window and, with hands-free menus, on the TV too.
struct MenuScreen: View {
    @Environment(AppModel.self) private var model
    var isTV = false

    var body: some View {
        GeometryReader { geo in
            let s = Scale(geo.size)
            ZStack {
                Tint.base.ignoresSafeArea()
                switch model.screen {
                case .progress: ProgressScreen(s: s, isTV: isTV)
                case .settings: SettingsScreen(s: s)
                default: Lobby(s: s, isTV: isTV)
                }
            }
            .foregroundStyle(.white)
        }
        .modifier(HandLayer(isPrimary: isTV || !model.hasExternalDisplay))
        #if os(macOS)
        .ignoresSafeArea()
        #endif
    }
}

extension GameKind {
    static var ready: [GameKind] { allCases }
    var line: String {
        switch self {
        case .overdrive: "Obstacles fly at you. Get your whole body out of the way."
        case .lumen: "Punch the lights to the music. Duck, jump and lean past the rest."
        }
    }
    var effort: String { self == .overdrive ? "High effort" : "Medium effort" }
    var space: String { "2 m by 2 m" }
    var people: String { "1 or 2 players" }
}

private struct Lobby: View {
    @Environment(AppModel.self) private var model
    let s: Scale, isTV: Bool
    @State private var showsConnection = false

    var body: some View {
        @Bindable var model = model
        ZStack {
            // The chosen game fills the room behind the menu.
            Image("cover-\(model.game.rawValue)").resizable().aspectRatio(contentMode: .fill)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity).clipped()
                .overlay(LinearGradient(stops: [.init(color: Tint.base.opacity(0.97), location: 0), .init(color: Tint.base.opacity(0.86), location: 0.36), .init(color: Tint.base.opacity(0.05), location: 0.72)], startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(stops: [.init(color: Tint.base.opacity(0.75), location: 0), .init(color: .clear, location: 0.2), .init(color: .clear, location: 0.6), .init(color: Tint.base.opacity(0.95), location: 1)], startPoint: .top, endPoint: .bottom))
                .id(model.game).transition(.opacity).allowsHitTesting(false).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                bar
                Spacer(minLength: s(0.02))
                hero
                Spacer(minLength: s(0.02))
                shelf
            }.padding(s(0.045))
        }
        .animation(.easeInOut(duration: 0.3), value: model.game)
        .sheet(isPresented: $showsConnection) { ConnectionSheet() }
    }

    private var bar: some View {
        HStack(spacing: s(0.014)) {
            Text("MOVEMENT").font(s.title(0.042)).lineLimit(1).fixedSize()
            Spacer()
            StageButton(id: "stats", action: { model.show(.progress) }) { ChipLabel(text: "Players", symbol: "person.2.fill", s: s, isOver: $0) }
            StageButton(id: "camera", action: { model.openSetup() }) { ChipLabel(text: "Camera check", symbol: "camera.viewfinder", s: s, isOver: $0) }
            if !isTV { StageButton(id: "connect", action: { showsConnection = true }) { ChipLabel(text: "Camera and TV", symbol: "tv", s: s, isOver: $0) } }
            StageButton(id: "settings", action: { model.show(.settings) }) { ChipLabel(text: "Settings", symbol: "gearshape.fill", s: s, isOver: $0) }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: s(0.018)) {
            Text(model.game.title).font(s.title(0.105)).lineLimit(1).minimumScaleFactor(0.5)
            Text(model.game.line).font(s.text(0.032)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: s(1.0), alignment: .leading)
            facts
            if model.game == .overdrive {
                Grid(horizontalSpacing: s(0.012), verticalSpacing: s(0.012)) {
                    GridRow { ForEach([OverdriveMode.classic, .endless, .timeAttack, .precision]) { mode($0) } }
                    GridRow { ForEach([OverdriveMode.tutorial, .versus, .coop]) { mode($0) } }
                }.frame(maxWidth: s(1.0))
                Text(model.overdrive.mode.detail).font(s.text(0.026)).foregroundStyle(.white.opacity(0.9))
            } else {
                HStack(spacing: s(0.012)) {
                    ForEach([1, 2], id: \.self) { n in StageButton(id: "players\(n)", action: { model.playerCount = n }) { ChipLabel(text: n == 1 ? "1 player" : "2 players", symbol: n == 1 ? "person.fill" : "person.2.fill", s: s, isOn: model.playerCount == n, isOver: $0) } }
                }
            }
            HStack(spacing: s(0.012)) {
                ForEach(Difficulty.allCases, id: \.self) { d in
                    StageButton(id: "level\(d.rawValue)", action: { if model.game == .overdrive { model.overdrive.difficulty = d } else { model.difficulty = d } }) {
                        ChipLabel(text: d.name, s: s, isOn: (model.game == .overdrive ? model.overdrive.difficulty : model.difficulty) == d, isOver: $0)
                    }
                }
            }
            StageButton(id: "play", action: go) { BigLabel(text: playTitle, symbol: "play.fill", s: s, isOver: $0) }.keyboardShortcut(.defaultAction).padding(.top, s(0.008))
        }
    }

    private var playTitle: String {
        #if os(iOS)
        if model.mode == .phoneController { return "Connect to the Mac" }
        #endif
        return "Play"
    }
    private func go() {
        #if os(iOS)
        if model.mode == .phoneController { model.openController(); return }
        #endif
        model.play()
    }

    private func mode(_ m: OverdriveMode) -> some View {
        StageButton(id: "mode.\(m.rawValue)", action: { model.overdrive.mode = m }) { ChipLabel(text: m.title, s: s, isOn: model.overdrive.mode == m, isOver: $0, wide: true) }
    }

    private var facts: some View {
        HStack(spacing: s(0.028)) {
            Label(model.game.people, systemImage: "person.2"); Label(model.game.effort, systemImage: "flame"); Label(model.game.space, systemImage: "ruler")
            if let best = model.household.profile(0).best(model.game) { Label("Best \(best)", systemImage: "trophy").foregroundStyle(Tint.amber) }
        }.font(s.text(0.024, .semibold)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
    }

    private var shelf: some View {
        HStack(alignment: .bottom, spacing: s(0.02)) {
            ForEach(GameKind.ready) { g in
                StageButton(id: "game.\(g.rawValue)", action: { model.game = g }) { over in
                    Image("cover-\(g.rawValue)").resizable().aspectRatio(contentMode: .fill).frame(width: s(0.29), height: s(0.163)).clipped()
                        .overlay(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom))
                        .overlay(alignment: .bottomLeading) { Text(g.title).font(s.text(0.025, .bold)).padding(s(0.014)) }
                        .clipShape(.rect(cornerRadius: s(0.02)))
                        .overlay(RoundedRectangle(cornerRadius: s(0.02)).strokeBorder(model.game == g ? Tint.cyan : .white.opacity(over ? 0.7 : 0.18), lineWidth: s(model.game == g ? 0.005 : 0.002)))
                        .scaleEffect(over ? 1.04 : 1)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: s(0.01)) {
                let me = model.household.profile(0), daily = DailyChallenge(date: .now), done = me.dailyDone.contains(daily.id)
                Label("Today: \(daily.text)", systemImage: done ? "checkmark.seal.fill" : "calendar").foregroundStyle(done ? Color(Tone.green) : .white)
                Text("\(me.name), level \(me.level)" + (model.activePlayers == 2 ? "   and   \(model.household.profile(1).name), level \(model.household.profile(1).level)" : ""))
                Text(connection)
            }.font(s.text(0.023, .medium)).multilineTextAlignment(.trailing)
        }
    }

    private var connection: String {
        #if os(macOS)
        let camera = model.mode == .phoneController ? (model.remote.isConnected ? "iPhone camera" : "iPhone not connected yet") : model.cameras.first { $0.id == model.cameraID }?.name ?? "Default camera"
        let screen = model.display.selection == GameDisplay.here ? nil : model.display.others.first { $0.name == model.display.selection } ?? model.display.others.first
        return "\(camera), game on \(screen?.name ?? "this screen")"
        #else
        return model.mode == .phoneController ? "This iPhone is the camera" : model.hasExternalDisplay ? "TV connected" : "No TV connected"
        #endif
    }
}

/// Levels, records, achievements, and who is who.
private struct ProgressScreen: View {
    @Environment(AppModel.self) private var model
    let s: Scale, isTV: Bool
    @State private var seat = 0
    @State private var name = ""

    var body: some View {
        let p = model.household.profile(seat)
        VStack(alignment: .leading, spacing: s(0.028)) {
            HStack(spacing: s(0.014)) {
                StageButton(id: "back", action: { model.show(.home) }) { ChipLabel(text: "Back", symbol: "chevron.left", s: s, isOver: $0) }.keyboardShortcut(.cancelAction)
                Text("Players").font(s.title(0.05))
                Spacer()
                ForEach(0..<2, id: \.self) { i in
                    StageButton(id: "seat\(i)", action: { seat = i }) { ChipLabel(text: "\(i == 0 ? "Left" : "Right"): \(model.household.profile(i).name)", symbol: "person.fill", s: s, isOn: seat == i, isOver: $0) }
                }
            }
            HStack(alignment: .top, spacing: s(0.03)) {
                VStack(alignment: .leading, spacing: s(0.02)) {
                    if isTV { Text(p.name).font(s.text(0.05, .bold)) } else {
                        TextField("Name", text: $name).textFieldStyle(.plain).font(s.text(0.05, .bold)).onSubmit { model.household.rename(p.id, name) }
                            .onChange(of: p.id, initial: true) { name = p.name }.onDisappear { model.household.rename(p.id, name) }
                    }
                    HStack(alignment: .firstTextBaseline) { Text("Level \(p.level)").font(s.text(0.036, .bold)).foregroundStyle(Tint.cyan); Spacer(); Text("\(p.xp - Profile.experience(for: p.level)) of \(Profile.experience(for: p.level + 1) - Profile.experience(for: p.level))").font(s.text(0.023)) }
                    GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Tint.raised); Capsule().fill(Tint.cyan).frame(width: max(g.size.height, g.size.width * p.levelProgress)) } }.frame(height: s(0.014))
                    VStack(spacing: s(0.012)) {
                        row("Rounds", "\(p.rounds)"); row("Time playing", Duration.seconds(p.seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                        row("Longest streak", "\(p.bestStreak)"); row("Perfects", "\(p.perfects)"); row("Matches won", "\(p.wins)")
                    }
                    Text("Play as").font(s.text(0.026, .bold)).padding(.top, s(0.01))
                    let ids = model.household.profiles.prefix(6)
                    LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: s(0.01)) {
                        ForEach(ids) { q in StageButton(id: "as.\(q.id)", action: { model.household.rename(p.id, name.isEmpty ? p.name : name); model.household.sit(q.id, seat: seat) }) { ChipLabel(text: q.name, s: s, isOn: q.id == p.id, isOver: $0, wide: true) } }
                        if model.household.profiles.count < 6 { StageButton(id: "add", action: { model.household.addPlayer(seat: seat) }) { ChipLabel(text: "New player", symbol: "plus", s: s, isOver: $0, wide: true) } }
                    }
                }.frame(width: s(0.56))
                VStack(alignment: .leading, spacing: s(0.02)) {
                    Text("Best scores").font(s.text(0.03, .bold))
                    let bests = p.bests.sorted { $0.value > $1.value }.prefix(4)
                    if bests.isEmpty { Text("Finish a round and it appears here.").font(s.text(0.026)).foregroundStyle(.white.opacity(0.8)) }
                    ForEach(bests, id: \.key) { k, v in row(Self.title(k), "\(v)") }
                    Text("Achievements").font(s.text(0.03, .bold)).padding(.top, s(0.012))
                    LazyVGrid(columns: Array(repeating: .init(.flexible(), spacing: s(0.014)), count: 3), spacing: s(0.011)) {
                        ForEach(Achievement.all) { a in
                            let got = p.achievements[a.id] != nil
                            VStack(alignment: .leading, spacing: s(0.006)) {
                                HStack { Image(systemName: a.symbol).foregroundStyle(got ? Tint.amber : .white.opacity(0.45)); Text(a.title).font(s.text(0.023, .bold)).lineLimit(1).minimumScaleFactor(0.7) }
                                Text(a.detail).font(s.text(0.019)).foregroundStyle(.white.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.7)
                                ProgressView(value: a.progress(p)).tint(got ? Tint.amber : Tint.cyan)
                            }
                            .padding(.horizontal, s(0.014)).padding(.vertical, s(0.011)).frame(maxWidth: .infinity, alignment: .leading).background(Tint.panel, in: .rect(cornerRadius: s(0.014)))
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }.padding(s(0.045))
    }
    private func row(_ a: String, _ b: String) -> some View { HStack { Text(a); Spacer(); Text(b).fontWeight(.bold).monospacedDigit() }.font(s.text(0.026)) }
    static func title(_ key: String) -> String {
        let p = key.split(separator: ".").map(String.init), g = GameKind(rawValue: p[0])?.title ?? p[0]
        if p.count == 3, let d = UInt8(p[2]).flatMap(Difficulty.init) { return "\(g), \(d.name)" }
        return "\(g), \(OverdriveMode(rawValue: p.last ?? "")?.title ?? "")"
    }
}

/// Large choices, so they work with a hand from across the room.
private struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    let s: Scale

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: s(0.024)) {
            HStack(spacing: s(0.014)) {
                StageButton(id: "back", action: { model.show(.home) }) { ChipLabel(text: "Back", symbol: "chevron.left", s: s, isOver: $0) }.keyboardShortcut(.cancelAction)
                Text("Settings").font(s.title(0.05))
            }
            HStack(alignment: .top, spacing: s(0.045)) {
                VStack(alignment: .leading, spacing: s(0.022)) {
                    head("Your room and body")
                    pick("Movement", MovementLimits.Intensity.allCases.map { ($0.rawValue.capitalized, $0) }, $model.overdrive.intensity)
                    pick("Room", [("Normal", false), ("Small", true)], $model.overdrive.isSmallRoom)
                    pick("Jumps in Overdrive", [("Off", false), ("On", true)], $model.overdrive.allowsJump)
                    head("Hands-free")
                    pick("Menus by hand", [("Off", false), ("On", true)], $model.handsFree)
                    pick("Hold to choose", [("0.8 s", 0.8), ("1.1 s", 1.1), ("1.6 s", 1.6)], $model.dwellTime)
                    Text(model.handsFree ? "The camera stays on in the menus. Raise a hand to point, and rest it on a choice." : "Turning this on keeps the camera on in the menus.").font(s.text(0.021)).foregroundStyle(.white.opacity(0.85)).frame(maxWidth: s(0.52), alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    Text("In a game: hold your left arm out and down, like a clock hand at eight, to pause.").font(s.text(0.021)).foregroundStyle(.white.opacity(0.85)).frame(maxWidth: s(0.52), alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: s(0.022)) {
                    head("Picture")
                    pick("Darken the room", [("Off", 0.0), ("A little", 0.16), ("More", 0.4)], $model.look.dim)
                    pick("Blur the room", [("Off", 0.0), ("Soft", 0.35), ("Strong", 0.8)], $model.look.blur)
                    pick("Mirror", [("On", true), ("Off", false)], $model.look.isMirrored)
                    pick("Shape", [("Whole", ScreenMap.Fit.whole), ("Fill screen", .fill)], $model.look.fit)
                    let me = model.household.profile(0)
                    line("Obstacle look") {
                        ForEach(Profile.themes, id: \.id) { t in
                            let open = me.hasTheme(t.id)
                            StageButton(id: "theme.\(t.id)", action: { if let v = StageLook.Theme(rawValue: t.id) { model.look.theme = v } }) { ChipLabel(text: open ? t.id.capitalized : "Level \(t.level)", symbol: open ? nil : "lock.fill", s: s, isOn: model.look.theme.rawValue == t.id, isOver: $0) }.disabled(!open)
                        }
                    }
                    head("Tracking").padding(.top, s(0.01))
                    HStack(spacing: s(0.008)) {
                        StageButton(id: "diag", action: { model.openDiagnostics() }) { ChipLabel(text: "Diagnostics", s: s, isOver: $0) }
                        StageButton(id: "bench", action: { model.openBenchmark() }) { ChipLabel(text: "Benchmark", s: s, isOver: $0) }
                        StageButton(id: "delay", action: { model.openDelayTest() }) { ChipLabel(text: "TV delay", s: s, isOver: $0) }
                    }
                }
                VStack(alignment: .leading, spacing: s(0.022)) {
                    head("Effects")
                    pick("Glow", [("Low", 0.7), ("Normal", 1.0), ("High", 1.3)], $model.look.brightness)
                    pick("Hand trails", [("On", true), ("Off", false)], $model.look.showsTrails)
                    pick("Obstacles", [("In front of me", false), ("Behind me", true)], Binding(get: { model.look.hidesBehindPlayer ?? false }, set: { model.look.hidesBehindPlayer = $0 }))
                    pick("Flashes", [("Normal", false), ("Calm", true)], $model.look.isCalm)
                    line("Quality") {
                        Grid(alignment: .leading, horizontalSpacing: s(0.008), verticalSpacing: s(0.008)) {
                            GridRow { quality(.automatic); quality(.performance) }
                            GridRow { quality(.balanced); quality(.high) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }.padding(s(0.045)).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quality(_ q: StageQuality) -> some View { StageButton(id: "quality.\(q.rawValue)", action: { model.quality = q }) { ChipLabel(text: q.title, s: s, isOn: model.quality == q, isOver: $0) } }
    private func head(_ t: String) -> some View { Text(t).font(s.text(0.032, .bold)) }
    private func line(_ t: String, @ViewBuilder _ c: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: s(0.007)) { Text(t).font(s.text(0.021, .medium)).foregroundStyle(.white.opacity(0.9)); HStack(spacing: s(0.008)) { c() } }
    }
    private func pick<T: Equatable>(_ t: String, _ options: [(String, T)], _ value: Binding<T>) -> some View {
        line(t) { ForEach(options.indices, id: \.self) { i in StageButton(id: "\(t).\(i)", action: { value.wrappedValue = options[i].1 }) { ChipLabel(text: options[i].0, s: s, isOn: value.wrappedValue == options[i].1, isOver: $0) } } }
    }
}
