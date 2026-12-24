// Measures the camera video link on this Mac: hardware codec, encryption and real UDP over loopback, with a drawn figure.
// It touches no camera. Loopback says nothing about Wi-Fi, and this Mac's chip is not an iPhone's.
//
//   linkbench          everything, about a minute
import CoreVideo
import Foundation
import MotionCapture
import MotionCore
import PoseLink
import VideoLink
import simd

setvbuf(stdout, nil, _IOLBF, 0)

final class Shared<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    func with<R>(_ f: (inout T) -> R) -> R { lock.withLock { f(&v) } }
    var value: T { with { $0 } }
}

func part(_ v: [Double], _ share: Double) -> Double { let s = v.sorted(); return s.isEmpty ? .nan : s[min(s.count - 1, Int(Double(s.count) * share))] }
/// Middle value / slowest 5%.
func both(_ v: [Double]) -> String { String(format: "%5.1f /%5.1f", part(v, 0.5), part(v, 0.95)) }
func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: n, withPad: " ", startingAt: 0) }

/// Calls `tick` 60 times a second on a fast thread, like a camera, and waits until it is done.
func film(_ seconds: Double, _ tick: @escaping (Int) -> Void) {
    let done = DispatchSemaphore(value: 0)
    let t = Thread {
        let start = videoClock()
        for n in 0..<Int(seconds * 60) {
            let wait = start + Double(n) / 60 - videoClock()
            if wait > 0 { usleep(UInt32(wait * 1_000_000)) }
            autoreleasepool { tick(n) }
        }
        done.signal()
    }
    t.qualityOfService = .userInteractive
    t.start(); done.wait()
}

// MARK: Codec alone

func codec(_ codec: VideoCodec, _ rung: Int, _ clip: Clip, lowLatency: Bool = true) {
    let sent = Shared<[EncodedFrame]>([]), seen = Shared<[Double]>([]), failures = Shared(0)
    let decoder = VideoDecoder(onPicture: { d in seen.with { $0.append(d.decodeTime * 1000) } }, onFailure: { failures.with { $0 += 1 } })
    let encoder = VideoEncoder(codec: codec, lowLatency: lowLatency) { f in sent.with { $0.append(f) }; decoder.decode(f) }
    encoder.apply(VideoRung.ladder[rung])
    film(2) { n in
        if n == 60 { encoder.requestKeyframe() }
        encoder.encode(clip.pictures[n % Clip.frames], time: videoClock())
    }
    usleep(100_000)
    // The first few include opening the hardware.
    let f = sent.value.dropFirst(10), keys = f.filter(\.isKey).map { Double($0.data.count) / 1024 }
    let rate = Double(f.reduce(0) { $0 + $1.data.count }) * 8 / (Double(f.count) / 60) / 1_000_000
    let mode = encoder.mode
    print("  \(pad("\(codec) \(clip.height)p60", 14)) encode \(both(f.map { $0.encodeTime * 1000 })) ms   decode \(both(Array(seen.value.dropFirst(10)))) ms   "
        + String(format: "%4.1f of %.0f Mbit/s   frame %.0f KB, keyframe %.0f KB", rate, Double(VideoRung.ladder[rung].bitrate) / 1e6, part(f.map { Double($0.data.count) / 1024 }, 0.5), keys.first ?? .nan)
        + "   dropped \(encoder.totals.dropped)" + (failures.value > 0 ? ", \(failures.value) decode failures" : "")
        + (mode?.codec == codec ? "" : "  FELL BACK to \(mode.map { "\($0.codec)" } ?? "nothing")") + (mode?.lowLatency == true ? "" : "  (no low-latency rate control)"))
}

// MARK: Over the link

/// Loses and delays packets between the link and the receiver.
struct Weather {
    var loss = 0.0, jitter = 0.0
    private var rng = SeededRandom(21)
    private var slot = -1, delay = 0.0
    init(loss: Double = 0, jitter: Double = 0) { self.loss = loss; self.jitter = jitter }
    /// How long to hold a packet, nil to lose it. Packets within 5 ms share a delay, because Wi-Fi sends in bunches.
    mutating func next(_ now: Double) -> Double? {
        if Double.random(in: 0..<1, using: &rng) < loss { return nil }
        if Int(now * 200) != slot { slot = Int(now * 200); delay = jitter > 0 ? .random(in: 0..<jitter, using: &rng) : 0 }
        return delay
    }
}

final class Link {
    let host = BodyHost(identity: LinkIdentity(name: "linkbench Mac")), client = BodyClient(identity: LinkIdentity(name: "linkbench phone"))
    init?() {
        host.start(); client.start()
        let end = Date().addingTimeInterval(5)
        while host.pairingCode() == nil { if Date() > end { return nil }; usleep(20_000) }
        guard var code = host.pairingCode() else { return nil }
        code.addresses = ["127.0.0.1"]
        client.connect(with: code)
        while !client.send(Data([0])) { if Date() > end { return nil }; usleep(20_000) }
        // Lets the clock comparison settle.
        usleep(700_000)
    }
}

