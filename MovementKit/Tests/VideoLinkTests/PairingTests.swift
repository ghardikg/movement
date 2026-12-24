import Testing
@testable import VideoLink

@Suite struct PairingTests {
    typealias Pairer = FramePairer<Int, Int>
    private func t(_ n: Int) -> Double { 10 + Double(n) / 60 }

    /// Runs bodies and pictures through in order of arrival. `lag` is how much later than its body a picture arrives, nil for never.
    private func run(_ count: Int, _ lag: (Int) -> Double?) -> (out: [(at: Double, Pairer.Output)], pairer: Pairer) {
        var p = Pairer(), out: [(Double, Pairer.Output)] = []
        var events: [(Double, Int, Bool)] = []
        for n in 0..<count {
            events.append((t(n) + 0.01, n, false))
            if let late = lag(n) { events.append((t(n) + 0.01 + late, n, true)) }
        }
        events.sort { $0.0 < $1.0 }
        for (at, n, isPicture) in events { for o in isPicture ? p.add(picture: n, time: t(n), now: at) : p.add(body: n, time: t(n), now: at) { out.append((at, o)) } }
        return (out, p)
    }

    @Test func picturesAndBodiesOfOneMomentComeOutTogether() {
        // Pictures first, then bodies first.
        for lag in [-0.004, 0.02] {
            let r = run(60) { _ in lag }
            let settled = r.out.dropFirst(6)
            #expect(settled.allSatisfy { $0.1.picture == $0.1.body && $0.1.pictureAge == 0 })
            #expect(settled.count >= 50)
        }
    }

    @Test func everyBodyComesOutOnceAndInOrder() {
        let r = run(300) { n in n % 7 == 0 ? nil : 0.012 + Double(n * 37 % 11) * 0.004 }
        #expect(r.out.map(\.1.body) == Array(0..<r.out.count) && r.out.count >= 296)
        #expect(r.out.allSatisfy { $0.1.picture == nil || $0.1.picture == $0.1.body })
    }

    @Test func aStalledVideoHoldsTheGameForAtMostPatience() {
        let r = run(120) { (40..<90).contains($0) ? nil : 0.01 }
        let waits = r.out.map { $0.at - t($0.1.body) - 0.01 }
        #expect(waits.max()! < 0.15 + 0.02)
        // Once it is clear that nothing comes, bodies go straight through and say how old the last picture is.
        let through = r.out.filter { (52..<90).contains($0.1.body) }
        #expect(through.allSatisfy { $0.1.picture == nil && $0.at - t($0.1.body) < 0.011 && $0.1.pictureAge! > 0.15 })
        #expect(r.out.suffix(20).allSatisfy { $0.1.picture != nil })
    }

    @Test func videoThatIsAlwaysTooLateIsNotWaitedFor() {
        let r = run(200) { _ in 0.2 }
        #expect(r.out.allSatisfy { $0.1.picture == nil && $0.at - t($0.1.body) < 0.011 })
    }

    @Test func withoutVideoNothingWaits() {
        let r = run(50) { _ in nil }
        #expect(r.out.count == 50 && r.out.allSatisfy { $0.1.pictureAge == nil && $0.at - t($0.1.body) < 0.011 })
    }

    @Test func stalePicturesAreDropped() {
        var p = Pairer()
        for n in 0..<10 { #expect(p.add(picture: n, time: t(n), now: t(n)).isEmpty) }
        #expect(p.stalePictures == 7)
        #expect(p.add(body: 8, time: t(8), now: t(10)).first?.picture == 8)
        #expect(p.add(picture: 5, time: t(5), now: t(10)).isEmpty && p.add(body: 8, time: t(8), now: t(10)).isEmpty)
        p.reset()
        #expect(p.add(body: 0, time: 1, now: 1).count == 1)
    }
}

@Suite struct QualityTests {
    private func play(_ c: inout VideoQualityController, from: Double = 0, seconds: Double, _ input: (Double, Int) -> VideoQualityController.Input) -> [Int] {
        stride(from: from, to: from + seconds, by: 0.2).map { c.update(input($0, c.rung), now: $0) }
    }

    @Test func fallsFastAndClimbsSlowly() {
        var c = VideoQualityController(rung: 5)
        #expect(play(&c, seconds: 1) { _, _ in .init(loss: 0.2) }.last! <= 1)
        let up = play(&c, from: 1, seconds: 30) { _, _ in .init(roundTrip: 0.003) }
        #expect(up[15] <= 1 && up.last == 5)
        #expect(zip(up, up.dropFirst()).allSatisfy { $1 - $0 <= 1 })
    }

    @Test func oneHiccupChangesNothing() {
        var c = VideoQualityController(rung: 3)
        let r = play(&c, seconds: 3) { t, _ in .init(loss: abs(t - 1) < 0.05 ? 0.05 : 0) }
        #expect(r.allSatisfy { $0 == 3 })
    }

    @Test func aGrowingQueueSlowEncoderOrLongerTripMeansLess() {
        for bad in [VideoQualityController.Input(queueDelay: 0.04), .init(drops: 0.3), .init(roundTrip: 0.09)] {
            var c = VideoQualityController(rung: 4)
            _ = c.update(.init(roundTrip: 0.004), now: 0)
            #expect(play(&c, from: 0.2, seconds: 2) { _, _ in bad }.last! < 4)
        }
        var c = VideoQualityController(rung: 4)
        #expect(play(&c, seconds: 1.4) { t, _ in .init(queueDelay: t * 0.02) }.last! < 4)
    }

    /// A network that carries 10 Mbit/s and queues or loses the rest.
    @Test func settlesBelowWhatTheNetworkCarries() {
        var c = VideoQualityController(rung: 5)
        let r = play(&c, seconds: 180) { _, rung in VideoRung.ladder[rung].bitrate > 10_000_000 ? .init(loss: 0.06, queueDelay: 0.05) : .init(roundTrip: 0.004) }
        let late = r.suffix(600)
        #expect(late.allSatisfy { $0 <= 3 } && late.min()! >= 1)
        // Hopeful steps up get rarer.
        #expect(zip(late, late.dropFirst()).filter { $1 > $0 && $1 == 3 }.count <= 4)
        #expect(c.patience > 4)
    }

    @Test func staysWithinTheLimit() {
        var c = VideoQualityController(rung: 5)
        c.top = 2
        #expect(c.rung == 2 && play(&c, seconds: 60) { _, _ in .init() }.max() == 2)
    }
}
