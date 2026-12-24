import Foundation
import Testing
@testable import GameCore

@Suite struct ProgressTests {
    func round(_ score: Int = 1000, good: Int = 20, streak: Int = 10, day: Int = 0, game: GameKind = .overdrive) -> RoundResult {
        RoundResult(game: game, mode: "classic", modeTitle: "Classic", date: Date(timeIntervalSince1970: 1_790_000_000 + Double(day) * 86400), score: score, seconds: 60, good: good, total: 25, perfect: 5, bestStreak: streak)
    }
    @Test func levelsRecordsAndAchievements() {
        var p = Profile(name: "A")
        let first = p.add(round())
        #expect(!first.isRecord, "a first score is not a broken record"); #expect(first.achievements == ["first"]); #expect(p.level == 1)
        #expect(p.add(round(500)).isRecord == false); #expect(p.add(round(2000)).isRecord); #expect(p.bests["overdrive.classic"] == 2000)
        for d in 0..<60 { _ = p.add(round(day: d)) }
        #expect(p.level > 5); #expect(p.achievements["days5"] != nil); #expect(p.achievements["dodge500"] != nil); #expect(p.recent.count == 40)
        #expect(p.hasTheme("glacier")); #expect((0...1).contains(p.levelProgress))
        #expect(Profile.experience(for: 1) == 0); #expect((1..<50).allSatisfy { Profile.experience(for: $0) < Profile.experience(for: $0 + 1) })
    }
    @Test func dailyChallengeCountsOnce() {
        var p = Profile(name: "A"), done = 0
        for d in 0..<30 { let g = p.add(round(good: 25, streak: 40, day: d)); if g.finishedDaily { done += 1 }; #expect(!p.add(round(good: 25, streak: 40, day: d)).finishedDaily || !g.finishedDaily) }
        #expect(done >= 5); #expect(p.dailyDone.count <= 30)
    }
    @Test func savedAndLoadedUnchangedAndNeverOverwrittenWhenDamaged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), url = dir.appendingPathComponent("players.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        var h = Household(); _ = h.add(round(), seat: 1); h.sit(h.profiles[1].id, seat: 0)
        #expect(h.seats == [h.profiles[1].id, h.profiles[0].id])
        try h.save(url); #expect(Household.load(url) == h)
        try Data("nonsense".utf8).write(to: url); #expect(Household.load(url).profiles.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.contains("damaged") })
    }
    @Test func bestOfThree() {
        var m = Match(); m.finish(winner: 0); m.finish(winner: nil); m.finish(winner: 1); #expect(m.champion == nil); #expect(m.round == 4); m.finish(winner: 1); #expect(m.champion == 1)
        m.finish(winner: 0); #expect(m.champion == 1)
    }
}
