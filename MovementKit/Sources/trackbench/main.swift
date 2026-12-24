// Runs the real detector and tracker on rendered figures whose joints are known exactly.
// Rendered figures are not real people: use the numbers to compare options, not to predict accuracy in a living room.
//
//   trackbench render <scenario|all> <dir>   write frames and true joint positions
//   trackbench vision <dir>                  run Apple Vision, write vision.json and its timing
//   trackbench tune                          compare smoothing settings on scripted punches with detector-like noise
//   trackbench movie <dir>                   turn the frames into a video, for testing the app's comparison
//   trackbench score <dir> <name>            run the tracker over <name>.json and print the errors
import CoreGraphics
import CoreImage
import Foundation
import GameCore
import MotionCapture
import MotionCore
import simd

let width = 1280, height = 720, fps = 60.0
let aspect = Double(width) / Double(height)
let ci = CIContext()

func makeBuffer(_ image: CGImage) -> CVPixelBuffer {
    var b: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
    ci.render(CIImage(cgImage: image), to: b!)
    return b!
}

/// Draws bodies. Several sub-frames blended together give real motion blur.
func render(_ subframes: [[(SyntheticBody, CGColor)]]) -> CGImage {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let skin = CGColor(red: 0.87, green: 0.67, blue: 0.55, alpha: 1)
    let trousers = CGColor(red: 0.15, green: 0.2, blue: 0.4, alpha: 1)
    for (n, bodies) in subframes.enumerated() {
        c.saveGState()
        c.setAlpha(1 / CGFloat(n + 1))
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.setFillColor(CGColor(red: 0.78, green: 0.76, blue: 0.72, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        c.setFillColor(CGColor(red: 0.5, green: 0.38, blue: 0.28, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: width, height: 150))
        // Room clutter, so the figure is not on a blank wall.
        c.setFillColor(CGColor(red: 0.42, green: 0.45, blue: 0.5, alpha: 1)); c.fill(CGRect(x: 40, y: 120, width: 300, height: 170))
        c.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.42, alpha: 1)); c.fill(CGRect(x: 960, y: 430, width: 190, height: 130))
        c.setFillColor(CGColor(red: 0.32, green: 0.22, blue: 0.16, alpha: 1)); c.fill(CGRect(x: 1120, y: 110, width: 90, height: 260))
        for (body, shirt) in bodies {
            let j = body.joints()
            let u = body.torso * Double(height)
            // Mirror space back to an unmirrored camera image.
            func pt(_ v: Vec) -> CGPoint { CGPoint(x: (aspect - v.x) * Double(height), y: (1 - v.y) * Double(height)) }
            func p(_ k: Joint) -> CGPoint { pt(j[k]!) }
            func limb(_ a: CGPoint, _ b: CGPoint, _ w: Double, _ col: CGColor) {
                c.setStrokeColor(col); c.setLineWidth(w * u); c.setLineCap(.round)
                c.move(to: a); c.addLine(to: b); c.strokePath()
            }
            func dot(_ a: CGPoint, _ rx: Double, _ ry: Double, _ col: CGColor) {
                c.setFillColor(col)
                c.fillEllipse(in: CGRect(x: a.x - rx * u, y: a.y - ry * u, width: 2 * rx * u, height: 2 * ry * u))
            }
            for (a, s) in [(Joint.leftAnkle, 1.0), (.rightAnkle, -1.0)] {
                limb(CGPoint(x: p(a).x, y: p(a).y - 0.08 * u), CGPoint(x: p(a).x + s * 0.12 * u, y: p(a).y - 0.14 * u), 0.14, CGColor(gray: 0.12, alpha: 1))
            }
            limb(p(.leftHip), p(.leftKnee), 0.27, trousers); limb(p(.leftKnee), p(.leftAnkle), 0.19, trousers)
            limb(p(.rightHip), p(.rightKnee), 0.27, trousers); limb(p(.rightKnee), p(.rightAnkle), 0.19, trousers)
            c.setFillColor(shirt)
            c.move(to: p(.leftShoulder)); c.addLine(to: p(.rightShoulder)); c.addLine(to: p(.rightHip)); c.addLine(to: p(.leftHip))
            c.closePath(); c.fillPath()
            limb(p(.leftShoulder), p(.leftHip), 0.16, shirt); limb(p(.rightShoulder), p(.rightHip), 0.16, shirt)
            limb(p(.neck), p(.nose), 0.18, skin)
            dot(CGPoint(x: p(.nose).x, y: p(.nose).y + 0.05 * u), 0.2, 0.25, CGColor(red: 0.25, green: 0.15, blue: 0.1, alpha: 1))
            dot(p(.nose), 0.165, 0.21, skin)
            for s in [-1.0, 1] { dot(CGPoint(x: p(.nose).x + s * 0.065 * u, y: p(.nose).y + 0.04 * u), 0.02, 0.016, CGColor(gray: 0.1, alpha: 1)) }
            for side in Side.allCases {
                limb(p(side.shoulder), p(side.elbow), 0.19, shirt)
                limb(p(side.elbow), p(side.wrist), 0.14, skin)
                let e = p(side.elbow), w = p(side.wrist)
                let fist = CGPoint(x: w.x + (w.x - e.x) * 0.25, y: w.y + (w.y - e.y) * 0.25)
                limb(w, fist, 0.13, skin)
                dot(fist, 0.095, 0.095, skin)
            }
        }
        c.endTransparencyLayer()
        c.restoreGState()
    }
    return c.makeImage()!
}

