import Foundation
import MotionCore
import simd

public enum Difficulty: UInt8, CaseIterable, Sendable, Codable {
    case easy, normal, hard
    public var name: String { ["Easy", "Normal", "Hard"][Int(rawValue)] }
}

/// One thing that flies at the player.
public struct Note: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Hit with the matching hand. Position is relative to the standing shoulder centre, in torsos, y up.
        case orb(Side, Vec)
        case beamHigh // duck
        case beamLow // jump
        /// A wall covering one side: lean the other way.
        case wall(Side)
    }
    public var time: Double
    public var kind: Kind
}

/// A song's worth of notes. The same seed always gives the same notes at the same times, so a TV app can rebuild it from
/// four bytes. Only where the orbs sit depends on the player: at 80 to 88% of their own comfortable reach.
public struct Chart: Sendable {
    public static let beatsPerMinute = 112.0
    public static let beat = 60 / beatsPerMinute
    public let notes: [Note]
    public let duration: Double

    public init(seed: UInt32, difficulty: Difficulty, length: Double = 75, reach: Reach = .typical) {
        var rng = SeededRandom(UInt64(seed))
        var notes: [Note] = []
        let beat = Self.beat
        // Beats between notes, and how often a phrase ends with a whole-body move.
        let step = [2.0, 1.0, 0.5][Int(difficulty.rawValue)]
        var b = 4.0
        var side = Side.left
        var lastMove = -1
        while b * beat < length - 4 {
            // A phrase: a run of orbs that alternates hands along a smooth path, then one body move.
            let count = Int.random(in: 3...6, using: &rng)
            var last: [Side: Double] = [:]
            func place(_ hand: Side, across: Bool) -> Vec {
                // Two random numbers every time, so players with different reaches still get the same song.
                var angle = across ? Double.random(in: 98...112, using: &rng) : .random(in: 0...60, using: &rng)
                let fraction = Double.random(in: 0.8...0.88, using: &rng)
                // Never close to that hand's previous orb, so each one takes a real punch.
                if across, let l = last[hand], abs(angle - l) < 27 { angle = (angle - 98) / 14 * 60 }
                if let l = last[hand], abs(angle - l) < 27 { angle = l > 30 ? l - 27 - angle / 60 * (l - 27) * 0.9 : l + 27 + angle / 60 * (33 - l) * 0.9 }
                last[hand] = angle
                return reach.spot(hand, degrees: angle, fraction: fraction)
            }
            for _ in 0..<count {
                let across = Double.random(in: 0...1, using: &rng) < (difficulty == .easy ? 0 : 0.15)
                notes.append(Note(time: b * beat, kind: .orb(side, place(side, across: across))))
                // Sometimes both hands at once.
                if !across, Double.random(in: 0...1, using: &rng) < 0.18 {
                    let other: Side = side == .left ? .right : .left
                    notes.append(Note(time: b * beat, kind: .orb(other, place(other, across: false))))
                }
                side = side == .left ? .right : .left
                b += step
            }
            b = (b + 1).rounded(.up) // Room to set up the move.
            var move = Int.random(in: 0..<4, using: &rng)
            if move == lastMove { move = (move + 1) % 4 }
            lastMove = move
            notes.append(Note(time: b * beat, kind: [.beamHigh, .beamLow, .wall(.left), .wall(.right)][move]))
            b += 2
        }
        self.notes = notes
        duration = length
    }
}
