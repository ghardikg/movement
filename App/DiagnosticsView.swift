import AVFoundation
import GameRender
import MotionCapture
import MotionCore
import SwiftUI

/// Camera picture with the skeleton on top: hollow dots are raw detections, solid dots are tracked joints.
struct TrackingPreview: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let aspect = model.frame?.aspect ?? 16.0 / 9
        ZStack {
            Color.black
            ZStack {
                // The very pictures the bodies were found in, so the dots cannot run ahead of the person.
                LiveStage(key: "preview", quality: .performance) { model.plainPicture() }
                Canvas { g, size in
                    guard let f = model.frame else { return }
                    defer { if model.screen == .diagnostics, !model.hasExternalDisplay { model.drawnPreview(f) } }
                    let k = size.height
                    func at(_ v: Vec) -> CGPoint { CGPoint(x: v.x * k, y: v.y * k) }
                    for raw in f.raw {
                        for j in Joint.allCases {
                            guard let s = raw.joints[j] else { continue }
                            let c = at(s.position)
                            g.stroke(Path(ellipseIn: CGRect(x: c.x - 6, y: c.y - 6, width: 12, height: 12)), with: .color(.white.opacity(0.35 + 0.4 * s.confidence)), lineWidth: 1)
                        }
                    }
                    for p in f.players where p.isVisible {
                        for (a, b) in Joint.bones {
                            guard let ja = p.joints[a], let jb = p.joints[b] else { continue }
                            var line = Path(); line.move(to: at(ja.position)); line.addLine(to: at(jb.position))
                            g.stroke(line, with: .color(Self.color(min(ja.confidence, jb.confidence))), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: ja.isInferred || jb.isInferred ? [4, 6] : []))
                        }
                        for j in Joint.allCases {
                            guard let s = p.joints[j] else { continue }
                            let c = at(s.position), r = 3 + 4 * s.confidence
                            g.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(Self.color(s.confidence)))
                        }
                        if let n = p.position(.nose) {
                            g.draw(Text("Player \(p.id + 1)").font(.caption.bold()).foregroundStyle(.white), at: CGPoint(x: n.x * k, y: n.y * k - 34))
                        }
                    }
                }
            }
            .aspectRatio(aspect, contentMode: .fit)
        }
        .ignoresSafeArea()
    }

    /// Red through amber to green as confidence rises.
    static func color(_ c: Double) -> Color { Color(hue: 0.36 * min(max(c, 0), 1), saturation: 0.75, brightness: 0.95) }
}

/// The live camera, always as a mirror so it matches the skeleton.
struct CameraPreview {
    let session: AVCaptureSession

    static func mirror(_ layer: AVCaptureVideoPreviewLayer) {
        guard let c = layer.connection else { return }
        c.automaticallyAdjustsVideoMirroring = false
        if c.isVideoMirroringSupported { c.isVideoMirrored = true }
    }
}

#if os(macOS)
extension CameraPreview: NSViewRepresentable {
    final class PreviewView: NSView {
        let preview = AVCaptureVideoPreviewLayer()
        override func layout() { super.layout(); preview.frame = bounds; CameraPreview.mirror(preview) }
    }

    func makeNSView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.wantsLayer = true
        v.preview.session = session
        v.preview.videoGravity = .resizeAspect
        v.layer?.addSublayer(v.preview)
        return v
    }
    func updateNSView(_ v: PreviewView, context: Context) { v.needsLayout = true }
}
#else
extension CameraPreview: UIViewRepresentable {
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            CameraPreview.mirror(preview)
            let angle: CGFloat = window?.windowScene?.effectiveGeometry.interfaceOrientation == .landscapeLeft ? 180 : 0
            if let c = preview.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ v: PreviewView, context: Context) { v.setNeedsLayout() }
}
#endif

struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var comparison = ComparisonRun()

    var body: some View {
        HStack(spacing: 0) {
            TrackingPreview()
                .overlay(alignment: .topLeading) {
                    Button("Close", systemImage: "xmark") { comparison.cancel(model); model.goHome() }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large).padding()
                }
            panel.frame(width: 340).background(Palette.night)
        }
    }

    private var panel: some View {
        let r = model.panelFrame?.report ?? TrackingReport()
        return PanelContainer {
            Section {
                Picker("Detector", selection: Binding(get: { model.detectorChoice }, set: { model.switchDetector($0) })) {
                    ForEach(AppModel.DetectorChoice.allCases) { Text($0.rawValue).tag($0) }
                }
                #if os(iOS)
                Picker("Lens", selection: Binding(get: { model.lens }, set: { model.switchLens($0) })) { ForEach(CameraSource.lenses(), id: \.self) { Text($0.name).tag($0) } }
                #endif
            } footer: { Text(model.cameraSummary).fixedSize(horizontal: false, vertical: true) }

            Section {
                row("Frame rate", String(format: "%.0f fps", r.framesPerSecond))
                row("Dropped frames", "\(r.droppedFrames)")
            } header: { Text("Speed") }

            LatencySection()

            Section {
                row("Jitter, raw", jitter(r.rawJitter))
                row("Jitter, tracked", jitter(r.trackedJitter))
                row("Joints filled in", String(format: "%.1f%%", r.inferredShare * 100))
            } header: { Text("Steadiness") } footer: { Text("Wobble while standing still, in thousandths of your torso length.").fixedSize(horizontal: false, vertical: true) }

            Section("Recovery") {
                row("Times lost", "\(r.losses)")
                row("Times found again", "\(r.recoveries)")
                row("Time to find you", r.recoveryMedian.map { String(format: "%.2f s, slowest %.2f s", $0, r.recoveryWorst ?? $0) } ?? "–")
            }

            Section("Calibration") {
                ForEach(model.panelFrame?.players ?? []) { p in
                    let c = model.calibration[p.id] ?? 0
                    if c < 1 { LabeledContent("Player \(p.id + 1)") { ProgressView(value: c).frame(width: 120) } } else {
                        row("Player \(p.id + 1)", move(model.panelStates[p.id]))
                    }
                }
                Button("Calibrate again") { model.calibrate() }
            }

            Section {
                ForEach(Joint.allCases, id: \.self) { j in
                    let s = model.panelFrame?.players.first?.joints[j]
                    HStack {
                        Text(name(j)).font(.caption)
                        Spacer()
                        ProgressView(value: min(max(s?.confidence ?? 0, 0), 1)).tint(TrackingPreview.color(s?.confidence ?? 0)).frame(width: 110)
                        Text(s.map { String(format: "%.2f", $0.confidence) } ?? "–").font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
                    }
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                }
            } header: { Text("Joint confidence, player 1") }

            Section {
                if comparison.isBusy { ProgressView(value: comparison.progress) { Text(comparison.stage) } } else {
                    Button("Record 8 seconds and compare") { comparison.start(model) }.disabled(AppModel.isDemo)
                }
                ForEach(comparison.results) { d in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(d.name).font(.subheadline.bold())
                        Text(String(format: "%.1f ms, slowest 5%% %.1f ms", d.medianMs, d.worstMs))
                        Text(String(format: "Body found %.0f%%, wrists seen %.0f%%", d.found * 100, d.wrists * 100))
                        Text("Jitter \(jitter(d.rawJitter)) raw, \(jitter(d.trackedJitter)) tracked. Lost \(d.losses) times.")
                    }.font(.caption)
                }
                if !comparison.results.isEmpty { ShareLink("Share results", item: comparison.text) }
            } header: { Text("Compare detectors") } footer: {
                Text(AppModel.isDemo ? "Needs a real camera." : "Every detector gets the same recording, on this \(Self.device). The recording is deleted afterwards.").fixedSize(horizontal: false, vertical: true)
            }
        }
        .scrollContentBackground(.hidden)
    }

    #if os(macOS)
    private static let device = "Mac"
    #else
    private static let device = "iPhone"
    #endif

    private func row(_ a: String, _ b: String) -> some View { LabeledContent(a) { Text(b).monospacedDigit() }.font(.callout) }
    private func jitter(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "–" }
    private func move(_ s: BodyState?) -> String {
        guard let s else { return "Ready" }
        if s.isJumping { return "Jumping" }
        if s.isDucking { return "Ducking" }
        if abs(s.shift) > 0.32 { return s.shift > 0 ? "Leaning right" : "Leaning left" }
        return s.handsUp ? "Hands up" : "Standing"
    }
    private func name(_ j: Joint) -> String {
        "\(j)".replacing(/([A-Z])/) { " " + $0.1.lowercased() }.capitalized
    }
}

/// Records a clip, then runs all detectors over it, one after another.
@MainActor @Observable
final class ComparisonRun {
    private(set) var isBusy = false
    private(set) var stage = ""
    private(set) var progress = 0.0
    private(set) var results: [DetectorResult] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    static let device: String = {
        #if os(macOS)
        let key = "hw.model"
        #else
        let key = "hw.machine"
        #endif
        var size = 0
        sysctlbyname(key, nil, &size, nil, 0)
        var name = [UInt8](repeating: 0, count: size)
        sysctlbyname(key, &name, &size, nil, 0)
        return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
    }()

    var text: String {
        return "Detector comparison, measured on \(Self.device), \(ProcessInfo.processInfo.operatingSystemVersionString)\n" + results.map {
            String(format: "%@: %d frames, %.1f ms median, %.1f ms 95%%, body found %.1f%%, wrists seen %.1f%%, jitter raw %.1f tracked %.1f, lost %d times",
                   $0.name, $0.frames, $0.medianMs, $0.worstMs, $0.found * 100, $0.wrists * 100, $0.rawJitter ?? .nan, $0.trackedJitter ?? .nan, $0.losses)
        }.joined(separator: "\n")
    }

