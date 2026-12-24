import Foundation
import simd

/// Live health numbers for the tracker, all measured from the frames passing through it.
public struct TrackingReport: Sendable {
    public var framesPerSecond = 0.0
    public var inferenceMedian = 0.0, inferenceWorst = 0.0
    /// Camera shutter to finished pose, in milliseconds.
    public var latencyMedian = 0.0, latencyWorst = 0.0
    public var droppedFrames = 0
    /// Frame-to-frame wobble of slow-moving joints, in thousandths of a torso.
    public var rawJitter: Double?, trackedJitter: Double?
    /// Share of joints that had to be carried through a dropout, 0...1.
    public var inferredShare = 0.0
    public var losses = 0, recoveries = 0
    public var recoveryMedian: Double?, recoveryWorst: Double?
    public init() {}
}

public final class TrackingMetrics {
    private var frames: [(time: Double, inference: Double, latency: Double, inferred: Int, joints: Int)] = []
    private var rawWobble = Wobble(), trackedWobble = Wobble()
    private var lostAt: [Int: Double] = [:]
    private var visible: Set<Int> = []
    private var recoveryTimes: [Double] = []
    private var losses = 0, dropped = 0
    private let window = 3.0

    public init() {}

    public func frameDropped() { dropped += 1 }

    /// `inference` and `latency` are in seconds.
    public func add(raw: [RawPose], players: [PlayerPose], time: Double, inference: Double, latency: Double) {
        let joints = players.filter(\.isVisible).flatMap { p in Joint.allCases.compactMap { p.joints[$0] } }
        frames.append((time, inference, latency, joints.count(where: \.isInferred), joints.count))
        frames.removeAll { $0.time < time - window }

        for p in players {
            if p.isVisible {
                if let t = lostAt.removeValue(forKey: p.id) { recoveryTimes.append(time - t) }
                visible.insert(p.id)
            } else if visible.remove(p.id) != nil {
                losses += 1
                lostAt[p.id] = time
            }
        }

        // Wobble is judged on the first player, matched to their nearest raw body.
        guard let p = players.first(where: \.isVisible), let neck = p.position(.neck),
              let body = raw.min(by: { Self.gap($0, neck) < Self.gap($1, neck) }) else { return }
        for j in Joint.allCases {
            rawWobble.add(j, body.joints[j].flatMap { $0.confidence >= 0.15 ? $0.position : nil }, time, p.torso)
            trackedWobble.add(j, p.joints[j].flatMap { $0.isInferred ? nil : $0.position }, time, p.torso)
        }
    }

    public func report() -> TrackingReport {
        var r = TrackingReport()
        guard let first = frames.first, let last = frames.last, frames.count > 1 else { return r }
        r.framesPerSecond = Double(frames.count - 1) / max(last.time - first.time, 1e-6)
        let inference = frames.map(\.inference).sorted(), latency = frames.map(\.latency).sorted()
        func at(_ v: [Double], _ q: Double) -> Double { v[min(v.count - 1, Int(q * Double(v.count)))] * 1000 }
        r.inferenceMedian = at(inference, 0.5); r.inferenceWorst = at(inference, 0.95)
        r.latencyMedian = at(latency, 0.5); r.latencyWorst = at(latency, 0.95)
        r.droppedFrames = dropped
        let joints = frames.map(\.joints).reduce(0, +)
        r.inferredShare = joints > 0 ? Double(frames.map(\.inferred).reduce(0, +)) / Double(joints) : 0
        r.rawJitter = rawWobble.value; r.trackedJitter = trackedWobble.value
        r.losses = losses; r.recoveries = recoveryTimes.count
        let sorted = recoveryTimes.sorted()
        r.recoveryMedian = sorted.isEmpty ? nil : sorted[sorted.count / 2]
        r.recoveryWorst = sorted.last
        return r
    }

    private static func gap(_ pose: RawPose, _ p: Vec) -> Double {
        pose.joints[.neck].map { simd_distance($0.position, p) } ?? .infinity
    }

    /// RMS second difference, only while a joint moves slowly, so real motion does not count as jitter.
    private struct Wobble {
        var last: [Joint: [(Vec, Double)]] = [:]
        var mean: Double?
        var value: Double? { mean.map { $0.squareRoot() * 1000 } }

        mutating func add(_ j: Joint, _ p: Vec?, _ t: Double, _ torso: Double) {
            guard let p else { last[j] = nil; return }
            var h = last[j] ?? []
            h.append((p, t))
            if h.count > 9 { h.removeFirst() }
            last[j] = h
            guard h.count == 9, h[8].1 > h[0].1 else { return }
            // Speed over nine frames ignores the wobble itself.
            guard simd_distance(h[8].0, h[0].0) / torso / (h[8].1 - h[0].1) < 0.5 else { return }
            let d = (h[8].0 - 2 * h[7].0 + h[6].0) / torso
            let e = simd_length_squared(d) / 6 // A second difference of independent noise has 6 times its variance.
            mean = mean.map { $0 + (e - $0) * 0.004 } ?? e
        }
    }
}
