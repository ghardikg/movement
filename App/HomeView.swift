import GameCore
import GameRender
import MotionCapture
import PoseLink
import SwiftUI

/// The first screen: how the camera, the game and the TV are connected. Everything chosen here is remembered.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var showsReport = false

    var body: some View {
        HStack(alignment: .center, spacing: 30) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Lumen Run").font(.system(size: 48, weight: .heavy, design: .rounded)).lineLimit(1).minimumScaleFactor(0.5)
                Text("Punch the lights. Duck, jump and lean past the rest.")
                    .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { go() } label: {
                    Text(goTitle).font(.title2.bold()).lineLimit(1).fixedSize().foregroundStyle(Palette.night).padding(.horizontal, 44).padding(.vertical, 13)
                        .background(Palette.move, in: .capsule)
                }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction).padding(.top, 6)
                Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    Button("Playtest reports and hit settings") { showsReport = true }
                    Button("Tracking benchmark") { model.openBenchmark() }
                    Button("Tracking diagnostics") { model.openDiagnostics() }
                }.padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(PlayMode.available) { ModeCard(mode: $0) }
                    VStack(spacing: 13) { options }.padding(16).background(.white.opacity(0.06), in: .rect(cornerRadius: 16))
                }.padding(.vertical, 20)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            #if os(macOS)
            .frame(width: 430)
            #else
            .frame(width: 390)
            #endif
        }
        #if os(macOS)
        .frame(maxWidth: 1000)
        #endif
        #if os(macOS)
        .padding(.horizontal, 24)
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showsReport) { PlaytestReport() }
        .background(LinearGradient(colors: [Palette.night, Palette.dusk], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
    }

    // MARK: Start

    private func go() {
        #if os(iOS)
        if model.mode == .phoneController { model.openController(); return }
        #endif
        model.play()
    }

    private var goTitle: String {
        #if os(iOS)
        model.mode == .phoneController ? "Connect" : "Play"
        #else
        "Play"
        #endif
    }

    private var summary: String {
        #if os(macOS)
        let camera = model.mode == .phoneController ? (model.remote.isConnected ? "iPhone camera" : "iPhone not connected yet")
            : model.cameras.first { $0.id == model.cameraID }?.name ?? "Default camera"
        let screen = model.display.selection == GameDisplay.here ? nil : model.display.others.first { $0.name == model.display.selection } ?? model.display.others.first
        return "\(camera), game on \(screen?.name ?? "this screen")."
        #else
        model.mode == .phoneController ? "This iPhone is the camera." : model.hasExternalDisplay ? "TV connected." : "No TV connected. The game shows here."
        #endif
    }

    // MARK: Options

    @ViewBuilder private var options: some View {
        @Bindable var model = model
        #if os(macOS)
        if model.mode == .phoneController { PhonePairing() } else {
            row("Camera") {
                Picker("Camera", selection: $model.cameraID) {
                    Text("Default").tag(String?.none)
                    ForEach(model.cameras) { Text($0.name).tag(String?.some($0.id)) }
                    if let id = model.cameraID, !model.cameras.contains(where: { $0.id == id }) { Text("Remembered camera, not connected").tag(String?.some(id)) }
                }
            }
            if !model.cameras.contains(where: \.isPhone) {
                note("Your iPhone can appear here as a camera with nothing installed, if both use the same Apple Account with Wi-Fi and Bluetooth on.")
            }
        }
        DisplayPicker(display: model.display)
        #else
        if model.mode == .phoneStandalone {
            row("Camera") { side($model.cameraPosition) }
            note(model.hasExternalDisplay ? "The TV shows the game. This iPhone shows the camera picture."
                 : "To use the TV: open Control Center, tap Screen Mirroring and pick your TV. Then prop the iPhone up below the TV, on its side.")
        }
        #endif
        if model.mode != .phoneController || PlayMode.available.first == .macStandalone {
            row("Players") { Picker("Players", selection: $model.playerCount) { Text("1").tag(1); Text("2").tag(2) }.pickerStyle(.segmented) }
            row("Level") { Picker("Level", selection: $model.difficulty) { ForEach(Difficulty.allCases, id: \.self) { Text($0.name) } }.pickerStyle(.segmented) }
            delay
        } else {
            note("The Mac shows the game and has the settings. You'll pick the Mac next.")
        }
        if AppModel.usesTVApp { row("Apple TV app") { Text(model.directTVs > 0 ? "Connected" : "Not connected") } }
    }

    private var delay: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("TV delay")
                Spacer()
                Text(!model.isDelayKnown ? "Not measured" : "\(Int((model.displayDelay * 1000).rounded())) ms, \(model.isDelayMeasured ? "measured" : "set by hand")")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: Binding(get: { model.displayDelay }, set: { model.setDelay($0, measured: false) }), in: 0...0.4, step: 0.01).labelsHidden()
            HStack {
                Text("If hits feel late, raise this or measure it.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Measure") { model.openDelayTest() }.controlSize(.small)
            }
        }
    }

    private func side(_ b: Binding<CameraSource.Position>) -> some View {
        Picker("Camera", selection: b) { Text("Front").tag(CameraSource.Position.front); Text("Back").tag(CameraSource.Position.back) }.pickerStyle(.segmented)
    }
}