    /// Box so the camera queue can own the recorder.
    private final class Tape: @unchecked Sendable { var recorder: ClipRecorder? }

    func start(_ model: AppModel) {
        isBusy = true; results = []; stage = "Move around: swing, jump, duck, step out and back"; progress = 0
        task = Task {
            let tape = Tape()
            defer { isBusy = false; tape.recorder.map { try? FileManager.default.removeItem(at: $0.url) } }
            do {
                model.engine.onCameraFrame = { buffer, time in
                    if tape.recorder == nil { tape.recorder = try? ClipRecorder(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)) }
                    tape.recorder?.add(buffer, time: time)
                }
                defer { model.engine.onCameraFrame = nil }
                for i in 0..<80 { try await Task.sleep(for: .milliseconds(100)); progress = Double(i) / 80 }
                model.engine.onCameraFrame = nil
                // The live detector must not compete for the chip while the others are timed.
                model.engine.camera.stop()
                try await Task.sleep(for: .milliseconds(300))
                guard let recorder = tape.recorder else { model.problem = "No camera frames arrived to record."; return }
                try await recorder.finish()
                stage = "Running each detector"; progress = 0
                let url = recorder.url
                results = try await Task.detached(priority: .userInitiated) {
                    try await DetectorComparison.run(clip: url, detectors: AppModel.DetectorChoice.allCases.map { try $0.make() }) { p in
                        Task { @MainActor in self.progress = p }
                    }
                }.value
            } catch is CancellationError { return } catch { model.problem = "The comparison failed: \(error.localizedDescription)" }
            if model.screen == .diagnostics { model.openDiagnostics() }
        }
    }

    func cancel(_ model: AppModel) { task?.cancel(); model.engine.onCameraFrame = nil }
}

/// Every stage timed on its own, and an honest gap where nothing can be timed.
struct LatencySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 0.5)) { t in
                let _ = t.date
                let now = hostTime()
                VStack(spacing: 7) {
                    ForEach(LatencyStage.allCases, id: \.self) { s in
                        if s != .network || isRemote { line(s.name, model.latency.timing(s, at: now), bold: s == .total) }
                    }
                    HStack {
                        Text("TV").foregroundStyle(model.isDelayMeasured ? .primary : .secondary)
                        Spacer()
                        Text(tv).foregroundStyle(model.isDelayMeasured ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.move))
                    }
                    #if os(macOS)
                    if isRemote {
                        let q = model.remote.quality
                        HStack { Text("Lost packets"); Spacer(); Text(String(format: "%.1f%%", q.lost * 100)) }
                        HStack { Text("Clock match"); Spacer(); Text(q.clockError.map { String(format: "within %.1f ms", $0) } ?? "–") }
                        let v = model.remote.video
                        if v.height > 0 {
                            HStack { Text("Picture"); Spacer(); Text(String(format: "%d×%d, %.0f fps, %.1f Mbit/s", v.width, v.height, v.framesPerSecond, v.megabits)) }
                            HStack { Text("Pictures lost, repaired"); Spacer(); Text("\(v.lost), \(v.repaired)") }
                        }
                    }
                    #endif
                }.font(.callout.monospacedDigit())
            }
            Button("Measure the TV's delay") { model.openDelayTest() }
        } header: { Text("Delay") } footer: {
            Text(AppModel.isDemo ? "Demo puppet. Camera and detection are not real here." : "Middle value, then the slowest 5%, over 3 seconds. \"Camera\" starts at the camera's own timestamp. \"Drawing\" ends when the app hands the picture over; the TV's own delay comes after that, and an app can't read it. It can only be measured by pointing a camera at the TV.").fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isRemote: Bool { PlayMode.available.first == .macStandalone && model.mode == .phoneController }
    private var tv: String {
        guard model.isDelayKnown else { return "Not measured" }
        return "\(Int((model.displayDelay * 1000).rounded())) ms, \(model.isDelayMeasured ? "measured" : "set by hand")"
    }
    private func line(_ name: String, _ t: StageTiming?, bold: Bool) -> some View {
        HStack { Text(name); Spacer(); Text(t.map { String(format: "%.1f / %.1f ms", $0.median, $0.worst) } ?? "–") }.fontWeight(bold ? .semibold : .regular)
    }
}

/// Mac lists cut long footers off, and forms do not.
private struct PanelContainer<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        #if os(macOS)
        Form { content }.formStyle(.grouped)
        #else
        List { content }.listStyle(.insetGrouped)
        #endif
    }
}
