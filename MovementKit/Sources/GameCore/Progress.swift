import Foundation
import MotionCore

public enum GameKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case overdrive, lumen, goal
    public var id: String { rawValue }
    public var title: String { switch self { case .overdrive: "Overdrive"; case .lumen: "Lumen Run"; case .goal: "Goal Rush" } }
}

/// One finished round, whatever the game.
public struct RoundResult: Codable, Sendable, Equatable {
    public var game: GameKind
    public var mode: String
    public var modeTitle: String
    public var date: Date
    public var score: Int
    public var seconds: Double
    /// Things avoided, hit or saved, out of how many.
    public var good: Int
    public var total: Int
    public var perfect: Int
    public var bestStreak: Int
    public var isWin: Bool?
    public init(game: GameKind, mode: String, modeTitle: String, date: Date, score: Int, seconds: Double, good: Int, total: Int, perfect: Int, bestStreak: Int, isWin: Bool? = nil) {
        self.game = game; self.mode = mode; self.modeTitle = modeTitle; self.date = date; self.score = score; self.seconds = seconds
        self.good = good; self.total = total; self.perfect = perfect; self.bestStreak = bestStreak; self.isWin = isWin
    }
    public var key: String { "\(game.rawValue).\(mode)" }
}

public struct Achievement: Sendable, Identifiable, Equatable {
    public var id: String, title: String, detail: String, symbol: String
    let goal: Double
    let value: @Sendable (Profile) -> Double
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    public func progress(_ p: Profile) -> Double { min(1, value(p) / goal) }

    public static let all: [Achievement] = [
        .init(id: "first", title: "First steps", detail: "Finish a round", symbol: "figure.walk", goal: 1) { Double($0.rounds) },
        .init(id: "streak25", title: "In the flow", detail: "25 in a row", symbol: "bolt.fill", goal: 25) { Double($0.bestStreak) },
        .init(id: "streak75", title: "Untouchable", detail: "75 in a row", symbol: "bolt.shield.fill", goal: 75) { Double($0.bestStreak) },
        .init(id: "dodge500", title: "Half a thousand", detail: "Dodge 500 obstacles", symbol: "square.stack.3d.forward.dottedline", goal: 500) { Double($0.goodByGame[GameKind.overdrive.rawValue] ?? 0) },
        .init(id: "orbs1000", title: "Light catcher", detail: "Hit 1,000 orbs", symbol: "circle.hexagongrid.fill", goal: 1000) { Double($0.goodByGame[GameKind.lumen.rawValue] ?? 0) },
        .init(id: "saves300", title: "Safe hands", detail: "Save 300 shots", symbol: "hand.raised.fill", goal: 300) { Double($0.goodByGame[GameKind.goal.rawValue] ?? 0) },
        .init(id: "perfect250", title: "Precision", detail: "250 perfects", symbol: "scope", goal: 250) { Double($0.perfects) },
        .init(id: "hour", title: "Warm muscles", detail: "Play for an hour in total", symbol: "clock.fill", goal: 3600) { $0.seconds },
        .init(id: "days5", title: "Regular", detail: "Play on 5 days", symbol: "calendar", goal: 5) { Double($0.days.count) },
        .init(id: "daily7", title: "Daily habit", detail: "Win 7 daily challenges", symbol: "checkmark.seal.fill", goal: 7) { Double($0.dailyDone.count) },
        .init(id: "win10", title: "Champion", detail: "Win 10 matches", symbol: "trophy.fill", goal: 10) { Double($0.wins) },
        .init(id: "level10", title: "Level 10", detail: "Reach level 10", symbol: "star.circle.fill", goal: 10) { Double($0.level) },
    ]
}

/// One person's progress. Lives only on this device.
public struct Profile: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var color: Int
    public internal(set) var xp = 0
    public internal(set) var rounds = 0, wins = 0, perfects = 0, bestStreak = 0
    public internal(set) var seconds = 0.0
    public internal(set) var goodByGame: [String: Int] = [:], totalByGame: [String: Int] = [:]
    /// Best score for each game and mode.
    public internal(set) var bests: [String: Int] = [:]
    public internal(set) var days: Set<String> = []
    public internal(set) var dailyDone: Set<String> = []
    public internal(set) var achievements: [String: Date] = [:]
    /// The latest rounds, newest first.
    public internal(set) var recent: [RoundResult] = []

    public init(id: UUID = UUID(), name: String, color: Int = 0) { self.id = id; self.name = name; self.color = color }

    /// Level 1 at 0 points of experience, and each level takes a little longer than the one before.
    public static func experience(for level: Int) -> Int { let n = max(0, level - 1); return n * 400 + n * (n - 1) / 2 * 150 }
    public var level: Int { var l = 1; while l < 200, xp >= Self.experience(for: l + 1) { l += 1 }; return l }
    public var levelProgress: Double { let a = Self.experience(for: level), b = Self.experience(for: level + 1); return Double(xp - a) / Double(b - a) }
    public func best(_ game: GameKind) -> Int? { bests.filter { $0.key.hasPrefix(game.rawValue + ".") }.values.max() }

    /// Obstacle themes and the level that opens them.
    public static let themes: [(id: String, level: Int)] = [("neon", 1), ("glacier", 3), ("ember", 5), ("gold", 9)]
    public func hasTheme(_ id: String) -> Bool { Self.themes.first { $0.id == id }.map { level >= $0.level } ?? false }

    public struct Gain: Sendable, Equatable {
        public var xp = 0, levels = 0
        public var isRecord = false
        public var achievements: [String] = []
        public var themes: [String] = []
        public var finishedDaily = false
        public init() {}
    }

    /// Adds a finished round. Playing longer and better gives more; standing around gives nothing.
    public mutating func add(_ r: RoundResult, calendar: Calendar = .current) -> Gain {
        var g = Gain()
        let before = level
        rounds += 1; perfects += r.perfect; bestStreak = max(bestStreak, r.bestStreak); seconds += r.seconds
        goodByGame[r.game.rawValue, default: 0] += r.good; totalByGame[r.game.rawValue, default: 0] += r.total
        if r.isWin == true { wins += 1 }
        let day = DailyChallenge.day(r.date, calendar: calendar)
        days.insert(day)
        g.xp = r.good * 5 + r.perfect * 3 + r.bestStreak * 2 + (r.isWin == true ? 60 : 0)
        if r.score > 0, r.score > bests[r.key] ?? 0 { g.isRecord = bests[r.key] != nil; bests[r.key] = r.score }
        let daily = DailyChallenge(date: r.date, calendar: calendar)
        if !dailyDone.contains(day), daily.isMet(by: r) { dailyDone.insert(day); g.finishedDaily = true; g.xp += 200 }
        xp += g.xp
        recent.insert(r, at: 0); if recent.count > 40 { recent.removeLast(recent.count - 40) }
        g.levels = level - before
        g.themes = Self.themes.filter { $0.level > before && $0.level <= level }.map(\.id)
        for a in Achievement.all where achievements[a.id] == nil && a.progress(self) >= 1 { achievements[a.id] = r.date; g.achievements.append(a.id) }
        return g
    }
}

