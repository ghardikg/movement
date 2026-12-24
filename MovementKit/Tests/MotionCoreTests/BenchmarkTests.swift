import Foundation
import simd
import Testing
@testable import MotionCore

private func perform(_ stage: BenchmarkStage, fps: Double = 30, obey: Bool = true) -> [BenchmarkFrame] {
    BenchmarkPuppet.perform(stage, fps: fps, obey: obey)
}

@Suite struct BenchmarkTests {
    @Test(arguments: BenchmarkStage.allCases) func aGoodPerformanceScoresFull(stage: BenchmarkStage) {
        let s = Benchmark.score(stage, frames: perform(stage))
        #expect(s.isCalibrated)
        #expect(s.right == s.asked && s.extra == 0, "\(s)")
        #expect(s.returnTimes.count == (stage == .recovery ? 2 : 0))
    }

    /// The marking must not hand out points for nothing.
    @Test(arguments: [BenchmarkStage.punches, .swings, .jumps, .squats, .leaning, .recovery, .twoPlayers])
    func doingNothingScoresNothing(stage: BenchmarkStage) {
        let s = Benchmark.score(stage, frames: perform(stage, obey: false))
        // Two people who never swap are "right" on every second prompt, which is what that stage should show.
        #expect(s.right == (stage == .twoPlayers ? 2 : 0) && s.extra == 0, "\(s)")
    }

    @Test func swappedArmsAreCaught() {
        let frames = perform(.punches).map { f -> BenchmarkFrame in
            var f = f
            for (l, r) in [(Joint.leftWrist, Joint.rightWrist), (.leftElbow, .rightElbow), (.leftShoulder, .rightShoulder)] {
                (f.bodies[0].joints[l], f.bodies[0].joints[r]) = (f.bodies[0].joints[r], f.bodies[0].joints[l])
            }
            return f
        }
        let s = Benchmark.score(.punches, frames: frames)
        #expect(s.right <= 2 && s.extra > 3, "\(s)")
    }

    @Test func aSavedTraceScoresTheSame() throws {
        let frames = perform(.punches), saved = BenchmarkTrace(detector: "x", stage: .punches, frames: frames)
        let back = try JSONDecoder().decode(BenchmarkTrace.self, from: JSONEncoder().encode(saved)).benchmarkFrames
        let a = Benchmark.score(.punches, frames: frames), b = Benchmark.score(.punches, frames: back)
        #expect(back.count == frames.count && a.right == b.right && a.extra == b.extra)
    }

    @Test func bestPrefersAccuracyThenSpeed() {
        func make(_ n: String, _ right: Int, _ ms: Double) -> BenchmarkSummary {
            var s = BenchmarkScore(stage: .punches); s.right = right; s.asked = 40; s.inferenceMedian = ms
            return BenchmarkSummary(detector: n, stages: [s])
        }
        #expect(BenchmarkSummary.best([make("fast", 39, 6), make("slow", 40, 25)])?.detector == "fast")
        #expect(BenchmarkSummary.best([make("fast", 30, 6), make("slow", 40, 25)])?.detector == "slow")
        #expect(BenchmarkSummary.best([make("none", 0, 6)]) == nil)
    }
}
