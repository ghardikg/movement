import Foundation
import MotionCore
import simd

public enum Judgement: UInt8, Sendable { case miss, good, great, perfect }

public struct Judged: Sendable, Equatable {
    public var note: UInt16
    public var result: Judgement
    public init(note: UInt16, result: Judgement) { self.note = note; self.result = result }
}

/// Scoring for one player.
public struct PlayerScore: Sendable {
    public internal(set) var score = 0
    public internal(set) var combo = 0
    public internal(set) var bestCombo = 0
    public internal(set) var counts = [0, 0, 0, 0]
    /// The latest results, newest last. Enough for the renderer to know which notes are gone.
    public internal(set) var recent: [Judged] = []
    public var total: Int { counts.reduce(0, +) }
    public var stars: Int {
        guard total > 0 else { return 0 }
        let share = Double(total - counts[0]) / Double(total)
        return share > 0.95 ? 5 : share > 0.85 ? 4 : share > 0.7 ? 3 : share > 0.5 ? 2 : 1
    }
}

/// The rules of Lumen Run. Pure logic: feed it body states, read the scores.
///
/// `displayDelay` is how long the TV takes to show a frame. A move made at camera time `t` answers what was on the
/// TV then, which the game drew `displayDelay` earlier, so that is the moment it is judged against. A laggy TV makes
/// the picture late but never makes the player's timing wrong.
public final class LumenRun {
    public static let moveWindow = 0.2
    public static let leanNeeded = 0.32

    public let rules: HitRules
    /// The same song for everyone, with the orbs placed for each player's own reach.
    public let charts: [Int: Chart]
    public private(set) var scores: [Int: PlayerScore] = [:]
    private var startedAt: Double
    private let displayDelay: Double

    private struct Progress {
        var judged: Set<Int> = []
        var next = 0
        var hits: HitDetector
        var lastTime = -Double.infinity
    }
    private var progress: [Int: Progress] = [:]

    /// `start` is the host time at which the song reads zero.
    public init(charts: [Int: Chart], start: Double, displayDelay: Double, rules: HitRules = .standard) {
        self.charts = charts; self.rules = rules
        self.startedAt = start
        self.displayDelay = displayDelay
        for p in charts.keys { scores[p] = PlayerScore(); progress[p] = Progress(hits: HitDetector(rules: rules)) }
    }

    /// What happened to each orb so far.
    public func records(_ player: Int) -> [OrbRecord] { progress[player]?.hits.records ?? [] }
    /// The last half second of a hand, for drawing. Times are song times.
    public func path(_ player: Int, _ side: Side) -> [HandPoint] { progress[player]?.hits.path(side) ?? [] }
    public func finish() { for p in progress.keys { progress[p]!.hits.finish() } }

    public func songTime(at hostTime: Double) -> Double { hostTime - startedAt }

    /// Shift the song after a pause.
    public func shift(by seconds: Double) { startedAt += seconds }

    public func isOver(at hostTime: Double) -> Bool { songTime(at: hostTime) > (charts.values.first?.duration ?? 0) }

    public func update(player: Int, state: BodyState) {
        guard var p = progress[player], var s = scores[player], let chart = charts[player], state.time > p.lastTime else { return }
        let t = songTime(at: state.time) - displayDelay

        var i = p.next, orbs: [HitDetector.Orb] = []
        while i < chart.notes.count, chart.notes[i].time - t <= 0.6 {
            if case let .orb(side, at) = chart.notes[i].kind { orbs.append(.init(index: i, side: side, at: at, time: chart.notes[i].time)) }
            i += 1
        }
        let judged = p.judged
        for hit in p.hits.update(state, at: t, orbs: orbs, isOpen: { !judged.contains($0) }) {
            p.judged.insert(hit.index)
            Self.record(Judged(note: UInt16(hit.index), result: hit.result), in: &s)
        }
        for n in p.next..<i where !p.judged.contains(n) {
            let note = chart.notes[n], offset = t - note.time
            var result: Judgement?
            if case let .orb(side, _) = note.kind {
                if offset > p.hits.patience(side) { result = .miss }
            } else {
                result = judge(note, offset: offset, state: state) ?? (offset > Self.moveWindow ? .miss : nil)
            }
            if let result { p.judged.insert(n); Self.record(Judged(note: UInt16(n), result: result), in: &s) }
        }
        while p.next < chart.notes.count, p.judged.contains(p.next) { p.next += 1 }
        p.lastTime = state.time
        progress[player] = p
        scores[player] = s
    }

    private func judge(_ note: Note, offset: Double, state: BodyState) -> Judgement? {
        guard abs(offset) <= Self.moveWindow else { return nil }
        switch note.kind {
        case .orb: return nil
        case .beamHigh: return state.isDucking && offset > -0.1 ? .perfect : nil
        case .beamLow: return state.isJumping ? .perfect : nil
        case let .wall(side):
            guard offset > -0.1 else { return nil }
            return (side == .left ? state.shift : -state.shift) > Self.leanNeeded ? .perfect : nil
        }
    }

    private static func record(_ j: Judged, in s: inout PlayerScore) {
        s.counts[Int(j.result.rawValue)] += 1
        s.recent.append(j)
        if s.recent.count > 16 { s.recent.removeFirst() }
        if j.result == .miss { s.combo = 0; return }
        s.combo += 1
        s.bestCombo = max(s.bestCombo, s.combo)
        s.score += points(j.result, combo: s.combo)
    }

    public static func points(_ r: Judgement, combo: Int) -> Int { [0, 50, 80, 100][Int(r.rawValue)] * min(1 + combo / 10, 4) }
}
