import GameCore
import MotionCore
import Observation
import SwiftUI

/// Songs already played, kept as joint positions so they can be judged again with other hit rules.
@MainActor @Observable
final class Playtests {
    struct Entry: Identifiable, Hashable { var url: URL; var date: Date; var id: URL { url } }
    struct Result: Sendable { var session: PlaySession; var live: [Int: HitReport] }

    /// The song that just ended.
    var latest: Result?
    private(set) var saved: [Entry] = []
    nonisolated static let keep = 10

    nonisolated static var folder: URL { URL.applicationSupportDirectory.appendingPathComponent("Movement/Playtests") }

    init() { refresh() }

    func refresh() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        saved = files.filter { $0.pathExtension == "json" }
            .map { Entry(url: $0, date: (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.date > $1.date }
    }

    func add(_ session: PlaySession, live: [Int: HitReport]) {
        latest = Result(session: session, live: live)
        // Songs played by the puppet are only worth keeping when a test asks for it.
        guard !AppModel.isDemo || UserDefaults.standard.bool(forKey: "keepDemo") else { return }
        write(session, to: Self.folder, date: session.date) { self.refresh() }
    }

    /// Rounds of Overdrive, as joint positions and never pictures.
    func add(_ log: OverdriveLog) {
        guard !AppModel.isDemo || UserDefaults.standard.bool(forKey: "keepDemo") else { return }
        write(log, to: Self.folder.appendingPathComponent("Overdrive"), date: log.date) {}
    }

    private func write<T: Encodable & Sendable>(_ value: T, to folder: URL, date: Date, then: @escaping @MainActor () -> Void) {
        Task.detached(priority: .utility) {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(value).write(to: folder.appendingPathComponent(f.string(from: date) + ".json"), options: .atomic)
            // Only the newest ones stay. Names start with the date.
            let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            for old in files.dropFirst(Self.keep) { try? FileManager.default.removeItem(at: old) }
            await then()
        }
    }

    nonisolated static func load(_ url: URL) async -> Result? {
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(PlaySession.self, from: d) else { return nil }
        return Result(session: s, live: s.replay(s.rules))
    }
}

/// How a song went, orb by orb, and how the same movements score under other hit rules.
struct PlaytestReport: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var shown: Playtests.Result?
    @State private var picked: URL?
    @State private var player = 0
    @State private var comparison: [(rules: HitRules, report: HitReport)] = []

    var body: some View {
        NavigationStack {
            Form {
                if !model.playtests.saved.isEmpty {
                    Section {
                        Picker("Song", selection: $picked) {
                            if model.playtests.latest != nil { Text("The one just played").tag(URL?.none) }
                            else if picked == nil { Text("Choose").tag(URL?.none) }
                            ForEach(model.playtests.saved) { Text($0.date.formatted(date: .abbreviated, time: .shortened)).tag(URL?.some($0.url)) }
                        }
                    }
                }
                if let shown, let report = shown.live[player] { results(shown.session, report) } else {
                    Section { Text("Play a song and its report appears here.").foregroundStyle(.secondary) }
                }
                HitSettings()
            }
            .formStyle(.grouped)
            .navigationTitle("Playtest report")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 620, height: 640)
        #endif
        .task(id: picked) {
            if let picked { shown = await Playtests.load(picked) } else if let latest = model.playtests.latest { shown = latest } else { picked = model.playtests.saved.first?.url }
            player = shown?.session.players.first?.id ?? 0
            await compare()
        }
        .onChange(of: model.hitScale) { Task { await compare() } }
        .onChange(of: model.timingSlack) { Task { await compare() } }
        .onChange(of: player) { Task { await compare() } }
    }

    private func compare() async {
        guard let session = shown?.session else { return }
        var rules = HitRules.presets
        if !rules.contains(model.rules) { rules.append(model.rules) }
        if !rules.contains(session.rules) { rules.insert(session.rules.with(name: "As played") { _ in }, at: 0) }
        let list = rules, id = player
        let done = await Task.detached { list.compactMap { r in session.replay(r)[id].map { (rules: r, report: $0) } } }.value
        if !Task.isCancelled, id == player { comparison = done }
    }

