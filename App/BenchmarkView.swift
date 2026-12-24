import AVFoundation
import GameRender
import MotionCapture
import MotionCore
import Observation
import SwiftUI

/// The guided test: films a person following prompts, then marks every detector on that same film.
@MainActor @Observable
final class BenchmarkRun {
    enum Step: Equatable { case setup, getReady(BenchmarkStage, Int), recording(BenchmarkStage), analysing(String, Double), done }

    private(set) var step = Step.setup
    var chosen = Set(BenchmarkStage.allCases.filter { $0.players == 1 })
    var keepsVideo = false
    private(set) var prompt = ""
    private(set) var results: [BenchmarkSummary] = []
    private(set) var isReal = false
    private(set) var folder: URL?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let voice = AVSpeechSynthesizer()

    private final class Tape: @unchecked Sendable {
        private let lock = NSLock(); private var _recorder: ClipRecorder?; private var _first: Double?
        var recorder: ClipRecorder? { lock.withLock { _recorder } }
        var first: Double? { lock.withLock { _first } }
        func add(_ b: CVPixelBuffer, _ t: Double) {
            lock.withLock {
                if _recorder == nil { _recorder = try? ClipRecorder(width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b)); _first = t }
                _recorder?.add(b, time: t)
            }
        }
    }

    func reset() { task?.cancel(); task = nil; step = .setup; prompt = "" }
    func cancel(_ model: AppModel) {
        guard task != nil else { return }
        reset()
        voice.stopSpeaking(at: .immediate)
        model.engine.onCameraFrame = nil; model.engine.setDetecting(true)
    }

    static func words(_ m: BenchmarkMove) -> String {
        switch m {
        case let .strike(s): s == .left ? "Left" : "Right"
        case .jump: "Jump"
        case .squat: "Squat"
        case let .lean(s): s == .left ? "Lean left" : "Lean right"
        case .leave: "Walk out"
        case .comeBack: "Come back"
        case .swapPlaces: "Swap places"
        case let .hold(t): t
        }
    }

    private func say(_ s: String) {
        guard !Sound.isMuted else { return }
        let u = AVSpeechUtterance(string: s)
        voice.stopSpeaking(at: .immediate)
        voice.speak(u)
    }

    func start(_ model: AppModel) {
        let stages = BenchmarkStage.allCases.filter(chosen.contains)
        guard !stages.isEmpty else { return }
        results = []; folder = nil; isReal = !AppModel.isDemo
        task = Task {
            var clips: [(stage: BenchmarkStage, url: URL)] = []
            defer { if !keepsVideo { for c in clips { try? FileManager.default.removeItem(at: c.url) } } }
            do {
                model.engine.setDetecting(false)
                model.startCamera()
                // The puppet needs no rest between stages.
                for (n, stage) in stages.enumerated() {
                    let wait = AppModel.isDemo ? 2 : n == 0 ? 12 : 8
                    say("\(stage.title). \(stage.instructions)")
                    for s in stride(from: wait, to: 0, by: -1) { step = .getReady(stage, s); try await Task.sleep(for: .seconds(1)) }
                    prompt = "Stand still"; step = .recording(stage)
                    let tape = Tape()
                    if !AppModel.isDemo {
                        model.engine.onCameraFrame = { tape.add($0, $1) }
                        let limit = hostTime() + 5
                        while tape.first == nil { try await Task.sleep(for: .milliseconds(10)); if hostTime() > limit { throw Failure.noFrames } }
                    }
                    // Prompts are timed from the first frame, because that is what the marking counts from.
                    let from = tape.first ?? hostTime()
                    for c in stage.cues {
                        try await Task.sleep(for: .seconds(max(0, from + c.time - hostTime())))
                        prompt = Self.words(c.move); say(prompt)
                    }
                    try await Task.sleep(for: .seconds(max(0, from + stage.duration - hostTime())))
                    model.engine.onCameraFrame = nil
                    if let r = tape.recorder { clips.append((stage, r.url)); try await r.finish() }
                    prompt = ""
                }
                say("All done. You can relax.")
                model.stopCamera()
                model.engine.setDetecting(true)
                step = .analysing("", 0)
                if AppModel.isDemo {
                    results = [BenchmarkSummary(detector: "Demo puppet", stages: stages.map { Benchmark.score($0, frames: BenchmarkPuppet.perform($0)) })]
                } else {
                    let films = clips
                    let out = try await Task.detached(priority: .userInitiated) {
                        try await DetectorComparison.benchmark(clips: films, detectors: AppModel.DetectorChoice.allCases.map { try $0.make() }) { name, p in
                            Task { @MainActor in if case .analysing = self.step { self.step = .analysing(name, p) } }
                        }
                    }.value
                    try Task.checkCancellation()
                    results = out.summaries
                    try store(out.traces, clips)
                }
                step = .done
            } catch is CancellationError {
                model.engine.onCameraFrame = nil; model.engine.setDetecting(true)
            } catch {
                model.engine.onCameraFrame = nil; model.engine.setDetecting(true); model.stopCamera()
                model.problem = "The benchmark stopped: \((error as? Failure)?.text ?? error.localizedDescription)"
                step = .setup
            }
            if !Task.isCancelled { task = nil }
        }
    }

    private enum Failure: Error { case noFrames; var text: String { "no pictures arrived from the camera." } }

    private func store(_ traces: [BenchmarkTrace], _ clips: [(stage: BenchmarkStage, url: URL)]) throws {
        let name = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")
        let to = URL.applicationSupportDirectory.appending(path: "Movement/Benchmarks/\(name)")
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        try JSONEncoder().encode(results).write(to: to.appending(path: "results.json"))
        try JSONEncoder().encode(traces).write(to: to.appending(path: "joints.json"))
        try Data(report.utf8).write(to: to.appending(path: "results.txt"))
        if keepsVideo { for c in clips { try? FileManager.default.moveItem(at: c.url, to: to.appending(path: "\(c.stage.rawValue).mov")) } }
        folder = to
    }

    var best: BenchmarkSummary? { isReal ? BenchmarkSummary.best(results) : nil }

    var report: String {
        "Movement tracking benchmark, \(isReal ? "real person, " + ComparisonRun.device : "DEMO PUPPET, not a measurement")\n" + results.map { d in
            String(format: "\n%@: %d of %d moves right, %d extra, %.1f ms median\n", d.detector, d.right, d.asked, d.extra, d.inferenceMedian) + d.stages.map { s in
                String(format: "  %@: %d/%d, %d extra, tracked %.0f%%, wrists seen %.0f%%, jitter %@ raw %@ tracked%@", s.stage.title, s.right, s.asked, s.extra,
                       s.tracked * 100, s.wristsSeen * 100, s.rawJitter.map { String(format: "%.1f", $0) } ?? "-", s.trackedJitter.map { String(format: "%.1f", $0) } ?? "-",
                       s.returnTimes.isEmpty ? "" : ", found again after " + s.returnTimes.map { String(format: "%.1f s", $0) }.joined(separator: ", ")) + (s.isCalibrated ? "" : ", NOT CALIBRATED")
            }.joined(separator: "\n")
        }.joined(separator: "\n") + "\n"
    }
}

