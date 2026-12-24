import GameRender
import MotionCapture
import MotionCore
import Observation
import SwiftUI

/// Flashes the game's screen and watches it with the camera. No app can ask a TV how late it is, so this looks.
@MainActor @Observable
final class DelayTest {
    enum Step: Equatable { case aim, running, found(FlashTest.Result), unclear }
    private(set) var step = Step.aim
    @ObservationIgnored private var planned: [Double] = []
    @ObservationIgnored private var drawn: [Int: Double] = [:]
    @ObservationIgnored private var light: [(time: Double, value: Double)] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    func reset() { task?.cancel(); task = nil; step = .aim; planned = []; drawn = [:]; light = [] }

    func start() {
        reset()
        let from = hostTime() + 0.5
        planned = FlashTest.schedule(seed: .random(in: 0 ... .max)).map { $0 + from }
        step = .running
        let end = planned.last! + 1.2 - hostTime()
        task = Task {
            try? await Task.sleep(for: .seconds(end))
            guard !Task.isCancelled else { return }
            #if DEBUG
            print("FLASH drawn \(drawn.count) of \(planned.count), \(light.count) frames, light \(light.map(\.value).min() ?? -1)...\(light.map(\.value).max() ?? -1)")
            #endif
            step = FlashTest.measure(flashes: drawn.sorted { $0.key < $1.key }.map(\.value), light: light).map { .found($0) } ?? .unclear
            #if DEBUG
            print("FLASH \(step)"); fflush(stdout)
            #endif
        }
    }

    func isLit(at t: Double) -> Bool { planned.contains { t >= $0 && t < $0 + FlashTest.flashLength } }

    /// The moment a flash is really drawn counts, not when it was planned.
    func drew(at t: Double) {
        guard step == .running, let i = planned.lastIndex(where: { t >= $0 && t < $0 + FlashTest.flashLength }), drawn[i] == nil else { return }
        drawn[i] = t
    }
    func see(_ f: TrackingFrame) { if step == .running { light.append((f.time, f.light)) } }
}

struct FlashView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        TimelineView(.animation) { timeline in
            // Used inside the canvas, or SwiftUI sees nothing new to draw.
            let tick = timeline.date
            Canvas { g, size in
                _ = tick
                let now = hostTime(), lit = model.delayTest.isLit(at: now)
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(lit ? .white : .black))
                if lit { model.delayTest.drew(at: now) }
            }
        }
        .ignoresSafeArea()
    }
}

struct DelayTestView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            // Without a screen of its own, the test has to flash this one, which AirPlay or a mirrored cable copies to the TV.
            if model.delayTest.step == .running, !model.hasExternalDisplay { FlashView() } else {
                TrackingPreview()
                VStack(spacing: 12) {
                    Spacer()
                    content.multilineTextAlignment(.center)
                }
                .frame(maxWidth: 560).padding(28)
            }
            Button("Close", systemImage: "xmark") { model.goHome() }
                .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large).keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding()
        }
    }

    @ViewBuilder private var content: some View {
        Group {
            switch model.delayTest.step {
            case .aim:
                Text("Measure your TV's delay").font(.title.bold())
                Text("Point the camera at the TV so the screen fills most of the picture, and keep it still. The screen flashes white about once a second for 10 seconds. Skip this if flashing lights affect you.")
                Button("Start") { model.delayTest.start() }.prominent().keyboardShortcut(.defaultAction)
            case .running:
                Text("Watching the TV flash").font(.title2.bold())
            case let .found(r):
                Text("\(Int((r.delay * 1000).rounded())) ms").font(.system(size: 54, weight: .heavy, design: .rounded))
                Text("From drawing a flash to the camera seeing it, give or take \(max(1, Int((r.spread * 1000).rounded()))) ms. \(r.seen) of \(r.shown) flashes seen.\(AppModel.isDemo ? " Demo puppet, not a real TV." : "")")
                HStack {
                    Button("Measure again") { model.delayTest.start() }
                    Button("Use this") { model.setDelay(r.delay, measured: true); model.goHome() }.prominent().keyboardShortcut(.defaultAction)
                }
            case .unclear:
                Text("The camera couldn't see the flashes clearly").font(.title2.bold())
                Text("Move it closer so the TV fills most of the picture, dim the room lights, and make sure the game is on the TV.")
                Button("Try again") { model.delayTest.start() }.prominent()
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
    }
}

/// What belongs on the TV right now. Used by the full-screen window on the Mac and by the iPhone's external display.
struct GameScreen: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        switch model.screen {
        case .delayTest: FlashView()
        case .benchmark: BenchmarkPrompt()
        default: LumenView(waitingText: "Getting ready", onDraw: { model.drawn(capturedAt: $0.capturedAt, readyAt: $0.sentAt) }, debug: model.showsHits ? { model.hitDebug() } : nil) { model.current() }
        }
    }
}
