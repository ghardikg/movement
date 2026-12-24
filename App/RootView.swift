import GameRender
import PoseLink
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.screen {
            case .home: HomeView()
            case .playing: PlayView()
            case .diagnostics: DiagnosticsView()
            case .benchmark: BenchmarkView()
            case .delayTest: DelayTestView()
            case .controller:
                #if os(iOS)
                ControllerView()
                #endif
            }
        }
        .tint(Palette.move)
        .alert("Something needs attention", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") {}
        } message: { Text(model.problem ?? "") }
        #if os(iOS)
        // A code scanned with the normal Camera app opens us. Anyone can print such a code, so ask first.
        .onOpenURL { offered = PairingCode($0) }
        .alert("Connect to \(offered?.name ?? "")?", isPresented: Binding(get: { offered != nil }, set: { if !$0 { offered = nil } }), presenting: offered) { code in
            Button("Connect") { model.mode = .phoneController; model.openController(); model.controller.connect(code) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This iPhone will send your joint positions to it, never video. Only continue if this is your Mac.") }
        #endif
    }

    #if os(iOS)
    @State private var offered: PairingCode?
    #endif
}

struct PlayView: View {
    @Environment(AppModel.self) private var model
    @State private var showsReport = false

    var body: some View {
        ZStack {
            // With a TV attached the phone shows the camera, so you can see what it sees.
            if model.hasExternalDisplay || model.directTVs > 0 { TrackingPreview() } else { GameScreen() }
            // While getting into place, players need to see the camera picture, not just a skeleton.
            if model.phase == .calibrating, !model.hasExternalDisplay, model.directTVs == 0 {
                TrackingPreview().frame(width: 300, height: 169).clipShape(.rect(cornerRadius: 14))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(24)
            }
            if let text = model.guidance {
                Text(text).font(.title2.bold()).padding(.horizontal, 22).padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: .capsule)
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 64)
            }
            VStack {
                HStack(spacing: 12) {
                    Spacer()
                    Button(model.showsHits ? "Hide hit overlay" : "Show hit overlay", systemImage: model.showsHits ? "scope" : "viewfinder") { model.showsHits.toggle() }
                        .keyboardShortcut("d", modifiers: []).help("Hit debug overlay (D)")
                    if model.phase == .playing || model.phase == .paused {
                        Button(model.phase == .paused ? "Resume" : "Pause", systemImage: model.phase == .paused ? "play.fill" : "pause.fill") { model.togglePause() }
                            .keyboardShortcut(.space, modifiers: [])
                    }
                    Button("Leave game", systemImage: "xmark") { model.goHome() }.keyboardShortcut(.cancelAction)
                }
                .labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large)
                Spacer()
                if model.phase == .results {
                    Button("How it went", systemImage: "chart.bar.xaxis") { showsReport = true }.prominent()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if AppModel.isDemo {
                    Text("Demo puppet").font(.caption.bold()).padding(8).background(.ultraThinMaterial, in: .capsule)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .sheet(isPresented: $showsReport) { PlaytestReport() }
        #if DEBUG
        // `-openReport YES` shows the report by itself, for checking its layout.
        .onChange(of: model.phase) { if model.phase == .results, UserDefaults.standard.bool(forKey: "openReport") { showsReport = true } }
        #endif
    }
}
