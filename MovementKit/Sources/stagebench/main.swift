import AppKit
import Arena
import AVFoundation
import GameCore
import GameRender
import MotionCore
import simd
import SwiftUI

/// A puppet's whole game, drawn frame by frame through the real tracker, rules and renderer.
@MainActor final class Film {
    let run: OverdriveRun, camera = SyntheticCamera(width: 1280, height: 720), tracker = BodyTracker()
    var dodgers: [Dodger], rng = SeededRandom(5), now = 0.0, image: CVPixelBuffer?
    var look = StageLook(), debug = false
    let size: CGSize
    init(_ settings: OverdriveSettings, skill: [Dodger.Skill], seed: UInt64, size: CGSize) {
        self.size = size
        let spaces = settings.mode.players == 2 ? [0: PlayerSpace(home: Vec(0.47, 0.31), torso: 0.19), 1: PlayerSpace(home: Vec(1.31, 0.31), torso: 0.19)] : [0: PlayerSpace(home: Vec(0.89, 0.30), torso: 0.205)]
        run = OverdriveRun(settings: settings, seed: seed, spaces: spaces, now: 0)
        dodgers = [Dodger(skill: skill[0], seed: seed), Dodger(skill: skill.last!, seed: seed + 9)]
        tracker.config.maxPlayers = spaces.count
    }
    func step(_ dt: Double) {
        now += dt
        let bodies = run.spaces.keys.sorted().map { dodgers[$0].body(run, player: $0, now: now) }
        image = camera.picture(bodies.map { $0.joints() })
        run.update(tracker.update(bodies.map { $0.rawPose(noise: 0.008, using: &rng) }, time: now), now: now)
    }
    func scene(picture: Bool = true) -> StageScene {
        var s = StageScene(image: picture ? image : nil, aspect: camera.aspect, look: look, time: now)
        if picture { var p = OverdrivePainter(look: look); p.showsDebug = debug; p.paint(run, into: &s, now: now) }
        return s
    }
    func frame() -> CGImage? {
        guard let base = StageRenderer.shared?.image(scene(), width: Int(size.width), height: Int(size.height)) else { return nil }
        let view = ZStack {
            Image(decorative: base, scale: 1)
            if run.isOver {
                ResultsBoard(cards: run.spaces.keys.sorted().map { .overdrive(run, player: $0, name: run.spaces.count > 1 ? "Player \($0 + 1)" : "Nice run") }, banner: run.spaces.count > 1 ? run.winner.map { "Player \($0 + 1) wins" } ?? "" : "", footer: "Raise both hands to play again")
            } else { Canvas { [self] g, s in MainActor.assumeIsolated { OverdriveHUD.draw(g, s, run, scene(picture: false), now, names: ["Player 1", "Player 2"], debug: debug) } } }
        }.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: view); r.scale = 1
        return r.cgImage
    }
}

func save(_ i: CGImage?, _ path: String) {
    guard let i, let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) else { return print("no picture for \(path)") }
    try? d.write(to: URL(fileURLWithPath: path)); print("wrote \(path)")
}