    @ViewBuilder private func results(_ session: PlaySession, _ r: HitReport) -> some View {
        Section {
            if session.players.count > 1 {
                Picker("Player", selection: $player) { ForEach(session.players, id: \.id) { Text("\($0.id + 1)").tag($0.id) } }.pickerStyle(.segmented)
            }
            row("Hits", "\(r.hits) of \(r.total)")
            row("Missed", "\(r.misses)")
            row("Near misses", "\(r.nearMisses)")
            row("Too early or too late", "\(r.timing)")
            row("Tracking lost the hand", "\(r.trackingLosses)")
            row("Probably real hits the game refused", "\(r.suspicious)", r.suspicious > 0 ? .orange : nil)
            row("Average delay, camera to game", String(format: "%.0f ms", session.averageDelay * 1000))
            row("Camera frames judged", String(format: "%.0f a second", session.framesPerSecond))
            if let o = r.typicalOffset {
                row("Usual timing", abs(o) < 0.03 ? "on the beat" : String(format: "%.0f ms %@", abs(o) * 1000, o > 0 ? "late" : "early"))
            }
            if let me = session.players.first(where: { $0.id == player }) {
                row("Your measurements", String(format: "arm %.2f, shoulders %.2f", me.reach.arm, me.reach.shoulder * 2) + (me.reach.height.map { String(format: ", height %.2f", $0) } ?? ""))
            }
        } header: { Text("How it went") } footer: {
            Text("Leaves out the TV's own delay. Distances and measurements are in body lengths, neck to hips.")
        }
        if r.misses > 0 {
            Section("Why lights were missed") { ForEach(r.reasons, id: \.0) { why, n in row(why.text.prefix(1).uppercased() + why.text.dropFirst(), "\(n)") } }
        }
        Section {
            if comparison.isEmpty { ProgressView() }
            ForEach(comparison, id: \.rules.name) { c in
                row(c.rules.name + (c.rules == session.rules ? ", as played" : ""), "\(c.report.hits) of \(c.report.total)", c.rules == session.rules ? Color.accentColor : nil)
            }
        } header: { Text("The same movements, other hit rules") } footer: {
            Text("A higher number is not automatically better: a bigger hitbox also counts sloppier punches.")
        }
        let missed = r.records.filter { !$0.isHit }
        if !missed.isEmpty {
            Section("Every missed light") {
                ForEach(missed, id: \.note) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.1f s, %@ hand: ", m.time, m.side == .left ? "left" : "right") + (m.reason?.text ?? "missed")).foregroundStyle(m.isSuspicious ? .orange : .primary)
                        Text([m.distance.map { String(format: "closest %.2f", $0) } ?? "hand not seen", m.offset.map { String(format: "%+.0f ms", $0 * 1000) },
                              String(format: "speed %.1f", m.speed), String(format: "%.0f%% sure", m.confidence * 100)].compactMap { $0 }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func row(_ name: String, _ value: String, _ color: Color? = nil) -> some View {
        LabeledContent(name) { Text(value).monospacedDigit().foregroundStyle(color ?? .primary) }
    }
}

/// Hitbox size, timing and the debug overlay.
struct HitSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Section {
            LabeledContent("Hitbox size") {
                HStack { Slider(value: $model.hitScale, in: 1...1.6, step: 0.05).labelsHidden(); Text(String(format: "%+.0f%%", (model.hitScale - 1) * 100)).monospacedDigit().frame(width: 52, alignment: .trailing) }
            }
            LabeledContent("Extra time to hit") {
                HStack { Slider(value: $model.timingSlack, in: 0...0.15, step: 0.01).labelsHidden(); Text(String(format: "%.0f ms", model.timingSlack * 1000)).monospacedDigit().frame(width: 52, alignment: .trailing) }
            }
            Toggle("Hit debug overlay", isOn: $model.showsHits)
            if model.hitScale != 1.3 || model.timingSlack != 0 { Button("Back to standard") { model.hitScale = 1.3; model.timingSlack = 0 } }
        } header: { Text("Hit settings") } footer: {
            Text("Used from the next song. Standard is a hitbox 30% bigger than the original. In a game, press D for the overlay.\nThe last \(Playtests.keep) songs are kept on this device as joint positions, never pictures.")
        }
    }
}
