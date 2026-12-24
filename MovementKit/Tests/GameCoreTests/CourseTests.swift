import Arena
import Foundation
import MotionCore
import Testing
@testable import GameCore

@Suite struct CourseTests {
    @Test func everyPatternCanBeBuiltAndBeaten() {
        for pattern in Pattern.allCases { for heat in [0.0, 0.5, 1] {
            var c = Course(seed: 5, limits: MovementLimits(.intense, smallRoom: false, jumps: true))
            let g = c.next(after: 4, heat: heat, only: pattern)
            #expect(!g.isEmpty, "\(pattern) at \(heat)")
            for o in g { #expect(!c.ways(past: o).isEmpty); #expect(o.crossing < 0.6) }
        } }
    }

    @Test func respectsLimits() {
        for seed in 0..<12 as Range<UInt64> {
            let limits = MovementLimits(.gentle, smallRoom: true, jumps: false)
            var c = Course(seed: seed, limits: limits), t = 3.0
            for i in 0..<40 {
                for o in c.next(after: t, heat: Double(i) / 40) {
                    #expect(o.pattern != .jumpBar)
                    let w = c.ways(past: o)
                    #expect(w.contains { !$0.isJumping && abs($0.step) <= 0.61 && $0.squat <= 0.41 })
                    t = o.end
                }
                t += Course.gap(Double(i) / 40)
            }
        }
    }

    @Test func variedAndRepeatable() {
        func make() -> [Obstacle] { var c = Course(seed: 9, limits: MovementLimits()), t = 3.0, out: [Obstacle] = []; for i in 0..<60 { let g = c.next(after: t, heat: Double(i) / 60); out += g; t = (g.last?.end ?? t) + 1.2 }; return out }
        let a = make()
        #expect(a == make())
        #expect(Set(a.map(\.pattern)).count >= 10)
        #expect(Set(a.map(\.id)).count == a.count)
    }
}
