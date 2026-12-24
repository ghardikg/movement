import SwiftUI

@main
struct MovementApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .modifier(TVOutput(model: model))
                .preferredColorScheme(.dark)
                #if os(iOS)
                .persistentSystemOverlays(.hidden)
                #else
                .frame(minWidth: 960, minHeight: 540)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 720)
        #endif
    }
}
