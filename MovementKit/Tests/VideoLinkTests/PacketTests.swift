import Foundation
import MotionCore
import Testing
@testable import VideoLink

func fake(_ n: Int, size: Int = 5000, key: Bool = false, back: UInt8 = 1) -> EncodedFrame {
    EncodedFrame(time: Double(n) / 60 + 0.1, codec: .hevc, isKey: key, back: back, data: Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ n) }), encodeTime: 0.004)
}

@Suite struct PacketTests {
    @Test func framesSurviveAnyOrderAndFitAPacket() {
        var cut = VideoPacketizer(stream: 7), join = VideoReassembler(), rng = SeededRandom(1)
        for (n, size) in [1, 1149, 1150, 1151, 11_500, 200_000].enumerated() {
            let f = fake(n, size: size, key: n == 0), pieces = cut.split(f, rung: 3, now: f.time + 0.005)
            // 25 bytes of encryption, and the smallest IPv6 path has room for 1232.
            #expect(pieces.allSatisfy { $0.count + 25 <= 1232 })
            let out = pieces.shuffled(using: &rng).flatMap { join.add($0, now: f.time) }
            #expect(out.map(\.frame.data) == [f.data])
            #expect(out.first?.frame.time.bitPattern == f.time.bitPattern && out.first?.rung == 3)
            #expect(abs((out.first?.frame.encodeTime ?? 0) - 0.004) < 1e-4 && abs((out.first?.sendDelay ?? 0) - 0.005) < 1e-4)
        }
        #expect(join.counts.lost == 0 && join.counts.malformed == 0 && join.counts.latePieces == 0)
    }

    @Test func parityReplacesAnyOnePieceOfEachGroup() {
        for size in [3000, 11_600, 30_000] {
            let whole = fake(0, size: size, key: true)
            var probe = VideoPacketizer(stream: 1)
            let count = (size + 1149) / 1150, total = probe.split(whole, group: 10, now: 0).count, groups = total - count
            for lost in 0..<total {
                var cut = VideoPacketizer(stream: 1), join = VideoReassembler()
                // A burst as long as there are groups takes at most one piece from each.
                let gone = lost..<max(lost, min(lost + groups, count))
                let out = cut.split(whole, group: 10, now: 0).enumerated().filter { !gone.contains($0.offset) && $0.offset != lost }.flatMap { join.add($0.element, now: 0) }
                #expect(out.map(\.frame.data) == [whole.data])
            }
        }
    }

    @Test func aLostFrameThatOthersNeedMeansWaitingForAKeyframe() {
        var cut = VideoPacketizer(stream: 1), join = VideoReassembler(), got: [Double] = [], asked: [Int] = []
        for n in 0..<40 {
            let f = fake(n, key: n == 0 || n == 20), now = f.time
            let pieces = cut.split(f, group: 0, now: now)
            for p in n == 5 ? Array(pieces.dropLast()) : pieces { got += join.add(p, now: now).map(\.frame.time) }
            if join.shouldAsk(now: now) { asked.append(n) }
        }
        #expect(got == (Array(0..<5) + Array(20..<40)).map { fake($0).time })
        // Asked soon after the loss, then about every tenth of a second, and never again once it is there.
        #expect(asked.first == 6)
        #expect((2...3).contains(asked.count) && asked.allSatisfy { $0 < 20 })
        #expect(!join.needsKey && join.counts.lost == 15)
    }

    @Test func aLostFrameNobodyNeedsCostsOnlyItself() {
        // Frames 1, 3, 5... build on the even ones, and nothing builds on them.
        var cut = VideoPacketizer(stream: 1), join = VideoReassembler(), got = 0
        for n in 0..<30 {
            let f = fake(n, key: n == 0, back: n % 2 == 1 || n == 0 ? 1 : 2), pieces = cut.split(f, group: 0, now: f.time)
            for p in n == 7 || n == 11 ? [] : pieces { got += join.add(p, now: f.time).count }
        }
        #expect(got == 28 && !join.needsKey && join.counts.lost == 2)
    }

    @Test func lateFramesAndOtherStreamsAreRefused() {
        var cut = VideoPacketizer(stream: 1), join = VideoReassembler()
        let key = cut.split(fake(0, key: true), now: 0), one = cut.split(fake(1, back: 1), now: 0), two = cut.split(fake(2, back: 2), now: 0)
        #expect(key.flatMap { join.add($0, now: 0) }.count == 1)
        #expect(two.flatMap { join.add($0, now: 0) }.count == 1)
        #expect(one.flatMap { join.add($0, now: 0) }.isEmpty)
        #expect(join.counts.latePieces == one.count)
        // The app was started again: a new stream takes over, and what is left of the old one is ignored.
        var again = VideoPacketizer(stream: 2)
        #expect(again.split(fake(3, key: true), now: 0).flatMap { join.add($0, now: 0) }.count == 1)
        #expect(cut.split(fake(4, key: true), now: 0).flatMap { join.add($0, now: 0) }.isEmpty)
    }