@MainActor func pictures(_ folder: String) {
    // One picture of each kind of obstacle a moment before it arrives, then special moments.
    var left = Set(Pattern.allCases)
    for seed in 1...30 as ClosedRange<UInt64> where !left.isEmpty {
        var s = OverdriveSettings(mode: .timeAttack); s.allowsJump = true; s.difficulty = .hard
        let f = Film(s, skill: [.init()], seed: seed, size: CGSize(width: 1280, height: 720))
        while !f.run.isOver, f.now < 80, !left.isEmpty {
            f.step(1.0 / 30)
            let t = f.run.time(at: f.now)
            if let o = f.run.obstacles.first(where: { $0.arrival > t }), left.contains(o.pattern), o.arrival - t < 0.38, f.now > 4 { left.remove(o.pattern); save(f.frame(), "\(folder)/\(o.pattern.rawValue).png") }
        }
    }
    let f = Film(OverdriveSettings(), skill: [.init(blunders: 0.4)], seed: 3, size: CGSize(width: 1280, height: 720))
    var hits = 0
    while !f.run.isOver, f.now < 120 {
        f.step(1.0 / 30)
        if f.now > 1.5, f.now < 1.54 { save(f.frame(), "\(folder)/countdown.png") }
        let t = f.run.time(at: f.now)
        if let e = f.run.events.last, case .hit = e.kind, t - e.time > 0.12, t - e.time < 0.16 { hits += 1; f.debug = hits == 2; save(f.frame(), "\(folder)/hit\(hits).png"); f.debug = false }
    }
    save(f.frame(), "\(folder)/results.png")
    let v = Film(OverdriveSettings(mode: .versus, room: 1.0), skill: [.init(), .init(blunders: 0.3)], seed: 8, size: CGSize(width: 1280, height: 720))
    while !v.run.isOver, v.now < 120 { v.step(1.0 / 30); if v.now > 14.5, v.now < 14.54 { save(v.frame(), "\(folder)/versus.png") } }
    print("versus: \(v.run.scores.map { ($0.key, $0.value.hits, $0.value.faced) }), blunders \(v.dodgers.map(\.blundered.count)), \(v.run.state)")
    save(v.frame(), "\(folder)/versus-results.png")
}

/// Seconds per frame for the whole drawing at each size, with a camera-sized picture.
@MainActor func speed() {
    let f = Film(OverdriveSettings(mode: .timeAttack, difficulty: .hard), skill: [.init()], seed: 2, size: CGSize(width: 1920, height: 1080))
    guard let r = StageRenderer.shared else { return print("no graphics") }
    print("graphics: \(r.device.name)")
    for (w, h) in [(1280, 720), (1920, 1080), (3840, 2160)] { for q in [StageQuality.performance, .balanced, .high] {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false); d.usage = [.renderTarget]; d.storageMode = .private
        let t = r.device.makeTexture(descriptor: d)!
        var build: [Double] = [], cpu: [Double] = [], gpu: [Double] = []
        for _ in 0..<240 {
            f.step(1.0 / 60)
            let a = DispatchTime.now().uptimeNanoseconds, s = f.scene()
            build.append(Double(DispatchTime.now().uptimeNanoseconds - a) / 1e6)
            r.draw(s, to: t, quality: q, key: "speed", wait: true); gpu.append(r.gpuTime * 1000); cpu.append(r.cpuTime * 1000)
        }
        func pick(_ v: [Double], _ p: Double) -> Double { v.sorted()[Int(Double(v.count - 1) * p)] }
        print(String(format: "%dx%d %@: scene %.2f/%.2f ms, graphics chip %.2f/%.2f ms (middle/95%%)", w, h, q.rawValue, pick(build, 0.5), pick(build, 0.95), pick(gpu, 0.5), pick(gpu, 0.95)))
    } }
}

@MainActor func film(_ path: String, seconds: Double) async throws {
    let url = URL(fileURLWithPath: path); try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4), w = 1280, h = 720
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 7_000_000]])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
    writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
    let f = Film(OverdriveSettings(mode: .classic, difficulty: .hard), skill: [.init(blunders: 0.1)], seed: 21, size: CGSize(width: w, height: h))
    for n in 0..<Int(seconds * 30) {
        autoreleasepool {
            f.step(1.0 / 30)
            guard let i = f.frame(), let pool = adaptor.pixelBufferPool else { return }
            var b: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
            guard let b else { return }
            CVPixelBufferLockBaseAddress(b, [])
            CGContext(data: CVPixelBufferGetBaseAddress(b), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
                .draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            CVPixelBufferUnlockBaseAddress(b, [])
            while !input.isReadyForMoreMediaData { usleep(1000) }
            adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(n), timescale: 30))
        }
    }
    input.markAsFinished(); await writer.finishWriting(); print("wrote \(path)")
}