@MainActor private func row(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
    HStack { Text(name); Spacer(); content().labelsHidden().frame(maxWidth: 230, alignment: .trailing) }
}
@MainActor private func note(_ s: String) -> some View {
    Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
}

private struct ModeCard: View {
    @Environment(AppModel.self) private var model
    let mode: PlayMode

    var body: some View {
        let on = model.mode == mode
        Button { model.mode = mode } label: {
            HStack(spacing: 14) {
                Image(systemName: mode.symbol).font(.title2).frame(width: 40).foregroundStyle(on ? Palette.move : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.title).font(.headline)
                    Text(mode.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Palette.move : .secondary)
            }
            .padding(14).frame(maxWidth: .infinity)
            .background(.white.opacity(on ? 0.1 : 0.04), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(on ? Palette.move : .clear, lineWidth: 1.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

#if os(macOS)
private struct DisplayPicker: View {
    @Bindable var display: GameDisplay
    var body: some View {
        row("Show the game on") {
            Picker("Show the game on", selection: $display.selection) {
                Text(display.others.first.map { "Automatic (\($0.name))" } ?? "Automatic").tag(GameDisplay.automatic)
                Text("This screen").tag(GameDisplay.here)
                ForEach(display.others) { Text("\($0.name), \($0.hertz) Hz").tag($0.name) }
                if ![GameDisplay.automatic, GameDisplay.here].contains(display.selection), !display.others.contains(where: { $0.name == display.selection }) {
                    Text("\(display.selection), not connected").tag(display.selection)
                }
            }
        }
        if display.others.isEmpty || display.selection == GameDisplay.here { row("Fill the screen") { Toggle("Fill the screen", isOn: $display.fillsScreen).toggleStyle(.switch) } }
        if display.others.isEmpty { note("Plug in the TV with HDMI and it appears here. Turn on the TV's Game Mode for the shortest delay.") }
    }
}

/// Connecting an iPhone: automatic once it is known, by number the first time, or by scanning the code.
private struct PhonePairing: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let r = model.remote
        switch r.state {
        case let .connected(name):
            row("iPhone") { Label(name, systemImage: "checkmark.circle.fill").foregroundStyle(Palette.left) }
            row("Its camera") {
                Picker("Its camera", selection: $model.cameraPosition) { Text("Front").tag(CameraSource.Position.front); Text("Back").tag(CameraSource.Position.back) }.pickerStyle(.segmented)
            }
            if !r.phone.camera.isEmpty { note(r.phone.camera) }
        case let .asking(q):
            VStack(alignment: .leading, spacing: 8) {
                Text("\(q.name) wants to connect. Does it show this number?").fixedSize(horizontal: false, vertical: true)
                Text(q.code).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                HStack { Button("Allow") { r.answer(q, allow: true) }.prominent(); Button("Don't allow") { r.answer(q, allow: false) } }
            }.frame(maxWidth: .infinity, alignment: .leading)
        case let .failed(why): note("Couldn't listen for the iPhone: \(why). Check Local Network in System Settings, under Privacy & Security.")
        case .off, .waiting:
            HStack(alignment: .top, spacing: 14) {
                if let code = r.pairing { QRCode(text: code.url.absoluteString).frame(width: 132, height: 132) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Waiting for your iPhone").font(.headline)
                    note(r.canBeFound ? "Open Movement on the iPhone and choose the same mode. This Mac shows up by itself. If it doesn't, scan this code with the iPhone."
                         : "Open Movement on the iPhone, choose the same mode and scan this code. macOS isn't letting this Mac show up by itself: check Local Network in System Settings, under Privacy & Security.")
                    Button("Forget connected iPhones") { r.forgetEveryone() }.controlSize(.small)
                }
            }
        }
    }
}
#endif