struct Outcome {
    /// Milliseconds from capture. `pairs` with a picture, `all` every body.
    var pairs: [Double] = [], all: [Double] = [], shown: [Double] = [], detection: [Double] = [], bodyTrip: [Double] = []
    var frames = 0, stats = VideoStats(), rung = 0
    var longestGap: Double { zip(shown, shown.dropFirst()).map { ($1 - $0) * 1000 }.max() ?? .nan }
}

enum Order { case linkOnly, phoneFindsBodies, phoneFindsBodiesFirst, macFindsBodies }

func run(_ link: Link, _ clip: Clip, codec: VideoCodec = .hevc, lowLatency: Bool = true, rung: Int? = nil, group: Int? = nil, weather: Weather = Weather(), seconds: Double = 3, order: Order = .linkOnly, isVideoOn: Bool = true) -> Outcome {
    let out = Shared(Outcome()), sky = Shared(weather), late = DispatchQueue(label: "weather", qos: .userInteractive)
    // Used by one queue only, whichever end finds the bodies.
    nonisolated(unsafe) let detector = VisionBodyDetector()
    let warmUp = videoClock() + 0.5
    @Sendable func find(_ b: CVPixelBuffer) -> [RawPose] {
        let start = videoClock(), found = (try? detector.detect(b)) ?? []
        out.with { $0.detection.append((videoClock() - start) * 1000) }
        return found
    }
    let receiver = VideoReceiver(reply: { [host = link.host] in host.sendVideoReply($0) }, output: { p in
        if order == .macFindsBodies, let b = p.picture?.buffer { _ = find(b) }
        let now = videoClock(), taken = (now - p.sample.time - p.offset) * 1000
        guard p.sample.time + p.offset > warmUp else { return }
        out.with { $0.all.append(taken); if p.picture != nil { $0.pairs.append(taken); $0.shown.append(now) } }
    })
    let sender = VideoSender(codec: codec, lowLatency: lowLatency, rung: rung, group: group) { [client = link.client] in client.sendVideo($0) }
    @Sendable func through(_ now: Double, _ go: @escaping @Sendable (Double) -> Void) {
        guard let wait = sky.with({ $0.next(now) }) else { return }
        if wait == 0 { go(now) } else { late.asyncAfter(deadline: .now() + wait) { go(videoClock()) } }
    }
    link.host.onVideo = { piece, now, offset in through(now) { receiver.take(piece: piece, offset: offset, at: $0) } }
    link.host.onMessage = { d, now, offset in
        if let sent = BodyPacket(d)?.sentAt { out.with { $0.bodyTrip.append((now - sent - offset) * 1000) } }
        through(now) { at in for s in BodyPacket(d)?.samples ?? [] { receiver.take(s, aspect: 16.0 / 9, offset: offset, at: at) } }
    }
    link.client.onVideoReply = { sender.hear($0) }
    sender.isOn = isVideoOn
    var last: BodySample?
    film(seconds) { n in
        let time = videoClock(), picture = clip.pictures[n % Clip.frames]
        if order != .phoneFindsBodiesFirst { sender.add(picture, time: time) }
        let bodies = order == .phoneFindsBodies || order == .phoneFindsBodiesFirst ? find(picture) : []
        if order == .phoneFindsBodiesFirst { sender.add(picture, time: time) }
        let s = BodySample(time: time, bodies: bodies, cameraDelay: 0, inference: 0, light: 0)
        link.client.send(BodyPacket(sentAt: videoClock(), aspect: 16.0 / 9, samples: [last, s].compactMap { $0 }).encoded())
        last = s
    }
    let stats = receiver.stats(), end = sender.rung
    sender.isOn = false
    usleep(200_000)
    link.host.onVideo = nil; link.host.onMessage = nil; link.client.onVideoReply = nil
    return out.with { $0.stats = stats; $0.rung = end; $0.frames = Int((seconds - 0.5) * 60); return $0 }
}

func line(_ name: String, _ o: Outcome) {
    print("  \(pad(name, 34)) capture to pair \(both(o.pairs)) ms   " + String(format: "with picture %5.1f%%   longest gap %4.0f ms   ", min(100, Double(o.pairs.count) / Double(o.frames) * 100), o.longestGap)
        + String(format: "bodies slowest 5%% %5.1f ms   %4.1f Mbit/s, step %d   repaired %d, frames lost %d", part(o.all, 0.95), o.stats.megabits, o.rung, o.stats.repaired, o.stats.lost)
        + (o.detection.isEmpty ? "" : "   detection \(both(o.detection)) ms"))
}

// MARK: Finding bodies before or after the video

