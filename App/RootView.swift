import GameRender
import PoseLink
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.screen {
            case .home, .progress, .settings: MenuScreen()
            case .playing, .setup: PlayView()
            case .diagnostics: DiagnosticsView()
            case .benchmark: BenchmarkView()
            case .delayTest: DelayTestView()
            case .controller:
                #if os(iOS)
                ControllerView()
                #endif
            }
        }
        .tint(Tint.cyan)
        .alert("Something needs attention", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") {}
        } message: { Text(model.problem ?? "") }
        #if os(iOS)
        // A code scanned with the normal Camera app opens us. Anyone can print such a code, so ask first.
        .onOpenURL { offered = PairingCode($0) }
        .alert("Connect to \(offered?.name ?? "")?", isPresented: Binding(get: { offered != nil }, set: { if !$0 { offered = nil } }), presenting: offered) { code in
            Button("Connect") { model.mode = .phoneController; model.openController(); model.controller.connect(code) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This iPhone will send it your camera picture and joint positions while you play, encrypted and only over your own network. Only continue if this is your Mac.") }
        #endif
    }

    #if os(iOS)
    @State private var offered: PairingCode?
    #endif
}

struct PlayView: View {
    @Environment(AppModel.self) private var model
    @State private var showsReport = false
    @State private var showsControls = true
    @State private var woken = 0
    private func wake() { showsControls = true; woken += 1 }

    var body: some View {
        ZStack {
            // With a TV attached the phone shows the camera, so you can see what it sees.
            if model.hasExternalDisplay || model.directTVs > 0 { TrackingPreview() } else { StagePane().modifier(HandLayer(isPrimary: true)) }
            if let text = model.guidance, model.hasExternalDisplay || model.directTVs > 0 {
                Text(text).font(.title2.bold()).padding(.horizontal, 22).padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: .capsule)
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 64)
            }
            VStack {
                Spacer()
                HStack(spacing: 12) {
                    if AppModel.isDemo { Text("Demo puppet").font(.caption.bold()).padding(8).background(.black.opacity(0.55), in: .capsule) }
                    Spacer()
                    if model.phase == .results, model.game == .lumen { Button("How it went") { showsReport = true }.prominent() }
                    Group {
                        Button(model.showsHits ? "Hide hit overlay" : "Show hit overlay", systemImage: model.showsHits ? "scope" : "viewfinder") { model.showsHits.toggle() }
                            .keyboardShortcut("d", modifiers: []).help("Hit debug overlay (D)")
                        if model.phase == .playing || model.phase == .paused {
                            Button(model.phase == .paused ? "Resume" : "Pause", systemImage: model.phase == .paused ? "play.fill" : "pause.fill") { model.togglePause() }
                                .keyboardShortcut(.space, modifiers: []).help("Pause (space)")
                        }
                        Button("Leave game", systemImage: "xmark") { model.goHome() }.keyboardShortcut(.cancelAction).help("Leave (esc)")
                    }.buttonStyle(RoundButtonStyle())
                }
                // Out of the way while playing, back with any touch or mouse movement.
                .opacity(showsControls || model.phase != .playing ? 1 : 0)
            }
            .padding()
        }
        .contentShape(.rect)
        .onContinuousHover { _ in wake() }
        .simultaneousGesture(TapGesture().onEnded { wake() })
        .animation(.easeOut(duration: 0.25), value: showsControls)
        .task(id: woken) { try? await Task.sleep(for: .seconds(2.5)); if !Task.isCancelled { showsControls = false } }
        .sheet(isPresented: $showsReport) { PlaytestReport() }
        #if DEBUG
        // `-openReport YES` shows the report by itself, for checking its layout.
        .onChange(of: model.phase) { if model.phase == .results, UserDefaults.standard.bool(forKey: "openReport") { showsReport = true } }
        #endif
    }
}