/// Detections or truth: frames -> people -> joint number -> [x, y, confidence].
typealias Clip = [[[String: [Double]]]]

struct Scenario {
    var seconds: Double
    var exposure: Double
    var people: [CGColor]
    var motion: (Int, Double) -> SyntheticBody
}

let red = CGColor(red: 0.75, green: 0.15, blue: 0.15, alpha: 1), green = CGColor(red: 0.15, green: 0.5, blue: 0.3, alpha: 1)

func still(_: Int, _: Double) -> SyntheticBody {
    var b = SyntheticBody(home: Vec(0.9, 0.3), torso: 0.2)
    b.hands = [.left: Vec(-0.62, -1.2), .right: Vec(0.62, -1.2)]
    return b
}
func punches(_: Int, _ t: Double) -> SyntheticBody {
    var b = SyntheticBody(home: Vec(0.9, 0.35), torso: 0.19)
    // Peak hand speed is roughly 9 torsos per second.
    let a = sin(t * 2 * .pi * 2), c = cos(t * 2 * .pi * 2)
    // Arms stay mostly extended: a folded arm hides the elbow and has no single right answer on camera.
    b.hands = [.left: Vec(-1.25 + 0.2 * a * a, 0.7 * a), .right: Vec(1.25 - 0.2 * c * c, 0.7 * c)]
    b.jump = max(0, sin(t * 2.4)) * 0.3
    return b
}
func crossing(_ i: Int, _ t: Double) -> SyntheticBody {
    let s = i == 0 ? -1.0 : 1.0
    var b = SyntheticBody(home: Vec(0.89 + s * 0.42 * cos(t * 1.1), i == 0 ? 0.36 : 0.34), torso: i == 0 ? 0.19 : 0.175)
    b.hands = [.left: Vec(-1.2, 0.4 * sin(t * 5)), .right: Vec(1.2, 0.4 * cos(t * 5))]
    return b
}

/// Walks out of the picture and comes back.
func leaving(_: Int, _ t: Double) -> SyntheticBody {
    let x = 0.9 + 1.4 * max(0, sin((t - 1) * 0.9))
    var b = SyntheticBody(home: Vec(t < 1 ? 0.9 : x, 0.35), torso: 0.19)
    b.hands = [.left: Vec(-1.2, 0.5), .right: Vec(1.2, 0.3)]
    return b
}

let scenarios: [String: Scenario] = [
    "still": Scenario(seconds: 2, exposure: 1 / 120, people: [red], motion: still),
    "swings": Scenario(seconds: 4, exposure: 1 / 120, people: [red], motion: punches),
    "swings-dim": Scenario(seconds: 4, exposure: 1 / 60, people: [red], motion: punches),
    "crossing": Scenario(seconds: 6, exposure: 1 / 120, people: [red, green], motion: crossing),
    "leaving": Scenario(seconds: 5, exposure: 1 / 120, people: [red], motion: leaving),
]

