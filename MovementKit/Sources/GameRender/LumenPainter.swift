import Arena
import Foundation
import GameCore
import MotionCore
import simd

/// Draws Lumen Run over the camera picture. Orbs rest exactly where the hit rules test them.
public final class LumenPainter {
    let memory = RenderMemory()
    public var look: StageLook
    /// Seconds a note is visible before it arrives.
    let travel = 1.9
    public init(look: StageLook) { self.look = look }

    /// `spaces` must be the standing poses the hit rules use.
    public func paint(_ snap: Snapshot, song: Double, spaces: [Int: PlayerSpace], into s: inout StageScene, clock: Double) {
        let isOn = snap.phase == .playing || snap.phase == .paused
        if isOn { memory.absorb(snap, song: song) }
        memory.follow(snap, clock: clock)
        guard let any = spaces.values.first else { return }
        let floorY = spaces.values.map { $0.home.y + 2.74 * $0.torso }.max()!
        let hit = memory.lastHit.values.max().map { max(0, 1 - (song - $0) / 0.25) } ?? 0
        s.floorGrid(y: floorY, moved: (isOn ? song : clock) * 1.6, color: Tone.cyan, alpha: (look.isCalm ? 0.12 : 0.22) + (look.isCalm ? 0 : 0.25 * hit))
        _ = any
        for p in snap.players {
            guard let space = spaces[Int(p.id)] else { continue }
            if isOn { notes(&s, snap, p, space, song, floorY) }
            if look.showsTrails { trails(&s, p, space, clock) }
            if p.isVisible { hands(&s, snap, p, space, song) }
        }
    }

    private func at(_ sp: PlayerSpace, _ v: Vec, _ z: Double = 0) -> SIMD3<Double> { sp.camera(SIMD3(v.x, v.y, z)) }

    private func notes(_ s: inout StageScene, _ snap: Snapshot, _ p: Snapshot.Player, _ sp: PlayerSpace, _ song: Double, _ floorY: Double) {
        let done = memory.judged[p.id] ?? [:], far = 13.0
        for (i, note) in (memory.charts[p.id]?.notes ?? []).enumerated() {
            if let d = done[i] { result(&s, note, d, sp, age: song - d.at, seed: UInt64(i) &+ UInt64(p.id) &* 1000); continue }
            let left = note.time - song
            guard left < travel + 0.3, left > -1 else { continue }
            switch note.kind {
            case let .orb(side, pos):
                // It waits at the player for exactly as long as it can be hit, so what you see is where you hit.
                let k = max(0, (left - snap.early) / travel)
                guard k < 1, left > -snap.late - 0.1 else { continue }
                let fade = min(1, (1 - k) * 5) * (left < 0 ? max(0.25, 1 + left / (snap.late + 0.1)) : 1), color = Tone.hand(side), c = at(sp, pos, k * far), r = 0.27 * sp.torso
                s.sprite(.glow, at: c, radius: r * 2.6, color: color, alpha: 0.55 * fade, glow: 0.5)
                s.sprite(.orb, at: c, radius: r, color: color, alpha: fade, glow: 0.55)
                // Hands differ by shape as well as colour: one bar for left, a cross for right.
                let w = Vec(0.12, 0) , h = Vec(0, 0.12)
                s.line(at(sp, pos - h, k * far - 0.02), at(sp, pos + h, k * far - 0.02), radius: 0.028 * sp.torso, color: RGB(0.02, 0.03, 0.06), alpha: 0.75 * fade, glow: 0)
                if side == .right { s.line(at(sp, pos - w, k * far - 0.02), at(sp, pos + w, k * far - 0.02), radius: 0.028 * sp.torso, color: RGB(0.02, 0.03, 0.06), alpha: 0.75 * fade, glow: 0) }
                // Where and when: a ring at the player that closes on the orb exactly on the beat.
                if left < 0.95, left > 0 { s.sprite(.ring, at: at(sp, pos), radius: (0.3 + 0.62 * left) * sp.torso, color: color, alpha: 0.95 * (1 - left / 0.95), glow: 0.7, width: 0.09) }
                // The place itself, early on.
                if left < 1.5 { s.sprite(.ring, at: at(sp, pos), radius: 0.29 * sp.torso, color: Tone.white, alpha: 0.35 * min(1, (1.5 - left) * 2) * fade, glow: 0.1, width: 0.05) }
                if k > 0 { let f = at(sp, pos, k * far); s.floor(.shadow, x: (f.x - r)...(f.x + r), y: floorY, z: (f.z - 0.05)...(f.z + 0.05), color: RGB(0, 0, 0), alpha: 0.35 * fade) }
            case .beamHigh: slab(&s, sp, Vec(0, 0.435), Vec(1.6, 0.185), left, Tone.amber)
            case .beamLow: slab(&s, sp, Vec(0, -2.47), Vec(1.6, 0.175), left, Tone.amber)
            case let .wall(side): slab(&s, sp, Vec(side == .left ? -0.86 : 0.86, -0.97), Vec(0.74, 1.72), left, Tone.violet)
            }
        }
    }

