#if os(iOS)
import AVFoundation
import GameCore
import GameRender
import MotionCapture
import MotionCore
import Observation
import PoseLink
import SwiftUI
import VideoLink

/// The iPhone's side of "iPhone camera, game on the Mac": finds the bodies here and sends their joints, and the picture
/// as well when the Mac asks for it.
@MainActor @Observable
final class PhoneController {
    private(set) var state = BodyClient.State.idle
    private(set) var hosts: [BodyClient.Host] = []
    private(set) var host: HostNote?
    @ObservationIgnored private let client: BodyClient
    @ObservationIgnored private let video: VideoSender
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var note = PhoneNote(number: Int(Date().timeIntervalSince1970))
    @ObservationIgnored private var timer: Timer?

    var isConnected: Bool { if case .connected = state { true } else { false } }

    init(_ model: AppModel) {
        self.model = model
        client = BodyClient(identity: .load(name: UIDevice.current.name), trusted: TrustStore.load())
        video = VideoSender { [client] in client.sendVideo($0) }
        client.onVideoReply = { [video] in video.hear($0) }
        client.onTrust = { TrustStore.save($0) }
        client.onHosts = { [weak self] in self?.hosts = $0 }
        client.onState = { [weak self] in self?.changed($0) }
        client.onMessage = { [weak self] d in
            if let n = LinkMessage.read(HostNote.self, d) { DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(n) } } }
        }
    }

    func start() {
        client.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.beat() } }
        #if DEBUG
        if let text = UserDefaults.standard.string(forKey: "pair"), let code = URL(string: text).flatMap(PairingCode.init) { client.connect(with: code) }
        #endif
    }
    func stop() { timer?.invalidate(); timer = nil; client.stop(); stopVideo(); model?.relay.set(nil); model?.remoteDemo = nil; host = nil }
    func connect(_ h: BodyClient.Host) { client.connect(to: h) }
    func connect(_ c: PairingCode) { client.connect(with: c) }
    func disconnect() { client.disconnect() }
    private func stopVideo() { video.isOn = false; model?.engine.onCameraFrame = nil }
    func press(_ c: PhoneNote.Command) { note.number += 1; note.command = c; beat() }

    func press(_ l: Lens) { note.lens = l.rawValue; press(.lens) }

    private func beat() {
        guard isConnected, let model else { return }
        note.camera = model.cameraSummary
        note.lenses = CameraSource.lenses().map(\.rawValue); note.fieldOfView = model.engine.camera.horizontalFieldOfView
        client.send(LinkMessage.note(note))
    }

    private func changed(_ s: BodyClient.State) {
        let was = isConnected
        state = s
        guard let model, isConnected != was else { return }
        if isConnected {
            // Runs on the camera queue, so a busy screen cannot hold a frame back.
            let last = Last(), client = client
            model.relay.set { f in
                let s = BodySample(time: f.time, bodies: f.raw, cameraDelay: f.cameraDelay, inference: f.inference, light: f.light)
                client.send(Data([LinkMessage.body]) + BodyPacket(sentAt: hostTime(), aspect: f.aspect, samples: [last.sample, s].compactMap { $0 }).encoded())
                last.sample = s
            }
            // Before the bodies are looked for, so compressing and detecting happen side by side. The Mac pairs the two again.
            model.engine.onCameraFrame = { [video] in video.add($0, time: $1) }
            model.startCamera()
        } else if case .lost = s {
            // Keep the camera on: it usually comes back within seconds. Then the Mac asks for the picture again.
            video.isOn = false
        } else { stopVideo(); model.relay.set(nil); model.stopCamera(); host = nil }
    }
    private final class Last: @unchecked Sendable { var sample: BodySample? }

    private func heard(_ n: HostNote) {
        guard let model, isConnected else { return }
        video.isOn = n.wantsVideo == true
        if host?.players != n.players { model.playerCount = n.players; model.engine.setMaxPlayers(n.players) }
        if let l = n.lens.flatMap(Lens.init) { if l != model.lens { model.lens = l; model.startCamera() } }
        else if let side = CameraSource.Position(rawValue: n.side), side != model.cameraPosition { model.cameraPosition = side; model.startCamera() }
        if AppModel.isDemo {
            let phase = Snapshot.Phase(rawValue: n.phase)
            if phase == .playing, model.remoteDemo?.seed != n.seed {
                let length = UserDefaults.standard.double(forKey: "songLength")
                model.remoteDemo = (n.seed, Chart(seed: n.seed, difficulty: Difficulty(rawValue: UInt8(clamping: n.level)) ?? .normal, length: length > 8 ? length : 75), hostTime() - n.song)
            } else if phase != .playing { model.remoteDemo = nil }
        }
        host = n
    }
}

struct ControllerView: View {
    @Environment(AppModel.self) private var model
    @State private var isScanning = false