func frameURL(_ dir: URL, _ f: Int) -> URL { dir.appendingPathComponent(String(format: "%04d.png", f)) }
func load<T: Decodable>(_: T.Type, _ url: URL) throws -> T { try JSONDecoder().decode(T.self, from: Data(contentsOf: url)) }
func store<T: Encodable>(_ v: T, _ url: URL) throws { try JSONEncoder().encode(v).write(to: url) }
func loadFrames(_ dir: URL, _ count: Int) -> [CVPixelBuffer] {
    (0..<count).map { f in
        let src = CGImageSourceCreateWithURL(frameURL(dir, f) as CFURL, nil)!
        return makeBuffer(CGImageSourceCreateImageAtIndex(src, 0, nil)!)
    }
}

func renderScenario(_ name: String, _ dir: URL) throws {
    let s = scenarios[name]!
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var truth: Clip = []
    for f in 0..<Int(s.seconds * fps) {
        let t = Double(f) / fps
        // Truth is the middle of the exposure.
        let image = render((0..<8).map { k in
            let at = t + s.exposure * (Double(k) / 7 - 0.5)
            return s.people.indices.map { (s.motion($0, at), s.people[$0]) }
        })
        let out = CGImageDestinationCreateWithURL(frameURL(dir, f) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(out, image, nil)
        CGImageDestinationFinalize(out)
        truth.append(s.people.indices.map { i in
            let j = s.motion(i, t).joints()
            return Dictionary(uniqueKeysWithValues: Joint.allCases.map { ("\($0.rawValue)", [j[$0]!.x, j[$0]!.y, 1]) })
        })
    }
    try store(truth, dir.appendingPathComponent("truth.json"))
}

func runVision(_ dir: URL) throws {
    let count = try load(Clip.self, dir.appendingPathComponent("truth.json")).count
    let detector = VisionBodyDetector()
    let frames = loadFrames(dir, count)
    var ms: [Double] = [], clip: Clip = []
    for b in frames {
        let start = CFAbsoluteTimeGetCurrent()
        let found = try detector.detect(b)
        ms.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        clip.append(found.map { p in
            var d: [String: [Double]] = [:]
            for j in Joint.allCases { if let s = p.joints[j] { d["\(j.rawValue)"] = [s.position.x, s.position.y, s.confidence] } }
            return d
        })
    }
    try store(clip, dir.appendingPathComponent("vision.json"))
    ms.sort()
    print(String(format: "Apple Vision on this Mac: median %.1f ms, 95%% %.1f ms per frame", ms[ms.count / 2], ms[ms.count * 95 / 100]))
}

struct Stats {
    var errors: [Double] = []
    var lost = 0
    mutating func add(_ p: Vec?, _ truth: Vec, _ torso: Double) {
        if let p { errors.append(simd_distance(p, truth) / torso) } else { lost += 1 }
    }
    var text: String {
        let e = errors.sorted()
        guard !e.isEmpty else { return "never found" }
        return String(format: "median %.3f  95%% %.3f  missing %.1f%%", e[e.count / 2], e[min(e.count - 1, e.count * 95 / 100)],
                      100 * Double(lost) / Double(lost + e.count))
    }
}

func score(_ dir: URL, _ name: String) throws {
    let truth = try load(Clip.self, dir.appendingPathComponent("truth.json"))
    let clip = try load(Clip.self, dir.appendingPathComponent("\(name).json"))
    let frames = loadFrames(dir, truth.count)
    let tracker = BodyTracker()
    var raw = Stats(), tracked = Stats(), wrong = 0
    var ids: [Int: Int] = [:]
    func at(_ d: [String: [Double]]?, _ j: Joint) -> Vec? { d?["\(j.rawValue)"].flatMap { $0[2] >= 0.15 ? Vec($0[0], $0[1]) : nil } }
    for f in truth.indices {
        let poses = tracker.update(clip[f].map { d in
            var p = RawPose()
            for j in Joint.allCases { if let v = d["\(j.rawValue)"] { p.joints[j] = JointSample(Vec(v[0], v[1]), confidence: v[2]) } }
            p.signature = ShirtColour.sample(p, in: frames[f], aspect: aspect)
            return p
        }, time: 1 + Double(f) / fps)
        for i in truth[f].indices {
            let body = truth[f][i], neck = at(body, .neck)!
            let torso = simd_distance(neck, at(body, .root)!)
            if f == 20 {
                tracker.lock()
                ids[i] = poses.min { simd_distance($0.position(.neck) ?? Vec(9, 9), neck) < simd_distance($1.position(.neck) ?? Vec(9, 9), neck) }?.id
            }
            guard f > 20, neck.x > 0.25, neck.x < aspect - 0.25 else { continue }
            let mine = poses.first { $0.id == ids[i] }
            let nearest = clip[f].min { simd_distance(at($0, .neck) ?? Vec(9, 9), neck) < simd_distance(at($1, .neck) ?? Vec(9, 9), neck) }
            let near = at(nearest, .neck).map { simd_distance($0, neck) < 0.8 * torso } ?? false
            if let n = mine?.position(.neck), simd_distance(n, neck) > 0.8 * torso { wrong += 1 }
            for w in [Joint.leftWrist, .rightWrist] {
                raw.add(near ? at(nearest, w) : nil, at(body, w)!, torso)
                tracked.add(mine?.position(w), at(body, w)!, torso)
            }
        }
    }
    print("\(dir.lastPathComponent) / \(name)  (wrist error in torso lengths)")
    print("  detector alone  \(raw.text)")
    print("  with tracker    \(tracked.text)  frames on the wrong player \(wrong)")
}

/// Wobble when still, error while punching, and error of the look-ahead, all in thousandths of a torso.
func tune() {
    func jab(_ t: Double) -> Double { let k = t.truncatingRemainder(dividingBy: 0.9); return k < 0.36 ? sin(k / 0.36 * .pi) : 0 }
    func body(_ t: Double) -> SyntheticBody {
        var b = SyntheticBody(home: Vec(0.9, 0.35), torso: 0.19)
        b.hands = [.left: Vec(-0.5, -0.2), .right: Vec(0.5 + 0.65 * jab(t), -0.2 + 0.7 * jab(t))]
        return b
    }
    print("fps  min beta vel rest | still  punching  shown 40 ms late: held / predicted")
    for (fps, noise) in [(30.0, 0.02), (60, 0.02), (60, 0.035)] {
        print("noise \(noise)")
        for (m, b, v, r) in [(2.5, 4.0, 9.0, 0.0), (1.5, 6, 14, 0.8), (2, 8, 14, 0.8), (2, 10, 14, 1.2), (2, 10, 14, 1.6), (2, 10, 10, 1.2)] {
            var rng = SeededRandom(1), still: [Double] = [], moving: [Double] = [], held: [Double] = [], ahead: [Double] = []
            let tracker = BodyTracker()
            tracker.config.arms = Smoothing(minCutoff: m, beta: b, velocityCutoff: v, restSpeed: r)
            for f in 0..<Int(40 * fps) {
                let t = Double(f) / fps
                guard let p = tracker.update([body(t).rawPose(noise: noise, using: &rng)], time: t).first, t > 1 else { continue }
                func err(_ at: Vec, _ j: Joint, _ time: Double) -> Double { simd_distance(at, body(time).joints()[j]!) / 0.19 * 1000 }
                if let l = p.position(.leftWrist) { still.append(err(l, .leftWrist, t)) }
                if jab(t) > 0, let r = p.position(.rightWrist), let q = p.position(.rightWrist, at: t + 0.04) {
                    moving.append(err(r, .rightWrist, t)); held.append(err(r, .rightWrist, t + 0.04)); ahead.append(err(q, .rightWrist, t + 0.04))
                }
            }
            func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }
            print(String(format: "%3.0f  %3.1f %4.1f %3.0f  %3.1f | %5.1f  %6.1f   %6.1f / %.1f", fps, m, b, v, r, mean(still), mean(moving), mean(held), mean(ahead)))
        }
    }
}

