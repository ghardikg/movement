import GameCore
import MediaPipeBackend
import MotionCapture
import MotionCore
import AVFoundation
import Observation
import PoseLink
import SwiftUI

/// Connects the independent parts: tracking in, game rules in the middle, snapshots out to the screens.
@MainActor @Observable
final class AppModel {
    enum Screen { case home, playing, diagnostics, benchmark, delayTest, controller }
    enum DetectorChoice: String, CaseIterable, Identifiable {
        case vision = "Apple Vision", mediaPipeLite = "MediaPipe Lite", mediaPipeFull = "MediaPipe Full"
        var id: String { rawValue }
        func make() throws -> BodyDetecting {
            switch self {
            case .vision: VisionBodyDetector()
            case .mediaPipeLite: try MediaPipeBodyDetector(.lite)
            case .mediaPipeFull: try MediaPipeBodyDetector(.full)
            }
        }
    }

    var screen = Screen.home
    var problem: String?

    // Choices, all remembered
    var mode = PlayMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "").flatMap { PlayMode.available.contains($0) ? $0 : nil } ?? PlayMode.available[0] {
        didSet { save(mode.rawValue, "mode"); if mode != oldValue { prepareMode() } }
    }
    var playerCount = UserDefaults.standard.integer(forKey: "players") == 2 ? 2 : 1 { didSet { save(playerCount, "players") } }
    var difficulty = Difficulty(rawValue: UInt8(clamping: UserDefaults.standard.object(forKey: "level") as? Int ?? Int(Difficulty.normal.rawValue))) ?? .normal {
        didSet { save(Int(difficulty.rawValue), "level") }
    }
    var cameraPosition = CameraSource.Position(rawValue: UserDefaults.standard.string(forKey: "cameraSide") ?? "") ?? .front {
        didSet { save(cameraPosition.rawValue, "cameraSide") }
    }
    /// How late the TV shows a frame, in seconds, for each way of playing. Missing means nobody has measured or set it.
    private(set) var delays = UserDefaults.standard.dictionary(forKey: "delays") as? [String: Double] ?? [:] { didSet { save(delays, "delays") } }
    private(set) var measuredDelays = Set(UserDefaults.standard.stringArray(forKey: "measuredDelays") ?? []) { didSet { save(Array(measuredDelays), "measuredDelays") } }
    var displayDelay: Double { delays[mode.rawValue] ?? 0 }
    var isDelayKnown: Bool { delays[mode.rawValue] != nil }
    var isDelayMeasured: Bool { measuredDelays.contains(mode.rawValue) }
    func setDelay(_ d: Double?, measured: Bool) {
        delays[mode.rawValue] = d
        if measured, d != nil { measuredDelays.insert(mode.rawValue) } else { measuredDelays.remove(mode.rawValue) }
    }
    private func save(_ v: Any, _ key: String) { UserDefaults.standard.set(v, forKey: key) }

    /// Hit rules the player can tune, and the overlay that shows them at work.
    var hitScale = UserDefaults.standard.object(forKey: "hitScale") == nil ? 1.3 : UserDefaults.standard.double(forKey: "hitScale") { didSet { save(hitScale, "hitScale") } }
    var timingSlack = UserDefaults.standard.double(forKey: "timingSlack") { didSet { save(timingSlack, "timingSlack") } }
    var showsHits = UserDefaults.standard.bool(forKey: "showHits") { didSet { save(showsHits, "showHits") } }
    var rules: HitRules {
        hitScale == 1.3 && timingSlack == 0 ? .standard
            : HitRules.standard.with(name: "Your settings") { $0.radius = 0.42 * hitScale; $0.early += timingSlack; $0.late += timingSlack }
    }

    #if os(macOS)
    let display = GameDisplay()
    @ObservationIgnored private(set) lazy var remote = RemoteCamera(self)
    private(set) var cameras = CameraSource.cameras()
    var cameraID = UserDefaults.standard.string(forKey: "cameraID") { didSet { save(cameraID as Any, "cameraID") } }
    #else
    @ObservationIgnored private(set) lazy var controller = PhoneController(self)
    #endif
    let benchmark = BenchmarkRun()
    let delayTest = DelayTest()
    @ObservationIgnored let latency = LatencyTracker()

    // What the screens draw
    private(set) var frame: TrackingFrame?
    /// The same frames a few times a second, for the numbers on the diagnostics screen. Redrawing a whole panel 60
    /// times a second would slow down the very thing it measures.
    private(set) var panelFrame: TrackingFrame?
    private(set) var states: [Int: BodyState] = [:]
    private(set) var panelStates: [Int: BodyState] = [:]
    private(set) var calibration: [Int: Double] = [:]
    @ObservationIgnored private(set) var snapshot = Snapshot()
    private(set) var phase = Snapshot.Phase.waiting
    private(set) var directTVs = 0
    var hasScreenAttached = false
    /// The game has a screen of its own, so this one can show the camera and the controls.
    var hasExternalDisplay: Bool {
        #if os(macOS)
        display.isShowing
        #else
        hasScreenAttached
        #endif
    }
    private(set) var detectorChoice = DetectorChoice(rawValue: UserDefaults.standard.string(forKey: "detector") ?? "") ?? .vision
    private(set) var cameraSummary = ""

    let engine = TrackingEngine()
    @ObservationIgnored private let link = LinkSender()
    @ObservationIgnored private let sound = Sound()
    @ObservationIgnored private var movers: [Int: MoveDetector] = [:]
    @ObservationIgnored private var game: LumenRun?
    @ObservationIgnored private var session: PlaySession?
    @ObservationIgnored private var reachBy: Double?
    @ObservationIgnored private var reached = Set<Int>()
    /// Fixed for the length of a song, so orbs never move once they are in the air.
    @ObservationIgnored private var songReach: [Int: Reach] = [:]
    let playtests = Playtests()
    @ObservationIgnored private var songStart = 0.0
    @ObservationIgnored private var pausedAt: Double?
    @ObservationIgnored private var resultsAt = 0.0
    @ObservationIgnored private var handsUpSince: Double?
    @ObservationIgnored private(set) var running = false
    @ObservationIgnored private var demo: DispatchSourceTimer?
    @ObservationIgnored private var demoRandom = SeededRandom(11)
    /// Gets every frame on the camera queue, before the main thread, for sending to the Mac.
    final class Relay: @unchecked Sendable {
        private let lock = NSLock(); private var action: (@Sendable (TrackingFrame) -> Void)?
        func set(_ a: (@Sendable (TrackingFrame) -> Void)?) { lock.withLock { action = a } }
        func pass(_ f: TrackingFrame) { lock.withLock { action }?(f) }
    }
    @ObservationIgnored let relay = Relay()
    /// The link to the Apple TV app. Kept working, but off unless started with `-appleTVLink YES`.
    static let usesTVApp = UserDefaults.standard.bool(forKey: "appleTVLink")

    /// A scripted puppet stands in when there is no camera, and every screen says so.
    static let isDemo: Bool = {
        #if targetEnvironment(simulator)
        true
        #else
        UserDefaults.standard.bool(forKey: "demo") // `-demo YES` tests the app without touching the camera.
        #endif
    }()

    init() {
        if detectorChoice != .vision { switchDetector(detectorChoice) }
        engine.onFrame = { [weak self, relay] f in
            relay.pass(f)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(f) } }
        }
        link.onPeers = { [weak self] n in self?.directTVs = n }
        if Self.usesTVApp { do { try link.start(name: "Movement") } catch { problem = "The direct TV connection could not start: \(error.localizedDescription)" } }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.idleBeat() }
        }
        // Lets a test open a screen directly: `-screen play`, `-screen diagnostics`, `-players 2`.
        prepareMode()
        #if os(macOS)
        watchCameras()
        #endif
        // A moment later, once the window exists.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self.openRequestedScreen() } }
        #if DEBUG
        // `-logTiming YES` prints every delay stage, the score and the phase every 2 seconds.
        if UserDefaults.standard.bool(forKey: "logTiming") {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let now = hostTime()
                    let stages = LatencyStage.allCases.compactMap { s in self.latency.timing(s, at: now).map { String(format: "%@ %.2f/%.2f", s.name, $0.median, $0.worst) } }
                    let hits = self.snapshot.players.map { "\($0.score) points, combo \($0.combo), best \($0.bestCombo), \($0.stars) stars" }
                    var link = ""
                    #if os(macOS)
                    if self.mode == .phoneController { let q = self.remote.quality; link = String(format: " rtt %.2f lost %.3f", q.roundTrip ?? -1, q.lost) + " \(self.remote.state)" }
                    #else
                    link = " \(self.controller.state)"
                    #endif
                    print("TIMING \(self.screen) \(self.phase) fps \(Int(self.frame?.report.framesPerSecond ?? 0)) |", stages.joined(separator: ", "), "|", hits, link)
                    fflush(stdout)
                }
            }
        }
        #if os(macOS)
        // `-shots <folder>` saves this window as a picture every 4 seconds, for checking layout.
        if let folder = UserDefaults.standard.string(forKey: "shots") {
            var n = 0
            Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
                MainActor.assumeIsolated {
                    n += 1
                    for w in NSApp.windows where w.isVisible && w.frame.width > 400 {
                        guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                        v.cacheDisplay(in: v.bounds, to: rep)
                        let name = w.title == "TV" ? "tv" : "mac"
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)\(n).png"))
                    }
                }
            }
        }
        #endif
        // `-compareClip <path>` runs every detector over a video file and prints the results.
        if let path = UserDefaults.standard.string(forKey: "compareClip") {
            Task.detached {
                for choice in DetectorChoice.allCases {
                    do {
                        let r = try await DetectorComparison.run(clip: URL(fileURLWithPath: path), detectors: [choice.make()])
                        print("COMPARE", r)
                        let b = try await DetectorComparison.benchmark(clips: [(.punches, URL(fileURLWithPath: path))], detectors: [choice.make()])
                        print("BENCH", b.summaries, b.traces.first?.benchmarkFrames.count ?? 0, "frames")
                    } catch { print("COMPARE", choice.rawValue, "failed:", error) }
                }
                fflush(stdout)
            }
        }
        #endif
    }

    private func openRequestedScreen() {
        switch UserDefaults.standard.string(forKey: "screen") {
        case "play": play()
        case "diagnostics": openDiagnostics()
        case "benchmark":
            openBenchmark()
            if UserDefaults.standard.bool(forKey: "autoStart"), Self.isDemo { benchmark.start(self) }
        case "delay":
            openDelayTest()
            if UserDefaults.standard.bool(forKey: "autoStart") { delayTest.start() }
        #if os(iOS)
        case "controller": openController()
        #endif
        default: break
        }
    }

    // MARK: Actions

    /// Gets the chosen way of playing ready while still on the first screen.
    private func prepareMode() {
        #if os(macOS)
        if mode == .phoneController { remote.start() } else { remote.stop() }
        #endif
    }

    private func enter(_ s: Screen) {
        screen = s
        latency.reset()
        #if os(macOS)
        display.show(self)
        #endif
    }

    func openBenchmark() { enter(.benchmark); benchmark.reset() }

    func openDelayTest() {
        enter(.delayTest)
        delayTest.reset()
        engine.setMaxPlayers(1)
        startCamera()
    }

    #if os(iOS)
    func openController() { enter(.controller); controller.start() }
    #endif

    func play() {
        enter(.playing)
        engine.setMaxPlayers(playerCount)
        calibrate()
        startCamera()
    }

    func openDiagnostics() {
        enter(.diagnostics)
        engine.setMaxPlayers(2)
        calibrate()
        startCamera()
    }

    func goHome() {
        benchmark.cancel(self); delayTest.reset()
        #if os(iOS)
        if screen == .controller { controller.stop() }
        #else
        display.hide()
        #endif
        screen = .home
        stopCamera()
        sound.stop()
        game = nil; session = nil; pausedAt = nil
        setPhase(.waiting)
        snapshot = Snapshot()
        if Self.usesTVApp { link.send(snapshot.encoded()) }
        keepAwake(false)
    }

    func calibrate() {
        engine.reset()
        movers = [:]; states = [:]; calibration = [:]; game = nil; session = nil; pausedAt = nil; reachBy = nil; reached = []; songReach = [:]
        sound.stop()
        setPhase(.calibrating)
    }

    func pauseIfPlaying() { if phase == .playing { togglePause() } }

    /// Called once a picture made from this frame has been drawn.
    func drawn(capturedAt: Double, readyAt: Double) {
        let now = hostTime()
        latency.add(.rendering, now - readyAt, at: now)
        latency.add(.total, now - capturedAt, at: now)
    }

    @ObservationIgnored private var lastPreview = 0.0
    func drawnPreview(_ f: TrackingFrame) {
        guard f.time != lastPreview else { return }
        lastPreview = f.time
        drawn(capturedAt: f.time, readyAt: snapshot.sentAt)
    }

    func togglePause() {
        let now = hostTime()
        if let p = pausedAt {
            game?.shift(by: now - p); songStart += now - p
            pausedAt = nil
            setPhase(.playing)
            sound.startMusic(in: songStart - now)
        } else if phase == .playing {
            pausedAt = now
            sound.stop()
            setPhase(.paused)
        }
    }

    func switchCamera(_ p: CameraSource.Position) {
        cameraPosition = p
        if running { calibrate(); startCamera() }
    }

    func switchDetector(_ d: DetectorChoice) {
        do { engine.use(try d.make()); detectorChoice = d; save(d.rawValue, "detector") } catch { problem = "\(d.rawValue) could not be loaded: \(error)" }
    }

    private func startGame() {
        let seed = UInt32.random(in: 1...UInt32.max)
        // `-songLength 15` makes a short round for testing. A shorter chart is the start of the full one.
        let length = UserDefaults.standard.double(forKey: "songLength")
        let seconds = length > 8 ? length : 75
        songStart = hostTime() + 3
        engine.lockPlayers()
        // The same song for everyone, with the orbs at each player's own reach.
        let charts = movers.mapValues { Chart(seed: seed, difficulty: difficulty, length: seconds, reach: $0.reach) }
        songReach = movers.mapValues(\.reach)
        game = LumenRun(charts: charts, start: songStart, displayDelay: displayDelay, rules: rules)
        session = PlaySession(date: .now, seed: seed, difficulty: difficulty, length: seconds, displayDelay: displayDelay, rules: rules,
                              detector: Self.isDemo ? "Demo puppet" : detectorChoice.rawValue, camera: cameraSummary,
                              players: movers.compactMap { id, m in m.baseline.map { .init(id: id, baseline: $0, reach: m.reach) } }.sorted { $0.id < $1.id })
        snapshot.hitRadius = rules.radius; snapshot.early = rules.early; snapshot.late = rules.late
        playtests.latest = nil
        snapshot.seed = seed; snapshot.difficulty = difficulty
        handsUpSince = nil
        setPhase(.playing)
        sound.startMusic(in: 3)
    }

    private func setPhase(_ p: Snapshot.Phase) { phase = p; snapshot.phase = p }

    // MARK: Camera

    private static var cameraSettingHint: String {
        #if os(macOS)
        "Turn it on in System Settings, under Privacy & Security, Camera."
        #else
        "Turn it on in Settings, under Apps, Movement."
        #endif
    }

    #if os(macOS)
    @ObservationIgnored private var awake: NSObjectProtocol?
    #endif

    private func keepAwake(_ on: Bool) {
        #if os(macOS)
        if let a = awake { ProcessInfo.processInfo.endActivity(a); awake = nil }
        if on { awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled, .latencyCritical], reason: "Playing") }
        #else
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }

    /// What the player should do before calibration can finish. Nil once everyone is set.
    var guidance: String? {
        #if os(macOS)
        if mode == .phoneController, !remote.isConnected { return phase == .calibrating ? "Waiting for your iPhone" : "Lost the iPhone. It reconnects by itself, then press Resume." }
        #endif
        guard phase == .calibrating else { return nil }
        guard let f = frame else { return "Starting the camera" }
        let seen = f.players.filter(\.isVisible)
        if seen.isEmpty { return "Step into view, about 2 to 3 metres back" }
        for p in seen {
            let who = playerCount > 1 ? "Player \(p.id + 1): " : ""
            if p.position(.leftKnee) == nil && p.position(.rightKnee) == nil { return who + "Step back until your knees are in view" }
            if let x = p.position(.neck)?.x, x < 1.2 * p.torso || x > f.aspect - 1.2 * p.torso { return who + "Move toward the middle" }
            if let y = p.position(.nose)?.y, y < 0.9 * p.torso { return who + "Step back a little, so raised hands stay in view" }
        }
        if screen == .playing, seen.count < playerCount { return "Waiting for player 2" }
        if calibration.values.allSatisfy({ $0 >= 1 }) { return screen == .playing ? "Now stretch both arms out to the sides" : nil }
        return "Good. Now stand still"
    }

    func startCamera() {
        running = true
        keepAwake(true)
        #if os(macOS)
        // Bodies arrive from the phone instead.
        if mode == .phoneController { cameraSummary = "iPhone over Wi-Fi"; return }
        let id = cameraID
        #else
        let id: String? = nil
        #endif
        if Self.isDemo { startDemo(); return }
        Task {
            do {
                try await engine.camera.start(cameraPosition, id: id)
                cameraSummary = engine.camera.summary
            } catch CameraSource.Failure.noPermission {
                problem = "Movement needs the camera to see you move. \(Self.cameraSettingHint)"
            } catch { problem = "The camera could not start: \(error.localizedDescription)" }
        }
    }

    func stopCamera() {
        running = false
        demo?.cancel(); demo = nil
        engine.camera.stop()
        frame = nil; panelFrame = nil
    }

    private func startDemo() {
        cameraSummary = "Demo puppet, no camera"
        demo?.cancel()
        // Its own queue, like a camera. A main run loop timer falls far behind once two windows are drawing.
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "movement.demo", qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        t.setEventHandler { @Sendable [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.demoTick() } } }
        t.resume()
        demo = t
    }

    /// The song the Mac is playing, so a puppet on the phone side can play along in tests.
    @ObservationIgnored var remoteDemo: (seed: UInt32, chart: Chart, start: Double)?

    private func demoTick() {
        guard demo != nil else { return }
        let now = hostTime()
        let raws = (0..<(screen == .playing || screen == .controller ? playerCount : 1)).map { i in
            let home = playerCount == 1 || (screen != .playing && screen != .controller) ? Vec(0.89, 0.36) : Vec(i == 0 ? 0.5 : 1.28, 0.36)
            var body: SyntheticBody
            if let game, phase == .playing {
                // The second puppet is a little late, so the scores differ.
                body = DemoPlayer(chart: game.charts[i] ?? game.charts.values.first!, home: home).body(at: now - songStart - displayDelay - (i == 1 ? 0.12 : 0))
            } else if let remoteDemo, screen == .controller {
                body = DemoPlayer(chart: remoteDemo.chart, home: home).body(at: now - remoteDemo.start - (i == 1 ? 0.12 : 0))
            } else {
                body = SyntheticBody(home: home, torso: 0.18)
                if calibration[i] == 1, screen == .playing, phase == .calibrating { body.hands = [.left: Vec(-3, 0), .right: Vec(3, 0)] }
                if calibration[i] == 1, screen == .diagnostics {
                    body.hands = [.left: Vec(-1.05, 0.7 * sin(now * 4)), .right: Vec(1.05, 0.7 * cos(now * 4))]
                    body.jump = max(0, sin(now * 1.3) - 0.8) * 2.2
                    body.shift = 0.4 * sin(now * 0.7)
                }
            }
            return body.rawPose(noise: 0.02, using: &demoRandom)
        }
        // In the delay test the puppet "sees" the flashes 80 ms late, so the answer is known.
        let light = delayTest.isLit(at: now - 0.08) ? 0.6 : 0.1
        engine.ingest(raws, time: now, aspect: 16.0 / 9, inference: 0, light: light)
    }

    // MARK: Per frame

    private func receive(_ f: TrackingFrame) {
        guard running else { return }
        frame = f
        if screen == .diagnostics, f.time - (panelFrame?.time ?? 0) > 0.2 || f.time < (panelFrame?.time ?? 0) { panelFrame = f; panelStates = states }
        delayTest.see(f)
        if screen == .controller { return }
        latency.add(.camera, f.cameraDelay, at: f.time)
        latency.add(.inference, f.inference, at: f.time)
        for p in f.players {
            let mover = movers[p.id] ?? MoveDetector()
            movers[p.id] = mover
            if mover.baseline == nil {
                let c = mover.calibrate(p)
                if calibration[p.id] != c { calibration[p.id] = c }
            } else { states[p.id] = mover.update(p) }
        }
        for id in movers.keys where !f.players.contains(where: { $0.id == id }) {
            movers[id] = nil; states[id] = nil; calibration[id] = nil
        }
        if screen == .playing { advance(f) }
        publish(f)
        latency.add(.processing, hostTime() - f.ingestedAt, at: f.time)
    }

    private func advance(_ f: TrackingFrame) {
        switch phase {
        case .calibrating:
            guard movers.count == playerCount, movers.values.allSatisfy({ $0.baseline != nil }) else { reachBy = nil; reached = []; return }
            // Then a moment with both arms out, to measure real reach. After six seconds the arm lengths seen so far do.
            for p in f.players where movers[p.id]?.measureReach(p) == true { reached.insert(p.id) }
            if let by = reachBy { if reached.count == playerCount || f.time > by { startGame() } } else { reachBy = f.time + 6 }
        case .playing:
            guard let game else { return }
            for (id, s) in states {
                let before = game.scores[id]?.total ?? 0
                game.update(player: id, state: s)
                if let score = game.scores[id], score.total > before, let last = score.recent.last { sound.play(last.result) }
            }
            session?.add(f.players, songTime: game.songTime(at: f.time), delay: hostTime() - f.time)
            if game.isOver(at: hostTime()) { saveSession(); resultsAt = f.time; sound.stop(); setPhase(.results) }
        case .results:
            // Both hands up for a second starts another round.
            guard f.time - resultsAt > 2, states.values.contains(where: \.handsUp) else { handsUpSince = nil; return }
            if let since = handsUpSince { if f.time - since > 1 { startGame() } } else { handsUpSince = f.time }
        case .waiting, .paused: break
        }
    }

    private func saveSession() {
        guard let game, let session else { return }
        game.finish()
        playtests.add(session, live: Dictionary(uniqueKeysWithValues: session.players.map { ($0.id, HitReport(game.records($0.id), score: game.scores[$0.id]?.score ?? 0)) }))
        self.session = nil
    }

    /// For the hit debug overlay.
    func hitDebug() -> [HitDebug] {
        guard let game, phase == .playing || phase == .paused else { return [] }
        let now = (pausedAt ?? hostTime()) - songStart - displayDelay
        return game.charts.keys.sorted().map { HitDebug(game: game, player: $0, now: now) }
    }

    private func publish(_ f: TrackingFrame) {
        let now = hostTime()
        snapshot.sentAt = now
        snapshot.capturedAt = f.time
        snapshot.songTime = (pausedAt ?? now) - songStart
        snapshot.players = f.players.map { p in
            var s = Snapshot.Player()
            s.id = UInt8(p.id); s.isVisible = p.isVisible; s.ready = calibration[p.id] ?? 0
            // Before calibration there is no standing pose yet, so centre on the shoulders as they are.
            let base = movers[p.id]?.baseline
            let origin = base?.shoulder ?? p.position(.neck) ?? .zero, torso = base?.torso ?? p.torso
            for j in Joint.allCases {
                // Drawn where the joint will be when the TV shows it. The engine caps how far it looks ahead.
                if let at = p.position(j, at: now + displayDelay) { s.joints[j.rawValue] = Vec((at.x - origin.x) / torso, (origin.y - at.y) / torso) }
            }
            s.reach = songReach[p.id] ?? movers[p.id]?.reach ?? .typical
            for side in Side.allCases {
                guard let wrist = p.position(side.wrist) else { continue }
                // The very fist the hit rules use, moved ahead like the rest of the body.
                if let hand = states[p.id]?.hands[side], base != nil, let ahead = p.position(side.wrist, at: now + displayDelay) {
                    s.fists[side.rawValue] = hand + Vec(ahead.x - wrist.x, wrist.y - ahead.y) / torso
                } else if let h = p.hand(side) { s.fists[side.rawValue] = Vec((h.x - origin.x) / torso, (origin.y - h.y) / torso) }
            }
            if let score = game?.scores[p.id] {
                s.score = score.score; s.combo = score.combo; s.bestCombo = score.bestCombo; s.stars = score.stars; s.recent = score.recent
            }
            return s
        }
        if Self.usesTVApp { link.send(snapshot.encoded()) }
    }

    /// Keeps a connected TV from thinking the phone is gone while nothing is happening.
    private func idleBeat() {
        guard Self.usesTVApp, !running else { return }
        snapshot.sentAt = hostTime()
        link.send(snapshot.encoded())
    }

    #if os(macOS)
    /// Cameras come and go, above all an iPhone that macOS uses as one.
    private func watchCameras() {
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let gone = name == AVCaptureDevice.wasDisconnectedNotification ? (note.object as? AVCaptureDevice)?.uniqueID : nil
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.cameras = CameraSource.cameras()
                    if let gone, self.running, self.mode == .macStandalone, gone == self.engine.camera.currentID {
                        self.pauseIfPlaying()
                        self.problem = "The camera was disconnected. Reconnect it, or leave the game and pick another one."
                    }
                }
            }
        }
    }
    #endif

    /// What the Mac tells the phone.
    var hostNote: HostNote {
        HostNote(phase: phase.rawValue, isActive: running, players: screen == .playing ? playerCount : 2, side: cameraPosition.rawValue,
                 seed: snapshot.seed, level: Int(snapshot.difficulty.rawValue), song: (pausedAt ?? hostTime()) - songStart - displayDelay)
    }

    /// For the screens attached to this phone.
    func current() -> (Snapshot, Double) { (snapshot, (pausedAt ?? hostTime()) - songStart) }
}