    @Test func memoryStaysBounded() {
        var cut = VideoPacketizer(stream: 1), join = VideoReassembler()
        // Nothing ever completes.
        for n in 0..<500 { for p in cut.split(fake(n, size: 50_000, key: true), now: 0).dropFirst(9) { #expect(join.add(p, now: Double(n) / 60).isEmpty) } }
        let kept = Mirror(reflecting: join).children.first { $0.label == "inFlight" }.map { Mirror(reflecting: $0.value).children.count }
        #expect(kept == VideoReassembler.limit)
        #expect(cut.split(fake(0, size: 2_000_000), now: 0).isEmpty)
    }

    @Test func nonsenseNeverCrashes() {
        var rng = SeededRandom(5), cut = VideoPacketizer(stream: 1), join = VideoReassembler(), got = 0
        for n in 0..<1500 {
            for var p in cut.split(fake(n, size: Int.random(in: 1...9000, using: &rng), key: n % 10 == 0), group: Int.random(in: 0...12, using: &rng), now: 0) {
                switch Int.random(in: 0..<6, using: &rng) {
                case 0: for _ in 0..<3 { p[Int.random(in: 0..<PieceHeader.size, using: &rng)] = .random(in: 0...255, using: &rng) }
                case 1: p = p.prefix(Int.random(in: 0...p.count, using: &rng))
                case 2: p += Data(count: Int.random(in: 1...50, using: &rng))
                case 3: p = Data((0..<Int.random(in: 0...1300, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
                default: break
                }
                got += join.add(p, now: Double(n) / 60).count
                _ = join.shouldAsk(now: Double(n) / 60)
                _ = ParameterSets.unpack(p)
                _ = VideoFeedback(p)
            }
        }
        #expect(join.counts.malformed > 500)
    }

    /// What the parity pieces buy, on 9 Mbit/s of 60 frames a second with a keyframe one round trip after each request.
    @Test func parityPaysForItselfUnderRandomLoss() {
        func shown(_ loss: Double, group: Int) -> Double {
            var rng = SeededRandom(9), cut = VideoPacketizer(stream: 1), join = VideoReassembler(), wantsKey = 0, lastKey = 0, got = 0
            let frames = 1200
            var f = fake(0, size: 18_750)
            for n in 0..<frames {
                let now = Double(n) / 60
                f.isKey = n == wantsKey
                if f.isKey { lastKey = n }
                f.time = now + 1; f.back = (n - lastKey) % 2 == 0 && !f.isKey ? 2 : 1
                for p in cut.split(f, group: group, now: now) where Double.random(in: 0..<1, using: &rng) >= loss { got += join.add(p, now: now).count }
                if join.shouldAsk(now: now) { wantsKey = n + 2 }
            }
            return Double(got) / Double(frames)
        }
        for loss in [0.01, 0.02, 0.03] {
            print(String(format: "random loss %.0f%%: pictures shown %.1f%% without parity, %.1f%% with 1 in 10, %.1f%% with 1 in 5",
                         loss * 100, shown(loss, group: 0) * 100, shown(loss, group: 10) * 100, shown(loss, group: 5) * 100))
        }
        #expect(shown(0.01, group: 10) > shown(0.01, group: 0) + 0.2)
        #expect(shown(0.01, group: 5) > 0.98 && shown(0.02, group: 5) > 0.94)
    }

    @Test func framesThatOvertakeEachOtherAreWaitedForOnceThatIsKnown() {
        var cut = VideoPacketizer(stream: 1), join = VideoReassembler(), got = 0, asked = 0
        var late: [Data] = []
        for n in 0..<120 {
            let f = fake(n, key: n == 0 || n == 20), pieces = cut.split(f, now: f.time)
            // Now and then a whole frame arrives just after the next one.
            if n % 10 == 5 { late = pieces; continue }
            for p in pieces + late { got += join.add(p, now: f.time).count }
            late = []
            if n > 20, join.shouldAsk(now: f.time) { asked += 1 }
        }
        #expect(asked == 0 && got > 100)
    }

    @Test func feedbackSurvivesTheTrip() {
        let f = VideoFeedback(needsKey: true, loss: 0.0312, queueDelay: 0.0125, roundTrip: 0.004)
        #expect(VideoFeedback(f.encoded) == f && VideoFeedback(f.encoded + Data([9])) == f)
        #expect(VideoFeedback(VideoFeedback(needsKey: false, loss: 0, queueDelay: 0, roundTrip: nil).encoded)?.roundTrip == nil)
        #expect(VideoFeedback(Data([1, 0])) == nil && VideoFeedback(Data()) == nil)
    }
}
