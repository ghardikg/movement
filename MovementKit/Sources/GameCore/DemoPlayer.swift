import Foundation
import MotionCore
import simd

/// Plays a chart by moving a puppet body. Used where there is no camera, and to test the whole chain.
public struct DemoPlayer: Sendable {
    let chart: Chart
    let home: Vec
    let torso: Double

    public init(chart: Chart, home: Vec = Vec(0.89, 0.36), torso: Double = 0.18) {
        self.chart = chart; self.home = home; self.torso = torso
    }

    public func body(at t: Double) -> SyntheticBody {
        var b = SyntheticBody(home: home, torso: torso)
        for side in Side.allCases {
            let s = side == .left ? -1.0 : 1.0
            let rest = Vec(s * 0.62, -0.35)
            var last = (time: -1.0, at: rest), next: (time: Double, at: Vec)?
            for n in chart.notes {
                guard case let .orb(o, p) = n.kind, o == side else { continue }
                if n.time <= t { last = (n.time, p) } else { next = (n.time, p); break }
            }
            // Ease back to rest after a hit, then swing through the next orb.
            let home = last.at + (rest - last.at) * smooth((t - last.time) / 0.3)
            if let next { b.hands[side] = home + (next.at - home) * smooth(1 - (next.time - t) / 0.28) } else { b.hands[side] = home }
        }
        for n in chart.notes where abs(n.time - t) < 0.6 {
            let near = smooth((0.6 - abs(n.time - t)) / 0.35)
            switch n.kind {
            case .orb: break
            case .beamHigh: b.squat = 0.65 * near
            case .beamLow: b.jump = 0.5 * max(0, 1 - pow((t - n.time) / 0.25, 2))
            case let .wall(side): b.shift = (side == .left ? 0.6 : -0.6) * near
            }
        }
        // Hands travel with the body, as they would on a person. Orbs near a move are not placed that close.
        for side in Side.allCases where b.shift != 0 || b.squat != 0 { b.hands[side]! += Vec(b.shift, b.jump - b.squat) * 0.9 }
        return b
    }

    private func smooth(_ x: Double) -> Double { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }
}