/// The pictures on the game cards: real scenes with the puppet on the right, where the menu leaves room.
@MainActor func covers(_ folder: String) {
    func write(_ s: StageScene, _ name: String) {
        guard let i = StageRenderer.shared?.image(s, width: 1920, height: 1080), let d = NSBitmapImageRep(cgImage: i).representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else { return }
        try? d.write(to: URL(fileURLWithPath: "\(folder)/cover-\(name).jpg")); print("wrote cover-\(name)")
    }
    let camera = SyntheticCamera(width: 1920, height: 1080), home = Vec(1.25, 0.40), space = PlayerSpace(home: home, torso: 0.27)
    var look = StageLook(); look.dim = 0.35; look.blur = 0.0
    let run = OverdriveRun(settings: OverdriveSettings(mode: .timeAttack, difficulty: .hard, room: 1.2), seed: 11, spaces: [0: space], now: 0)
    var dodger = Dodger(skill: .init(), seed: 1), rng = SeededRandom(3), now = 0.0, left = 6
    let tracker = BodyTracker()
    while now < 85, left > 0 {
        now += 1 / 30.0
        let body = dodger.body(run, player: 0, now: now)
        run.update(tracker.update([body.rawPose(noise: 0.004, using: &rng)], time: now), now: now)
        let t = run.time(at: now)
        if let o = run.obstacles.first(where: { $0.arrival > t }), [.opening, .duckBar, .diagonal, .rotating].contains(o.pattern), abs(o.arrival - t - 0.3) < 0.017 {
            var s = StageScene(image: camera.picture([body.joints()]), aspect: camera.aspect, look: look, time: now)
            OverdrivePainter(look: look).paint(run, into: &s, now: now); write(s, left == 6 ? "overdrive" : "overdrive-\(left)"); left -= 1
        }
    }
    let chart = Chart(seed: 9, difficulty: .hard), demo = DemoPlayer(chart: chart, home: home, torso: 0.27), painter = LumenPainter(look: look)
    var n = 0
    for f in 0..<(38 * 30) {
        let song = Double(f) / 30, b = demo.body(at: song)
        var snap = Snapshot(); snap.phase = .playing; snap.seed = 9; snap.difficulty = .hard; snap.songTime = song
        var p = Snapshot.Player(); p.id = 0; p.isVisible = true; for (s, v) in b.hands { p.fists[s.rawValue] = v }
        snap.players = [p]
        var s = StageScene(image: nil, aspect: camera.aspect, look: look, time: song)
        painter.paint(snap, song: song, spaces: [0: space], into: &s, clock: song)
        if f % 190 == 150 { s.image = camera.picture([b.joints()]); write(s, n == 0 ? "lumen" : "lumen-\(n)"); n += 1 }
    }
}

/// Plays a saved round again, every hit with its reason, and the same movements under stricter and kinder collision rules.
func replay(_ path: String) throws {
    let log = try JSONDecoder().decode(OverdriveLog.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    var top = -1
    print("\(log.date), \(log.settings.mode.title), \(log.settings.difficulty.name), \(log.camera)")
    let run = log.replay { r in
        for e in r.events where e.id > top {
            top = e.id
            if case let .hit(part, at, _) = e.kind { print(String(format: "%6.1f s  player %d hit on the %@ by %@, at %.2f %.2f", e.time, e.player + 1, "\(part)", r.obstacles.first { $0.id == e.obstacle }.map { "\($0.pattern)" } ?? "?", at.x, at.y)) }
        }
    }
    func line(_ name: String, _ r: OverdriveRun) { print(name, r.scores.sorted { $0.key < $1.key }.map { "player \($0.key + 1): \($0.value.score) points, \($0.value.avoided) avoided, \($0.value.hits) hits, \($0.value.unseen) not seen" }.joined(separator: "; ")) }
    line("as played:", run)
    for f in [0.0, 0.1] { var rules = log.settings.rules; rules.forgiveness = f; line("forgiveness \(f):", log.replay(rules)) }
}

let args = CommandLine.arguments
switch args.dropFirst().first {
case "pictures" where args.count > 2: await pictures(args[2])
case "covers" where args.count > 2: await covers(args[2])
case "replay" where args.count > 2: try replay(args[2])
case "speed": await speed()
case "film" where args.count > 2: try await film(args[2], seconds: args.count > 3 ? Double(args[3]) ?? 40 : 40)
default: print("stagebench pictures <folder> | covers <folder> | replay <round.json> | speed | film <file.mp4> [seconds]")
}
