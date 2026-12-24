import AVFoundation
import GameCore

/// All sound is synthesised here, so there are no audio files to license.
@MainActor
final class Sound {
    private let engine = AVAudioEngine()
    private let music = AVAudioPlayerNode()
    private let effects = (0..<4).map { _ in AVAudioPlayerNode() }
    private var nextEffect = 0
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private lazy var loop = makeLoop()
    private lazy var hits: [Judgement: AVAudioPCMBuffer] = [
        .good: tone([523.25], 0.16, 0.16), .great: tone([659.25], 0.18, 0.18), .perfect: tone([783.99, 1174.66], 0.22, 0.2),
        .miss: tone([130.8], 0.14, 0.12),
    ]

    init() {
        for n in [music] + effects { engine.attach(n); engine.connect(n, to: engine.mainMixerNode, format: format) }
    }

    func startMusic(in delay: Double) {
        guard prepare() else { return }
        music.stop()
        // A resumed song starts mid-loop, on the right beat.
        let length = Double(loop.frameLength) / format.sampleRate
        let into = delay < 0 ? (-delay).truncatingRemainder(dividingBy: length) : 0
        let first = slice(loop, from: AVAudioFrameCount(into * format.sampleRate))
        let when = delay > 0 ? AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: delay)) : nil
        music.scheduleBuffer(first, at: when)
        music.scheduleBuffer(loop, at: nil, options: .loops)
        music.play()
    }

    func stop() { music.stop() }

    func play(_ j: Judgement) {
        guard engine.isRunning, let b = hits[j] else { return }
        let n = effects[nextEffect]
        nextEffect = (nextEffect + 1) % effects.count
        n.scheduleBuffer(b, at: nil, options: .interrupts)
        n.play()
    }

    func play(_ e: OverdriveEvent) {
        switch e.kind {
        case let .passed(how, _): if how == .perfect { play(.perfect) } else if how == .near { play(.great) } else { play(.good) }
        case .hit: ring(thud)
        case .lifeGained, .streak: ring(chime)
        case .lesson(true): ring(chime)
        case .out, .lesson: break
        }
    }
    private lazy var thud: AVAudioPCMBuffer = {
        let b = buffer(0.4); add(b, at: 0, 0.4, 58, 0.5, decay: 12); add(b, at: 0, 0.15, 180, 0.18, decay: 30)
        for i in 0..<Int(0.08 * format.sampleRate) { b.floatChannelData![0][i] += Float.random(in: -0.25...0.25) * Float(exp(-Double(i) / format.sampleRate * 50)) }
        return b
    }()
    private lazy var chime: AVAudioPCMBuffer = {
        let b = buffer(0.6); for (i, p) in [659.25, 783.99, 1046.5, 1318.5].enumerated() { add(b, at: Double(i) * 0.07, 0.35, p, 0.15, decay: 9) }
        return b
    }()
    private func ring(_ b: AVAudioPCMBuffer) {
        guard engine.isRunning else { return }
        let n = effects[nextEffect]; nextEffect = (nextEffect + 1) % effects.count
        n.scheduleBuffer(b, at: nil, options: .interrupts); n.play()
    }

    /// `-mute YES` keeps automated tests quiet.
    static let isMuted = UserDefaults.standard.bool(forKey: "mute")

    private func prepare() -> Bool {
        if Self.isMuted { return false }
        if engine.isRunning { return true }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        do { try engine.start(); return true } catch { return false }
    }

    private func buffer(_ seconds: Double) -> AVAudioPCMBuffer {
        let n = AVAudioFrameCount(seconds * format.sampleRate)
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        b.frameLength = n
        for i in 0..<Int(n) { b.floatChannelData![0][i] = 0 }
        return b
    }

    private func slice(_ b: AVAudioPCMBuffer, from start: AVAudioFrameCount) -> AVAudioPCMBuffer {
        guard start > 0, start < b.frameLength else { return b }
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: b.frameLength - start)!
        out.frameLength = b.frameLength - start
        out.floatChannelData![0].update(from: b.floatChannelData![0] + Int(start), count: Int(out.frameLength))
        return out
    }

    private func tone(_ pitches: [Double], _ seconds: Double, _ volume: Double) -> AVAudioPCMBuffer {
        let b = buffer(seconds)
        for p in pitches { add(b, at: 0, seconds, p, volume, decay: 5 / seconds) }
        return b
    }

    private func add(_ b: AVAudioPCMBuffer, at start: Double, _ seconds: Double, _ pitch: Double, _ volume: Double, decay: Double) {
        let rate = format.sampleRate, out = b.floatChannelData![0], from = Int(start * rate)
        for i in 0..<Int(seconds * rate) where from + i < Int(b.frameLength) {
            let t = Double(i) / rate
            let wave = sin(2 * .pi * pitch * t) + 0.35 * sin(4 * .pi * pitch * t)
            out[from + i] += Float(wave * volume * min(t * 300, 1) * exp(-decay * t))
        }
    }

    /// Eight bars: kick, hat, bass and a slow arpeggio.
    private func makeLoop() -> AVAudioPCMBuffer {
        let beat = Chart.beat, bars = 8
        let b = buffer(beat * 4 * Double(bars))
        let out = b.floatChannelData![0], rate = format.sampleRate
        let roots = [55.0, 55, 43.65, 43.65, 65.41, 65.41, 49, 49]
        var noise = SystemRandomNumberGenerator()
        for bar in 0..<bars {
            for q in 0..<4 {
                let at = Double(bar * 4 + q) * beat, from = Int(at * rate)
                for i in 0..<Int(0.16 * rate) where from + i < Int(b.frameLength) {
                    let t = Double(i) / rate
                    out[from + i] += Float(0.42 * sin(2 * .pi * (46 * t + 5.5 * (1 - exp(-t * 32)))) * exp(-t * 20))
                }
                let hat = Int((at + beat / 2) * rate)
                for i in 0..<Int(0.04 * rate) where hat + i < Int(b.frameLength) {
                    out[hat + i] += Float.random(in: -1...1, using: &noise) * 0.045 * Float(exp(-Double(i) / rate * 90))
                }
                add(b, at: at + beat / 2, beat * 0.45, roots[bar] * 2, 0.13, decay: 5)
                for (k, r) in [2.0, 3, 4, 6].enumerated() where (k + bar) % 2 == q % 2 {
                    add(b, at: at + beat * Double(k) / 4, beat * 0.6, roots[bar] * 2 * r, 0.03, decay: 6)
                }
            }
        }
        return b
    }
}