/// Old and new hit rules on the same simulated punches.
func hits() {
    let base = PunchTrial()
    let cases: [(String, PunchTrial)] = [
        ("normal punches, 30 fps", base), ("normal punches, 60 fps", base.with { $0.framesPerSecond = 60 }),
        ("fast punches, 30 fps", base.with { $0.swing = 0.12 }), ("soft punches, 30 fps", base.with { $0.swing = 0.4 }),
        ("heavy blur, 30 fps", base.with { $0.blurLoss = 0.8; $0.fastConfidence = 0.22 }),
        ("no blur, 60 fps", base.with { $0.framesPerSecond = 60; $0.blurLoss = 0; $0.fastConfidence = 0.7 }),
        ("late player, 100 ms spread", base.with { $0.timing = 0.1 }),
        ("punches stopping 0.6 short", base.with { $0.short = 0.65; $0.aim = 0.02 }), ("punches stopping 0.8 short", base.with { $0.short = 0.8; $0.aim = 0.02 }),
        ("no punches, swaying hands", base.with { $0.effort = 0; $0.sway = 0.12 }),
    ]
    let rules = HitRules.presets
    var lines = Array(repeating: "", count: cases.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: cases.count) { i in
        let text = rules.map { r in let o = cases[i].1.run(r); return String(format: "%4.0f%%/%4.1f%%", o.touched == 0 ? .nan : o.share * 100, o.falseShare * 100) + (r == rules.last ? "  (\(o.touched) touched, \(o.untouched) not)" : "") }
        lock.withLock { lines[i] = cases[i].0.padding(toLength: 30, withPad: " ", startingAt: 0) + text.joined(separator: "  ") }
    }
    print("touched orbs that counted / untouched orbs that counted anyway")
    print(String(repeating: " ", count: 30) + rules.map(\.name).joined(separator: " | "))
    lines.forEach { print($0) }
}

