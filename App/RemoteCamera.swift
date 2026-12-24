#if os(macOS)
import MotionCapture
import MotionCore
import Observation
import PoseLink
import SwiftUI

/// The Mac's side of "iPhone camera, game on the Mac": takes in joint positions and feeds the tracking engine.
@MainActor @Observable
final class RemoteCamera {
    private(set) var state = BodyHost.State.off
    private(set) var phone = PhoneNote()
    private(set) var pairing: PairingCode?
    @ObservationIgnored private let host: BodyHost
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastCommand: Int?

    var isConnected: Bool { if case .connected = state { true } else { false } }
    private(set) var canBeFound = true
    var quality: LinkQuality { host.quality() }

    init(_ model: AppModel) {
        self.model = model
        host = BodyHost(identity: .load(name: Host.current().localizedName ?? "Mac"), trusted: TrustStore.load())
        #if DEBUG
        host.acceptsEveryone = UserDefaults.standard.bool(forKey: "autoApprove")
        #endif
        host.onTrust = { TrustStore.save($0) }
        host.onState = { [weak self] s in self?.changed(s) }
        let intake = Intake(engine: model.engine) { [weak self] delay, at in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.model?.latency.add(.network, delay, at: at) } }
        }
        host.onMessage = { [weak self] data, now, offset in
            if data.first == LinkMessage.body { intake.take(Data(data.dropFirst()), now, offset) } else if let n = LinkMessage.read(PhoneNote.self, data) {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(n) } }
            }
        }
    }

    /// Turns packets into frames, on the link's own queue.
    private final class Intake: @unchecked Sendable {
        let engine: TrackingEngine, report: @Sendable (Double, Double) -> Void
        var newest = -Double.infinity, offset: Double?
        init(engine: TrackingEngine, report: @escaping @Sendable (Double, Double) -> Void) { self.engine = engine; self.report = report }

        func take(_ data: Data, _ now: Double, _ measured: Double) {
            guard let p = BodyPacket(data) else { return }
            // Follow the clock measurement gently. A jump would look like a jerk to the tracker.
            if let o = offset, abs(measured - o) < 0.05 { offset = o + min(max(measured - o, -0.0002), 0.0002) } else { offset = measured; newest = -.infinity }
            report(now - (p.sentAt + measured), now)
            for s in p.samples where s.time > newest {
                newest = s.time
                engine.ingest(s.bodies, time: s.time + offset!, aspect: p.aspect, inference: s.inference, cameraDelay: s.cameraDelay, light: s.light)
            }
        }
    }

    func start() {
        host.start()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.beat() } }
    }
    func stop() { timer?.invalidate(); timer = nil; host.stop(); pairing = nil }
    func answer(_ r: BodyHost.Request, allow: Bool) { host.answer(r, allow: allow) }
    func forgetEveryone() { host.forgetEveryone() }

    private func beat() {
        let code = host.pairingCode()
        if canBeFound != host.canBeFound { canBeFound.toggle() }
        if code != pairing {
            pairing = code
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "printPair"), let code { print("PAIR \(code.url.absoluteString)"); fflush(stdout) }
            #endif
        }
        if isConnected, let model { host.send(LinkMessage.note(model.hostNote)) }
    }

    private func changed(_ s: BodyHost.State) {
        let was = isConnected
        state = s
        #if DEBUG
        if isConnected, !was, UserDefaults.standard.bool(forKey: "autoPlay") { model?.play() }
        #endif
        if !isConnected { lastCommand = nil; if was { model?.pauseIfPlaying() } }
    }

    private func heard(_ n: PhoneNote) {
        guard isConnected, let model else { return }
        if n != phone { phone = n }
        // The first note after connecting only tells where the count stands.
        guard let last = lastCommand else { lastCommand = n.number; return }
        guard n.number > last else { return }
        lastCommand = n.number
        switch n.command {
        case .play: if model.screen == .home || model.phase == .results { model.play() } else if model.phase == .paused { model.togglePause() }
        case .pause: model.pauseIfPlaying()
        case .leave: model.goHome()
        case .front: model.cameraPosition = .front
        case .back: model.cameraPosition = .back
        case nil: break
        }
    }
}

/// A QR code, drawn without smoothing so it stays sharp.
struct QRCode: View {
    let text: String
    var body: some View {
        if let image = Self.make(text) {
            Image(nsImage: image).interpolation(.none).resizable().scaledToFit().padding(10).background(.white, in: .rect(cornerRadius: 12))
                .accessibilityLabel("Pairing code. Scan it with the Movement app on your iPhone.")
        }
    }
    static func make(_ text: String) -> NSImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage"); f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: out), image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
#endif