    var body: some View {
        let c = model.controller
        ZStack {
            Palette.night.ignoresSafeArea()
            if c.isConnected || isLost { live(c) } else { finder(c) }
            Button("Close", systemImage: "xmark") { model.goHome() }
                .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding()
        }
        .sheet(isPresented: $isScanning) {
            QRScanner { url in
                guard let code = PairingCode(url) else { return false }
                isScanning = false; c.connect(code); return true
            }
        }
    }

    private var isLost: Bool { if case .lost = model.controller.state { true } else { false } }

    private func live(_ c: PhoneController) -> some View {
        ZStack(alignment: .bottom) {
            TrackingPreview()
            HStack(spacing: 14) {
                VStack(alignment: .leading) {
                    Text(isLost ? "Reconnecting to the Mac" : status(c)).font(.headline)
                    Text(model.cameraSummary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                let phase = Snapshot.Phase(rawValue: c.host?.phase ?? 0)
                Picker("Lens", selection: Binding(get: { model.lens }, set: { c.press($0) })) {
                    ForEach(CameraSource.lenses().isEmpty ? Lens.allCases : CameraSource.lenses(), id: \.self) { Text($0.name).tag($0) }
                }.pickerStyle(.menu)
                if phase == .playing { Button("Pause") { c.press(.pause) } } else {
                    Button(phase == .paused ? "Resume" : "Play") { c.press(.play) }.disabled(phase == .calibrating)
                }
            }
            .prominent()
            .padding().background(.ultraThinMaterial, in: .rect(cornerRadius: 18)).padding()
            if AppModel.isDemo {
                Text("Demo puppet").font(.caption.bold()).padding(8).background(.ultraThinMaterial, in: .capsule)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding()
            }
        }
    }

    private func status(_ c: PhoneController) -> String {
        switch Snapshot.Phase(rawValue: c.host?.phase ?? 0) {
        case .calibrating: "Stand still, whole body in view"
        case .playing: "Playing on the Mac"
        case .paused: "Paused"
        case .results: "Finished"
        default: "Connected. Prop the iPhone up so it sees your whole body"
        }
    }

    private func finder(_ c: PhoneController) -> some View {
        HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Connect to your Mac").font(.largeTitle.bold())
                Text("Open Movement on the Mac and choose \"\(PlayMode.phoneController.title)\". Both need to be on the same Wi-Fi.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Scan the code on the Mac", systemImage: "qrcode.viewfinder") { isScanning = true }.prominent().padding(.top, 6)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                switch c.state {
                case let .confirming(name, code):
                    Text("Check that \(name) shows this number, then press Allow there").fixedSize(horizontal: false, vertical: true)
                    Text(code).font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                    Button("Cancel") { c.disconnect() }
                case let .connecting(name): ProgressView("Connecting to \(name)"); Button("Cancel") { c.disconnect() }
                case let .refused(name): Text("\(name) did not allow this iPhone.")
                case let .busy(name): Text("Another iPhone is already connected to \(name).")
                default: EmptyView()
                }
                if c.hosts.isEmpty { ProgressView("Looking for Macs") } else {
                    ForEach(c.hosts) { h in
                        Button { c.connect(h) } label: { Label(h.name, systemImage: h.isKnown ? "checkmark.circle" : "desktopcomputer").frame(maxWidth: .infinity, alignment: .leading) }
                            .buttonStyle(.bordered).controlSize(.large)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(36)
    }
}

/// Reads QR codes with the back camera. `onFind` returns true once it is happy with one.
struct QRScanner: UIViewControllerRepresentable {
    let onFind: (URL) -> Bool

    func makeUIViewController(context: Context) -> Controller { let c = Controller(); c.onFind = onFind; return c }
    func updateUIViewController(_ c: Controller, context: Context) {}

    final class Controller: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onFind: ((URL) -> Bool)?
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "movement.scanner")
        private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
        private let label = UILabel()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            preview.videoGravity = .resizeAspectFill
            view.layer.addSublayer(preview)
            label.text = "Point at the code on the Mac"; label.textColor = .white; label.font = .preferredFont(forTextStyle: .headline); label.textAlignment = .center
            view.addSubview(label)
            Task {
                guard await AVCaptureDevice.requestAccess(for: .video), let d = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: d), session.canAddInput(input) else {
                    label.text = "The camera isn't available"; return
                }
                session.addInput(input)
                let out = AVCaptureMetadataOutput()
                guard session.canAddOutput(out) else { return }
                session.addOutput(out)
                out.setMetadataObjectsDelegate(self, queue: .main)
                out.metadataObjectTypes = [.qr]
                queue.async { [session] in session.startRunning() }
            }
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview.frame = view.bounds
            label.frame = CGRect(x: 0, y: view.bounds.height - 60, width: view.bounds.width, height: 40)
            let angle: CGFloat = view.window?.windowScene?.effectiveGeometry.interfaceOrientation == .landscapeLeft ? 180 : 0
            if let c = preview.connection, c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
        }
        override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); queue.async { [session] in session.stopRunning() } }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, let url = URL(string: text) else { return }
            if onFind?(url) == true { onFind = nil } else if onFind != nil { label.text = "That isn't a Movement code" }
        }
    }
}
#endif
