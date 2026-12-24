import Arena
import GameCore
import GameRender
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
    enum Screen { case home, playing, setup, progress, settings, diagnostics, benchmark, delayTest, controller }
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

    // The game, how it is played and how it looks
    var game = GameKind(rawValue: UserDefaults.standard.string(forKey: "game") ?? "") ?? .overdrive { didSet { save(game.rawValue, "game") } }
    var overdrive: OverdriveSettings = AppModel.read("overdrive") ?? OverdriveSettings() { didSet { write(overdrive, "overdrive") } }
    var look: StageLook = AppModel.read("look") ?? StageLook() { didSet { write(look, "look"); lumenPainter.look = look } }
    var quality = StageQuality(rawValue: UserDefaults.standard.string(forKey: "quality") ?? "") ?? .automatic { didSet { save(quality.rawValue, "quality") } }
    /// The iPhone lens to use. Remembered, and replaced only while it is missing.
    var lens = Lens(rawValue: UserDefaults.standard.string(forKey: "lens") ?? "") ?? .preferred { didSet { save(lens.rawValue, "lens") } }
    /// Menus can be used with a raised hand. Keeps the camera on in the menus, so it is off until asked for.
    var handsFree = UserDefaults.standard.bool(forKey: "handsFree") { didSet { save(handsFree, "handsFree"); refreshMenuCamera() } }
    var dwellTime = UserDefaults.standard.object(forKey: "dwell") == nil ? 1.1 : UserDefaults.standard.double(forKey: "dwell") { didSet { save(dwellTime, "dwell"); hands.dwell.duration = dwellTime } }
    private static func read<T: Decodable>(_ key: String) -> T? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    private func write<T: Encodable>(_ v: T, _ key: String) { if let d = try? JSONEncoder().encode(v) { save(d, key) } }

    /// How many people the chosen game and mode are for.
    var activePlayers: Int { screen != .controller && game == .overdrive ? overdrive.mode.players : playerCount }

    @ObservationIgnored let outline = PersonOutline()
    @ObservationIgnored var lastPicture: (image: CameraImage?, time: Double) = (nil, 0)
    @ObservationIgnored var run: OverdriveRun?
    @ObservationIgnored var log: OverdriveLog?
    @ObservationIgnored lazy var lumenPainter = LumenPainter(look: look)
    @ObservationIgnored private var smoother = SetupGuideSmoother()
    @ObservationIgnored private var guideSince = 0.0
    var guide: SetupGuide?
    /// The player chose to go ahead although the camera setup is not ideal.
    var skipsGuide = false
    let hands = HandControl()
    var household = Household.load(AppModel.playersFile) { didSet { if household != oldValue { try? household.save(AppModel.playersFile) } } }
    static var playersFile: URL {
        // Test copies of the app keep their own players.
        let name = Bundle.main.bundleIdentifier?.hasSuffix("test") == true || isDemo ? "players-demo.json" : "players.json"
        return URL.applicationSupportDirectory.appending(path: "Movement/\(name)")
    }
    var match: Match?
    var cards: [RoundSummary] = []
    var gains: [Profile.Gain] = []
    @ObservationIgnored private var lastEvent = -1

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
    var phase = Snapshot.Phase.waiting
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
    @ObservationIgnored let sound = Sound()
    @ObservationIgnored private(set) var movers: [Int: MoveDetector] = [:]
    @ObservationIgnored private(set) var song: LumenRun?
    @ObservationIgnored private var session: PlaySession?
    @ObservationIgnored private var reachBy: Double?
    @ObservationIgnored private var reached = Set<Int>()
    /// Fixed for the length of a song, so orbs never move once they are in the air.
    @ObservationIgnored private var songReach: [Int: Reach] = [:]
    let playtests = Playtests()
    @ObservationIgnored private(set) var songStart = 0.0
    @ObservationIgnored private(set) var pausedAt: Double?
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self.openRequestedScreen(); if self.handsFree, self.screen == .home { self.refreshMenuCamera() } } }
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
                    if self.mode == .phoneController { let q = self.remote.quality; link = String(format: " rtt %.2f lost %.3f", q.roundTrip ?? -1, q.lost) + " \(self.remote.state) video \(self.remote.video)" }
                    #else
                    link = " \(self.controller.state)"
                    #endif
                    let gpu = StageRenderer.shared.map { String(format: "graphics chip %.2f ms, outline %.1f ms, ", $0.gpuTime * 1000, self.outline.cost * 1000) } ?? ""
                    print("TIMING \(gpu)\(self.screen) \(self.phase) fps \(Int(self.frame?.report.framesPerSecond ?? 0)) |", stages.joined(separator: ", "), "|", hits, link)
                    fflush(stdout)
                }
            }
        }
        #if DEBUG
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
        #if DEBUG
        // `-overdriveMode versus` for checks.
        if let m = UserDefaults.standard.string(forKey: "overdriveMode").flatMap(OverdriveMode.init) { overdrive.mode = m }
        #endif
        switch UserDefaults.standard.string(forKey: "screen") {
        case "play": play()
        case "setup": openSetup()
        case "progress": screen = .progress
        case "settings": screen = .settings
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
        engine.setMaxPlayers(activePlayers)
        match = game == .overdrive && overdrive.mode == .versus ? Match() : nil
        calibrate()
        startCamera()
    }

    /// Only the camera and advice on where to stand.
    func openSetup() {
        enter(.setup)
        engine.setMaxPlayers(activePlayers)
        calibrate()
        startCamera()
    }

    func playAgain() {
        guard phase == .results else { return }
        if match?.champion != nil { match = Match() }
        startGame()
    }

    /// Hands in the menus need the camera, everything else there does not.
    private func refreshMenuCamera() {
        guard [.home, .progress, .settings].contains(screen) else { return }
        if handsFree { engine.setMaxPlayers(2); if !running { startCamera() } } else if running { stopCamera(); keepAwake(false) }
        hands.reset()
        #if os(macOS)
        if handsFree { display.show(self) } else { display.hide() }
        #endif
    }

    func show(_ s: Screen) { screen = s; hands.reset() }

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
        if !handsFree || mode == .phoneController && !hasRemoteCamera { stopCamera() }
        sound.stop()
        run = nil; log = nil; match = nil; cards = []; gains = []; guide = nil
        hands.reset()
        song = nil; session = nil; pausedAt = nil
        setPhase(.waiting)
        snapshot = Snapshot()
        if Self.usesTVApp { link.send(snapshot.encoded()) }
        if handsFree { refreshMenuCamera() } else { keepAwake(false) }
    }

    /// Degrees across the picture of whichever camera is in use.
    var fieldOfView: Double? {
        #if os(macOS)
        if mode == .phoneController { return remote.phone.fieldOfView }
        #endif
        return engine.camera.horizontalFieldOfView
    }

    var hasRemoteCamera: Bool {
        #if os(macOS)
        remote.isConnected
        #else
        false
        #endif
    }

    func calibrate() {
        engine.reset()
        movers = [:]; states = [:]; calibration = [:]; song = nil; session = nil; pausedAt = nil; reachBy = nil; reached = []; songReach = [:]
        run = nil; cards = []; gains = []; smoother = SetupGuideSmoother(); guide = nil; guideSince = hostTime(); skipsGuide = false
        hands.reset()
        sound.stop()
        setPhase(.calibrating)
    }

    func restart() {
        if game == .overdrive { startOverdrive() } else { pausedAt = nil; startGame() }
    }

    /// Only the shape of the picture, for placing words.
    var geometry: StageScene { StageScene(image: nil, aspect: frame?.aspect ?? 16.0 / 9, fieldOfView: fieldOfView, look: look, time: 0) }

    @ObservationIgnored private var lastDrawn = 0.0
    /// Times the first drawing of each camera picture.
    func stageDrawn() {
        guard let f = frame, f.time != lastDrawn else { return }
        lastDrawn = f.time
        drawn(capturedAt: f.time, readyAt: f.ingestedAt)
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
        if let run {
            if phase == .paused { run.resume(now: now); log?.note(.resume, now: now); setPhase(.playing); sound.startMusic(in: 3) } else if phase == .playing { run.pause(now: now); log?.note(.pause, now: now); setPhase(.paused); sound.stop() }
            return
        }
        if let p = pausedAt {
            song?.shift(by: now - p); songStart += now - p
            pausedAt = nil
            setPhase(.playing)
            sound.startMusic(in: songStart - now)
        } else if phase == .playing {
            pausedAt = now
            sound.stop()
            setPhase(.paused)
        }
    }

    func switchLens(_ l: Lens) { lens = l; cameraPosition = l == .front ? .front : .back; if running { calibrate(); startCamera() } }

    func switchCamera(_ p: CameraSource.Position) {
        cameraPosition = p
        if running { calibrate(); startCamera() }
    }

    func switchDetector(_ d: DetectorChoice) {
        do { engine.use(try d.make()); detectorChoice = d; save(d.rawValue, "detector") } catch { problem = "\(d.rawValue) could not be loaded: \(error)" }
    }

    /// Where each player stood during calibration. Everything drawn and everything judged is placed from here.
    var spaces: [Int: PlayerSpace] { movers.compactMapValues { m in m.baseline.map { PlayerSpace(home: $0.shoulder, torso: $0.torso) } } }

    private func startOverdrive() {
        engine.lockPlayers()
        let now = hostTime(), aspect = frame?.aspect ?? 16.0 / 9, spaces = spaces
        var settings = overdrive
        // Never ask for a step out of the picture or into the other player.
        var room = 1.2
        for (id, me) in spaces {
            var side = min(me.home.x, aspect - me.home.x)
            for (other, you) in spaces where other != id { side = min(side, abs(you.home.x - me.home.x) / 2) }
            room = min(room, side / me.torso - 0.75)
        }
        settings.room = max(0.45, room)
        let fixed = UserDefaults.standard.integer(forKey: "seed"), seed = fixed > 0 ? UInt64(fixed) : UInt64.random(in: 1...UInt64.max)
        run = OverdriveRun(settings: settings, seed: seed, spaces: spaces, now: now)
        log = OverdriveLog(settings: settings, seed: seed, spaces: spaces, start: now, camera: cameraSummary)
        dodgers = [Dodger(skill: Self.demoSkill, seed: seed), Dodger(skill: .init(reaction: 0.35, blunders: 0.12), seed: seed &+ 5)]
        lastEvent = -1; cards = []; gains = []; handsUpSince = nil
        setPhase(.playing)
        sound.startMusic(in: 3)
    }
    @ObservationIgnored private var dodgers: [Dodger] = []
    /// `-demoBlunders 0.3` makes the puppet clumsier.
    private static var demoSkill: Dodger.Skill { .init(blunders: UserDefaults.standard.object(forKey: "demoBlunders") == nil ? 0.05 : UserDefaults.standard.double(forKey: "demoBlunders")) }

    private func startGame() {
        if game == .overdrive { startOverdrive(); return }
        let seed = UInt32.random(in: 1...UInt32.max)
        // `-songLength 15` makes a short round for testing. A shorter chart is the start of the full one.
        let length = UserDefaults.standard.double(forKey: "songLength")
        let seconds = length > 8 ? length : 75
        songStart = hostTime() + 3
        engine.lockPlayers()
        // The same song for everyone, with the orbs at each player's own reach.
        let charts = movers.mapValues { Chart(seed: seed, difficulty: difficulty, length: seconds, reach: $0.reach) }
        songReach = movers.mapValues(\.reach)
        song = LumenRun(charts: charts, start: songStart, displayDelay: displayDelay, rules: rules)
        session = PlaySession(date: .now, seed: seed, difficulty: difficulty, length: seconds, displayDelay: displayDelay, rules: rules,
                              detector: Self.isDemo ? "Demo puppet" : detectorChoice.rawValue, camera: cameraSummary,
                              players: movers.compactMap { id, m in m.baseline.map { .init(id: id, baseline: $0, reach: m.reach) } }.sorted { $0.id < $1.id })
        snapshot.hitRadius = rules.radius; snapshot.early = rules.early; snapshot.late = rules.late
        playtests.latest = nil
        snapshot.seed = seed; snapshot.difficulty = difficulty
        handsUpSince = nil; cards = []; gains = []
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
        guard phase == .calibrating, screen == .playing || screen == .setup else { return nil }
        guard let guide else { return "Starting the camera" }
        if !guide.isReady, !skipsGuide { return guide.instruction }
        if screen == .setup { return SetupGuide.readyText }
        if calibration.count == activePlayers, calibration.values.allSatisfy({ $0 >= 1 }) { return "Now stretch both arms out to the sides" }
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
                #if os(iOS)
                try await engine.camera.start(lens: lens)
                #else
                try await engine.camera.start(cameraPosition, id: id)
                #endif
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

    @ObservationIgnored private let demoCamera = SyntheticCamera()
    @ObservationIgnored private let demoQueue = DispatchQueue(label: "movement.demo.picture", qos: .userInteractive)

    private func demoTick() {
        guard demo != nil else { return }
        let now = hostTime(), isGame = screen == .playing || screen == .controller || screen == .setup
        let count = isGame ? activePlayers : 1
        let bodies = (0..<count).map { i -> SyntheticBody in
            let home = count == 1 ? Vec(0.89, 0.33) : Vec(i == 0 ? 0.47 : 1.31, 0.33)
            if let run, phase == .playing || phase == .paused, dodgers.indices.contains(i) { return dodgers[i].body(run, player: i, now: now) }
            if let song, phase == .playing {
                // The second puppet is a little late, so the scores differ.
                return DemoPlayer(chart: song.charts[i] ?? song.charts.values.first!, home: home).body(at: now - songStart - displayDelay - (i == 1 ? 0.12 : 0))
            }
            if let remoteDemo, screen == .controller { return DemoPlayer(chart: remoteDemo.chart, home: home).body(at: now - remoteDemo.start - (i == 1 ? 0.12 : 0)) }
            var body = SyntheticBody(home: home, torso: 0.18)
            if calibration[i] == 1, screen == .playing, phase == .calibrating { body.hands = [.left: Vec(-3, 0), .right: Vec(3, 0)] }
            if calibration[i] == 1, screen == .diagnostics {
                body.hands = [.left: Vec(-1.05, 0.7 * sin(now * 4)), .right: Vec(1.05, 0.7 * cos(now * 4))]
                body.jump = max(0, sin(now * 1.3) - 0.8) * 2.2
                body.shift = 0.4 * sin(now * 0.7)
            }
            // In the menus it points around, resting now and then.
            if !isGame, handsFree { body.hands[.right] = Vec(0.6 + 0.65 * sin((now / 3).rounded(.down) * 2.1), 0.1 + 0.4 * cos((now / 3).rounded(.down) * 1.3)) }
            return body
        }
        let raws = bodies.map { $0.rawPose(noise: 0.012, using: &demoRandom) }
        // In the delay test the puppet "sees" the flashes 80 ms late, so the answer is known.
        let light = delayTest.isLit(at: now - 0.08) ? 0.6 : screen == .delayTest ? 0.1 : 0.5
        demoQueue.async { [demoCamera, engine] in
            let picture = demoCamera.picture(bodies.map { $0.joints() })
            if let picture { engine.onCameraFrame?(picture, now) }
            engine.ingest(raws, time: now, aspect: demoCamera.aspect, inference: 0, light: light, image: picture.map { CameraImage($0) })
        }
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
        if screen == .playing || screen == .setup, phase == .calibrating { lookAtSetup(f) }
        for p in f.players {
            // A standing pose taken in the wrong place would put the whole game in the wrong place.
            if screen == .playing, phase == .calibrating, guide?.isReady != true, !skipsGuide { movers[p.id] = nil; if calibration[p.id] != nil { calibration[p.id] = nil }; continue }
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
        point(f)
        publish(f)
        latency.add(.processing, hostTime() - f.ingestedAt, at: f.time)
    }

    /// Where to stand, and what is wrong with the picture.
    private func lookAtSetup(_ f: TrackingFrame) {
        let g = smoother.update(SetupGuide(poses: f.players, aspect: f.aspect, light: f.light > 0 ? f.light : nil, players: activePlayers, fieldOfView: fieldOfView), at: f.time)
        if g != guide { guide = g }
        // Furniture may hide the feet and a Mac's camera may not see that far down. After a while that is good enough,
        // as long as everybody is there and in the right place.
        let stuck = g.checks.contains { $0.state == .bad && [.players, .centred, .light].contains($0.kind) }
        if g.isReady || stuck || f.players.contains(where: { $0.position(.leftKnee) == nil && $0.position(.rightKnee) == nil }) { guideSince = f.time } else if screen == .playing, f.time - guideSince > 7 { skipsGuide = true }
    }

    /// Hands as a pointer in menus, and held poses as buttons in games.
    private func point(_ f: TrackingFrame) {
        let isMenu = handsFree && [.home, .progress, .settings].contains(screen) || screen == .playing && (phase == .paused || phase == .results)
        hands.update(f.players, time: f.time, points: isMenu)
        guard screen == .playing, let b = hands.pressed else { return }
        switch (b, phase) {
        case (.pause, .playing): togglePause()
        case (.again, .paused): togglePause()
        default: break
        }
    }

    private func advance(_ f: TrackingFrame) {
        if game == .overdrive, phase == .playing, let run {
            let now = hostTime()
            log?.add(f.players, now: now)
            run.update(f.players, now: now)
            for e in run.events where e.id > lastEvent { lastEvent = e.id; sound.play(e) }
            if run.isOver { finishOverdrive(run); resultsAt = f.time; sound.stop(); setPhase(.results) }
            return
        }
        switch phase {
        case .calibrating:
            guard movers.count == activePlayers, movers.values.allSatisfy({ $0.baseline != nil }) else { reachBy = nil; reached = []; return }
            // Then a moment with both arms out, to measure real reach. After six seconds the arm lengths seen so far do.
            for p in f.players where movers[p.id]?.measureReach(p) == true { reached.insert(p.id) }
            if let by = reachBy { if game != .lumen || reached.count == activePlayers || f.time > by { startGame() } } else { reachBy = f.time + 6 }
        case .playing:
            guard let song else { return }
            for (id, s) in states {
                let before = song.scores[id]?.total ?? 0
                song.update(player: id, state: s)
                if let score = song.scores[id], score.total > before, let last = score.recent.last { sound.play(last.result) }
            }
            session?.add(f.players, songTime: song.songTime(at: f.time), delay: hostTime() - f.time)
            if song.isOver(at: hostTime()) { saveSession(); resultsAt = f.time; sound.stop(); setPhase(.results) }
        case .results:
            // Both hands up for a second starts another round.
            guard f.time - resultsAt > 2, states.values.contains(where: \.handsUp) else { handsUpSince = nil; return }
            if let since = handsUpSince { if f.time - since > 1 { playAgain() } } else { handsUpSince = f.time }
        case .waiting, .paused: break
        }
    }

    /// `-demoLoop YES` starts over after every round, for long runs.
    private func loopDemo() {
        guard Self.isDemo, UserDefaults.standard.bool(forKey: "demoLoop") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { if self.phase == .results { self.overdrive.mode = [.classic, .timeAttack, .precision, .endless].randomElement()!; self.playAgain() } } }
    }

    private func finishOverdrive(_ run: OverdriveRun) {
        let ids = run.seats, mode = run.settings.mode
        if mode == .versus { match?.finish(winner: run.winner) }
        cards = ids.enumerated().map { seat, id in RoundSummary.overdrive(run, player: id, name: household.profile(seat).name) }
        gains = []; loopDemo()
        if mode != .tutorial {
            for (seat, id) in ids.enumerated() {
                let s = run.scores[id]!
                let g = household.add(RoundResult(game: .overdrive, mode: mode.rawValue, modeTitle: mode.title, date: .now, score: s.score, seconds: run.played, good: s.avoided, total: s.faced, perfect: s.perfects,
                                                  bestStreak: s.bestCombo, isWin: mode == .versus ? run.winner == id : nil), seat: seat)
                gains.append(g); cards[seat].isRecord = g.isRecord
            }
        }
        if let log { playtests.add(log) }
        log = nil
    }

    private func finishSong(_ song: LumenRun) {
        let ids = song.charts.keys.sorted { (spaces[$0]?.home.x ?? 0) < (spaces[$1]?.home.x ?? 0) }
        cards = []; gains = []; loopDemo()
        for (seat, id) in ids.enumerated() {
            guard let s = song.scores[id] else { continue }
            let hit = s.total - s.counts[0], report = HitReport(song.records(id), score: s.score)
            let g = household.add(RoundResult(game: .lumen, mode: "song.\(difficulty.rawValue)", modeTitle: difficulty.name, date: .now, score: s.score, seconds: song.charts[id]?.duration ?? 0, good: hit, total: s.total, perfect: s.counts[3], bestStreak: s.bestCombo), seat: seat)
            gains.append(g)
            cards.append(RoundSummary(title: household.profile(seat).name, headline: "Lumen Run, \(difficulty.name)", score: s.score, isRecord: g.isRecord, stars: s.stars,
                                      lines: [.init("Hit", "\(hit) of \(s.total)"), .init("Perfect", "\(s.counts[3])"), .init("Great", "\(s.counts[2])"), .init("Longest streak", "\(s.bestCombo)")],
                                      note: report.trackingLosses > 0 ? "\(report.trackingLosses) misses because the camera lost a hand" : report.reasons.first.map { "Most misses: \($0.0.text)" } ?? ""))
        }
    }

    private func saveSession() {
        guard let song, let session else { return }
        song.finish()
        finishSong(song)
        playtests.add(session, live: Dictionary(uniqueKeysWithValues: session.players.map { ($0.id, HitReport(song.records($0.id), score: song.scores[$0.id]?.score ?? 0)) }))
        self.session = nil
    }

    /// For the hit debug overlay.
    func hitDebug() -> [HitDebug] {
        guard let song, phase == .playing || phase == .paused else { return [] }
        let now = (pausedAt ?? hostTime()) - songStart - displayDelay
        return song.charts.keys.sorted().map { HitDebug(game: song, player: $0, now: now) }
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
            // Over the live picture everything belongs to the moment of that picture. Only the separate TV app looks ahead.
            let ahead = Self.usesTVApp ? now + displayDelay : f.time
            for j in Joint.allCases {
                // Drawn where the joint will be when the TV shows it. The engine caps how far it looks ahead.
                if let at = p.position(j, at: ahead) { s.joints[j.rawValue] = Vec((at.x - origin.x) / torso, (origin.y - at.y) / torso) }
            }
            s.reach = songReach[p.id] ?? movers[p.id]?.reach ?? .typical
            for side in Side.allCases {
                guard let wrist = p.position(side.wrist) else { continue }
                // The very fist the hit rules use, moved ahead like the rest of the body.
                if let hand = states[p.id]?.hands[side], base != nil, let next = p.position(side.wrist, at: ahead) {
                    s.fists[side.rawValue] = hand + Vec(next.x - wrist.x, wrist.y - next.y) / torso
                } else if let h = p.hand(side) { s.fists[side.rawValue] = Vec((h.x - origin.x) / torso, (origin.y - h.y) / torso) }
            }
            if let score = song?.scores[p.id] {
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
        HostNote(phase: phase.rawValue, isActive: running, players: screen == .playing || screen == .setup ? activePlayers : 2, side: cameraPosition.rawValue,
                 seed: snapshot.seed, level: Int(snapshot.difficulty.rawValue), song: (pausedAt ?? hostTime()) - songStart - displayDelay, lens: lens.rawValue)
    }

    /// For the screens attached to this phone.
    func current() -> (Snapshot, Double) { (snapshot, (pausedAt ?? hostTime()) - songStart) }
}