/// Big enough to read from across the room. Also what the TV shows.
struct BenchmarkPrompt: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let run = model.benchmark
        VStack(spacing: 20) {
            switch run.step {
            case let .getReady(stage, s):
                Text(stage.title).font(.system(size: 64, weight: .heavy, design: .rounded))
                Text(stage.instructions).font(.title).multilineTextAlignment(.center).frame(maxWidth: 800)
                Text("\(s)").font(.system(size: 90, weight: .heavy, design: .rounded)).monospacedDigit().foregroundStyle(Palette.move)
            case .recording:
                Text(run.prompt).font(.system(size: 130, weight: .heavy, design: .rounded)).minimumScaleFactor(0.3).multilineTextAlignment(.center)
                    .foregroundStyle(run.prompt == "Left" ? Palette.left : run.prompt == "Right" ? Palette.right : Palette.ink).id(run.prompt)
            case let .analysing(name, p):
                Text("Checking the recordings").font(.largeTitle.bold())
                ProgressView(value: p) { Text(name) }.frame(width: 360)
            case .setup: Text("Tracking benchmark").font(.largeTitle.bold())
            case .done: Text("Done. Results are on the other screen.").font(.largeTitle.bold())
            }
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.night).ignoresSafeArea()
    }
}

struct BenchmarkView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var run = model.benchmark
        ZStack {
            switch run.step {
            case .setup: setup(run)
            case .done: results(run)
            case .analysing: BenchmarkPrompt()
            default:
                if model.hasExternalDisplay { TrackingPreview() } else {
                    BenchmarkPrompt()
                    TrackingPreview().frame(width: 256, height: 144).clipShape(.rect(cornerRadius: 12))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(20)
                }
            }
            Button("Close", systemImage: "xmark") { model.goHome() }
                .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large).keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding()
        }
        .background(Palette.night.ignoresSafeArea())
    }

    private func setup(_ run: BenchmarkRun) -> some View {
        @Bindable var run = run
        let seconds = BenchmarkStage.allCases.filter(run.chosen.contains).map { $0.duration + 8 }.reduce(4, +)
        return HStack(alignment: .top, spacing: 36) {
            ScrollView { VStack(alignment: .leading, spacing: 14) {
                Text("Tracking benchmark").font(.largeTitle.bold())
                Text("The camera films you while you follow spoken prompts. Then Apple Vision and both MediaPipe models are marked on exactly the same film.")
                Text("Stand 2 to 3 metres back with your whole body in view, in the light you normally play in. Films stay on this device and are deleted afterwards. Joint positions are kept, so tracking can be tuned on real movement.")
                    .foregroundStyle(.secondary)
                Button("Start") { run.start(model) }.prominent().disabled(run.chosen.isEmpty || !canFilm).keyboardShortcut(.defaultAction)
                Text(canFilm ? "About \(Int((seconds / 60).rounded(.up))) minutes, then a few minutes to check the recordings.\(AppModel.isDemo ? " Demo puppet: results only show that the marking works." : "")"
                     : "In this mode the iPhone has the camera, so run the benchmark in the app on the iPhone.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(BenchmarkStage.allCases) { s in
                        Toggle(isOn: Binding(get: { run.chosen.contains(s) }, set: { if $0 { run.chosen.insert(s) } else { run.chosen.remove(s) } })) {
                            VStack(alignment: .leading) { Text(s.title); if s.players > 1 { Text("Needs a second person").font(.caption).foregroundStyle(.secondary) } }
                        }
                    }
                    Divider()
                    Toggle("Keep the films", isOn: $run.keepsVideo)
                }
            }.frame(width: 260)
        }
        .scrollBounceBehavior(.basedOnSize)
        #if os(macOS)
        .padding(48)
        #else
        .padding(.top, 16).padding(.trailing, 72)
        #endif
        .frame(maxWidth: 980)
    }

    private var canFilm: Bool { !(PlayMode.available.first == .macStandalone && model.mode == .phoneController) }

    private func results(_ run: BenchmarkRun) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Results").font(.largeTitle.bold())
                if !run.isReal { Text("Demo puppet. This only shows that the marking works.").foregroundStyle(Palette.move) }
                if let b = run.best {
                    HStack {
                        Text("\(b.detector) did best for you.").font(.title3)
                        if let c = AppModel.DetectorChoice(rawValue: b.detector) {
                            if model.detectorChoice == c { Text("It's already in use.").foregroundStyle(.secondary) } else {
                                Button("Use \(b.detector)") { model.switchDetector(c) }.prominent()
                            }
                        }
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 9) {
                    GridRow { Text(""); ForEach(run.results) { Text($0.detector).bold() } }
                    GridRow {
                        Text("All moves").bold()
                        ForEach(run.results) { Text("\($0.right) of \($0.asked), \($0.extra) extra").bold() }
                    }
                    Divider()
                    ForEach(run.results.first?.stages.map(\.stage) ?? [], id: \.self) { stage in
                        GridRow {
                            Text(stage.title)
                            ForEach(run.results) { d in if let s = d.stages.first(where: { $0.stage == stage }) { cell(s) } }
                        }
                    }
                    Divider()
                    GridRow { Text("Time per frame"); ForEach(run.results) { Text(String(format: "%.1f ms", $0.inferenceMedian)) } }
                }.monospacedDigit()
                Text("\"Extra\" counts moves nobody asked for, which would be false hits in the game. One or two moves of difference is within luck.").font(.callout).foregroundStyle(.secondary)
                HStack {
                    ShareLink("Share results", item: run.report)
                    #if os(macOS)
                    if let f = run.folder { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
                    #endif
                    Button("Run again") { run.reset() }
                }
            }.padding(40).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func cell(_ s: BenchmarkScore) -> some View {
        VStack(alignment: .leading) {
            if !s.isCalibrated { Text("Couldn't see you clearly").foregroundStyle(Palette.right) } else if s.asked == 0 {
                Text("\(s.extra) false moves, jitter \(s.trackedJitter.map { String(format: "%.1f", $0) } ?? "–")")
            } else { Text("\(s.right) of \(s.asked), \(s.extra) extra") }
            Text(detail(s)).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func detail(_ s: BenchmarkScore) -> String {
        if let t = s.returnTimes.max() { return String(format: "back within %.1f s of the prompt", t) }
        return "wrists seen \(Int((s.wristsSeen * 100).rounded()))% of the time"
    }
}