    private func slab(_ s: inout StageScene, _ sp: PlayerSpace, _ c: Vec, _ half: Vec, _ left: Double, _ color: RGB) {
        let z = left / travel * 13, k = min(1, max(0, 1 - z / 13) * 5), gone = z < 0 ? max(0, 1 + z / 3) : 1
        s.solid(Solid(center: SIMD3(c.x, c.y, z), half: SIMD3(half.x, half.y, 0.16)), in: sp, color: color, edge: simd_mix(color, Tone.white, RGB(repeating: 0.25)), alpha: k * gone, glow: 0.6, isWarning: true)
        if left > 0, left < 1.2 { s.frame(at(sp, c), half: half * sp.torso, corner: 0.06 * sp.torso, color: color, alpha: 0.6 * (1 - left / 1.2), width: 0.006, glow: 0.5) }
    }

    private func result(_ s: inout StageScene, _ note: Note, _ m: RenderMemory.Mark, _ sp: PlayerSpace, age: Double, seed: UInt64) {
        guard age >= 0, age < 0.7 else { return }
        var pos = Vec(0, 0.95), color = Tone.amber, isOrb = false
        if case let .orb(side, p) = note.kind { pos = p; color = Tone.hand(side); isOrb = true }
        let c = at(sp, pos), t = sp.torso
        if m.result == .miss { if isOrb, age < 0.4 { s.sprite(.ring, at: c, radius: 0.27 * t * (1 - age), color: RGB(0.6, 0.62, 0.7), alpha: 0.6 * (1 - age / 0.4), glow: 0, width: 0.08) }; return }
        s.burst(at: c, age: age, size: t * 0.26, count: m.result == .perfect ? 30 : 18, color: color, seed: seed)
        let open = 1 - pow(1 - age / 0.7, 3)
        s.sprite(.ring, at: c, radius: t * (0.3 + 0.95 * open), color: color, alpha: 0.9 * (1 - age / 0.7), glow: 1, width: 0.10 * (1 - open) + 0.02)
        if m.result == .perfect { s.sprite(.ring, at: c, radius: t * (0.2 + 0.6 * open), color: Tone.white, alpha: 0.8 * (1 - age / 0.7), glow: 1, width: 0.05) }
    }

    private func trails(_ s: inout StageScene, _ p: Snapshot.Player, _ sp: PlayerSpace, _ clock: Double) {
        for side in Side.allCases {
            let t = memory.trails[RenderMemory.hand(p.id, side)] ?? []
            for (a, b) in zip(t, t.dropFirst()) where simd_distance(a.at, b.at) > 0.01 {
                let fresh = max(0, 1 - (clock - b.time) / 0.22)
                s.line(at(sp, a.at), at(sp, b.at), radius: 0.11 * fresh * sp.torso, color: Tone.hand(side), alpha: 0.5 * fresh, glow: 0.7)
            }
        }
    }

    /// Small rings around the fists. The player's own hands stay visible inside them.
    private func hands(_ s: inout StageScene, _ snap: Snapshot, _ p: Snapshot.Player, _ sp: PlayerSpace, _ song: Double) {
        for side in Side.allCases {
            guard let f = p.fists[side.rawValue] else { continue }
            let pulse = memory.lastHit[RenderMemory.hand(p.id, side)].map { max(0, 1 - (song - $0) / 0.25) } ?? 0, c = at(sp, f)
            s.sprite(.glow, at: c, radius: 0.34 * sp.torso * (1 + 0.5 * pulse), color: Tone.hand(side), alpha: 0.35 + 0.5 * pulse, glow: 0.6)
            s.sprite(.ring, at: c, radius: 0.18 * sp.torso * (1 + 0.4 * pulse), color: Tone.hand(side), alpha: 0.9, glow: 0.6, width: 0.14)
        }
    }

    /// Word, points, colour and place of fresh results, for the text on top.
    public struct Popup { public var text: String, points: String; public var color: RGB; public var at: SIMD3<Double>; public var age: Double }
    public func popups(_ snap: Snapshot, song: Double, spaces: [Int: PlayerSpace]) -> [Popup] {
        guard snap.phase == .playing else { return [] }
        return snap.players.flatMap { p -> [Popup] in
            guard let sp = spaces[Int(p.id)], let notes = memory.charts[p.id]?.notes else { return [] }
            return (memory.judged[p.id] ?? [:]).compactMap { i, m in
                let age = song - m.at
                guard age >= 0, age < 0.75, i < notes.count else { return nil }
                var pos = Vec(0, 1.1), color = Tone.amber
                if case let .orb(side, q) = notes[i].kind { pos = q; color = Tone.hand(side) }
                let word = [Judgement.miss: "miss", .good: "good", .great: "great", .perfect: "perfect"][m.result]!
                return Popup(text: word, points: m.result == .miss ? "" : "+\(m.points)", color: m.result == .miss ? RGB(0.7, 0.72, 0.8) : color, at: at(sp, pos), age: age)
            }
        }
    }
}