let args = CommandLine.arguments
switch (args.dropFirst().first, args.count) {
case ("render", 4) where args[2] == "all":
    let names = scenarios.keys.sorted()
    DispatchQueue.concurrentPerform(iterations: names.count) { i in
        try! renderScenario(names[i], URL(fileURLWithPath: args[3]).appendingPathComponent(names[i]))
    }
case ("render", 4): try renderScenario(args[2], URL(fileURLWithPath: args[3]).appendingPathComponent(args[2]))
case ("vision", 3): try runVision(URL(fileURLWithPath: args[2]))
case ("score", 4): try score(URL(fileURLWithPath: args[2]), args[3])
case ("tune", 2): tune()
case ("hits", 2): hits()
case ("replay", 3):
    // A song saved by the app, judged again with every set of rules.
    let session = try JSONDecoder().decode(PlaySession.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
    for rules in HitRules.presets { for (id, r) in session.replay(rules).sorted(by: { $0.key < $1.key }) {
        print("\(rules.name), player \(id + 1): \(r.hits) of \(r.total) hit, \(r.suspicious) suspicious, " + r.reasons.map { "\($0.1) \($0.0.text)" }.joined(separator: ", "))
    } }
case ("rescore", 3):
    // Real joints saved by the in-app benchmark, marked again with the tracker as it is now.
    for t in try JSONDecoder().decode([BenchmarkTrace].self, from: Data(contentsOf: URL(fileURLWithPath: args[2]))) {
        let s = Benchmark.score(t.stage, frames: t.benchmarkFrames)
        print("\(t.detector), \(t.stage.title): \(s.right) of \(s.asked), \(s.extra) extra, tracked \(Int(s.tracked * 100))%")
    }
case ("movie", 3):
    let dir = URL(fileURLWithPath: args[2])
    let count = try load(Clip.self, dir.appendingPathComponent("truth.json")).count
    let recorder = try ClipRecorder(width: width, height: height)
    for (f, b) in loadFrames(dir, count).enumerated() { recorder.add(b, time: 1 + Double(f) / fps); usleep(8000) }
    try await recorder.finish()
    print(recorder.url.path)
default: print("usage: trackbench render <scenario|all> <dir> | vision <dir> | score <dir> <name> | movie <dir> | tune | hits | replay <session.json> | rescore <traces.json>")
}