/// Vision on the original and on the decoded picture, against each other and against the drawing.
func compareDetection(_ name: String, _ clip: Clip, _ rung: Int) {
    let decoded = Shared<[Int: VideoPicture]>([:])
    let decoder = VideoDecoder(onPicture: { d in decoded.with { $0[Int(d.time.rounded()) - 1] = d.picture } }, onFailure: {})
    let encoder = VideoEncoder { decoder.decode($0) }
    encoder.apply(VideoRung.ladder[rung])
    // A second round, so the picture quality has settled.
    for n in 0..<Clip.frames * 2 { encoder.encode(clip.pictures[n % Clip.frames], time: Double(n + 1)); usleep(12_000) }
    usleep(100_000)
    let detector = VisionBodyDetector()
    _ = try? detector.detect(clip.pictures[0])
    var bodies = (original: 0, after: 0)
    var apart: [Double] = [], original: [Double] = [], after: [Double] = [], ms: [Double] = [], found = (original: 0, after: 0), asked = 0
    for n in 0..<Clip.frames {
        guard let picture = decoded.value[n + Clip.frames] else { continue }
        let truth = Clip.body(n).joints(), torso = Clip.body(n).torso
        let a = (try? detector.detect(clip.pictures[n]))?.first, start = videoClock(), b = (try? detector.detect(picture.buffer))?.first
        ms.append((videoClock() - start) * 1000)
        bodies.original += a == nil ? 0 : 1; bodies.after += b == nil ? 0 : 1
        for j in Joint.allCases {
            asked += 1
            func at(_ p: RawPose?) -> Vec? { p?.joints[j].flatMap { $0.confidence >= 0.15 ? $0.position : nil } }
            if let p = at(a) { found.original += 1; original.append(simd_distance(p, truth[j]!) / torso * 100) }
            if let p = at(b) { found.after += 1; after.append(simd_distance(p, truth[j]!) / torso * 100) }
            if let p = at(a), let q = at(b) { apart.append(simd_distance(p, q) / torso * 100) }
        }
    }
    print("  \(name), \(clip.height)p at \(VideoRung.ladder[rung].bitrate / 1_000_000) Mbit/s, \(ms.count) pictures: joints moved \(both(apart)) by the video; error against the drawing \(both(original)) before, \(both(after)) after; "
        + "body found in \(bodies.original) before, \(bodies.after) after; " + String(format: "joints found %.1f%% before, %.1f%% after; ", Double(found.original) / Double(max(1, asked)) * 100, Double(found.after) / Double(max(1, asked)) * 100) + "detection \(both(ms)) ms")
}

// MARK: Everything

let began = videoClock()
print("Drawing the figure")
let small = Clip(width: 1280, height: 720), large = Clip(width: 1920, height: 1080)
print("Every pair of numbers is the middle value / the slowest 5%.\n\nCodec alone, in real time")
for c in VideoCodec.allCases { codec(c, 2, small); codec(c, 4, large) }
codec(.hevc, 2, small, lowLatency: false); codec(.hevc, 4, large, lowLatency: false)

guard let link = Link() else { print("The loopback link did not connect. This Mac needs a network address, as for pairing."); exit(1) }
print("\nWhole link over loopback: encode, encrypt, UDP, decode, pair. Bodies are sent at capture, so this is the video's own time.")
for c in VideoCodec.allCases { line("\(c) 720p60, 9 Mbit/s", run(link, small, codec: c, rung: 2)); line("\(c) 1080p60, 16 Mbit/s", run(link, large, codec: c, rung: 4)) }
line("hevc 1080p60, no low-latency mode", run(link, large, lowLatency: false, rung: 4))
print("\nDoes video hold up the bodies? Trip of a body packet sent as soon as the bodies are found, which is when video leaves too")
for (name, on) in [("without video", false), ("next to 20 Mbit/s of video", true)] {
    let o = run(link, large, rung: 5, order: .phoneFindsBodies, isVideoOn: on)
    print("  \(pad(name, 34)) " + String(format: "%.2f / %.2f ms", part(o.bodyTrip, 0.5), part(o.bodyTrip, 0.95)))
}
print("\nSimulated bad networks, HEVC, 1080p camera, quality adapts from 720p 9 Mbit/s")
for (name, w) in [("1% loss", Weather(loss: 0.01)), ("3% loss", Weather(loss: 0.03)), ("20 ms jitter", Weather(jitter: 0.02)), ("20 ms jitter and 1% loss", Weather(loss: 0.01, jitter: 0.02))] { line(name, run(link, large, weather: w)) }
line("1% loss, no parity pieces", run(link, large, group: 0, weather: Weather(loss: 0.01)))
line("1% loss, no low-latency mode", run(link, large, lowLatency: false, weather: Weather(loss: 0.01)))

print("\nWho finds the bodies, 720p60 HEVC 9 Mbit/s, this Mac playing both parts")
line("A  phone, while the video encodes", run(link, small, rung: 2, seconds: 3, order: .phoneFindsBodies))
line("A' phone, before the video encodes", run(link, small, rung: 2, seconds: 3, order: .phoneFindsBodiesFirst))
line("B  Mac, from the decoded video", run(link, small, rung: 2, seconds: 3, order: .macFindsBodies))
link.host.stop(); link.client.stop()
print("\nApple Vision on the original and the decoded picture, in hundredths of a torso length")
compareDetection("grainy", small, 2); compareDetection("grainy", small, 0)
compareDetection("clean", Clip(width: 1280, height: 720, isGrainy: false), 2)
print(String(format: "\nTook %.0f s", videoClock() - began))