/// The same small goal for everyone on a given day.
public struct DailyChallenge: Sendable, Equatable {
    public var id: String, game: GameKind, text: String
    private var rule: Rule
    private enum Rule: Equatable, Sendable { case streak(Int), good(Int), perfect(Int), share(Double, atLeast: Int) }

    public static func day(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d); return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
    public init(date: Date, calendar: Calendar = .current) {
        id = Self.day(date, calendar: calendar)
        var rng = SeededRandom(id.utf8.reduce(UInt64(7)) { $0 &* 131 &+ UInt64($1) })
        switch Int.random(in: 0..<6, using: &rng) {
        case 0: game = .overdrive; rule = .streak(20); text = "Dodge 20 in a row in Overdrive"
        case 1: game = .overdrive; rule = .good(35); text = "Dodge 35 obstacles in one round of Overdrive"
        case 2: game = .overdrive; rule = .perfect(15); text = "Get 15 perfect dodges in one round of Overdrive"
        case 3: game = .lumen; rule = .streak(30); text = "Hit 30 in a row in Lumen Run"
        case 4: game = .lumen; rule = .share(0.9, atLeast: 40); text = "Hit 90% of a song in Lumen Run"
        default: game = .overdrive; rule = .share(0.85, atLeast: 25); text = "Dodge 85% of at least 25 obstacles in Overdrive"
        }
    }
    public func isMet(by r: RoundResult) -> Bool {
        guard r.game == game else { return false }
        switch rule {
        case let .streak(n): return r.bestStreak >= n
        case let .good(n): return r.good >= n
        case let .perfect(n): return r.perfect >= n
        case let .share(s, n): return r.total >= n && Double(r.good) >= s * Double(r.total)
        }
    }
}

/// Everybody on this device, saved as one file.
public struct Household: Codable, Sendable, Equatable {
    public var profiles: [Profile]
    /// Who stands left and who stands right.
    public var seats: [UUID]
    public init() { let a = Profile(name: "Player 1", color: 0), b = Profile(name: "Player 2", color: 1); profiles = [a, b]; seats = [a.id, b.id] }

    public func profile(_ seat: Int) -> Profile { profiles.first { seats.indices.contains(seat) && $0.id == seats[seat] } ?? profiles[min(seat, profiles.count - 1)] }
    /// Nobody can sit in both seats.
    public mutating func sit(_ id: UUID, seat: Int) {
        guard seats.indices.contains(seat), profiles.contains(where: { $0.id == id }) else { return }
        if let other = seats.firstIndex(of: id), other != seat { seats[other] = seats[seat] }
        seats[seat] = id
    }
    public mutating func rename(_ id: UUID, _ name: String) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(16))
        if !clean.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) { profiles[i].name = clean }
    }
    /// A new person takes the seat.
    public mutating func addPlayer(seat: Int) {
        let p = Profile(name: "Player \(profiles.count + 1)", color: profiles.count); profiles.append(p); seats[seat] = p.id
    }
    public mutating func add(_ r: RoundResult, seat: Int) -> Profile.Gain {
        let id = profile(seat).id
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return .init() }
        return profiles[i].add(r)
    }
    /// Highest scores in one mode, best first.
    public func leaderboard(_ key: String) -> [(name: String, score: Int)] { profiles.compactMap { p in p.bests[key].map { (p.name, $0) } }.sorted { $0.1 > $1.1 } }

    public static func load(_ url: URL) -> Household {
        guard let d = try? Data(contentsOf: url) else { return Household() }
        if let h = try? JSONDecoder().decode(Household.self, from: d), h.profiles.count >= 2, h.seats.count == 2 { return h }
        // Unreadable: keep the file for later instead of writing over somebody's progress.
        try? FileManager.default.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json"))
        return Household()
    }
    public func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// Best of three between two players.
public struct Match: Sendable, Equatable {
    public private(set) var wins: [Int: Int] = [:]
    public private(set) var round = 1
    public let needed: Int
    public init(needed: Int = 2) { self.needed = needed }
    public var champion: Int? { wins.first { $0.value >= needed }?.key }
    /// A tie is played again and counts for nobody.
    public mutating func finish(winner: Int?) { if champion == nil { if let winner { wins[winner, default: 0] += 1 }; if champion == nil { round += 1 } } }
}
