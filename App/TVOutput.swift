import SwiftUI

/// Shows the game on an AirPlay or cable display while the phone keeps its own controls.
/// Before iOS 27 the system simply mirrors the phone, which shows the game full screen.
struct TVOutput: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            content.sceneAccessory {
                ExternalNonInteractiveAccessory { GameScreen().environment(model) }
                    .onAvailabilityChange { model.hasScreenAttached = $0 }
            }
        } else {
            content
        }
        #else
        // On a Mac, GameDisplay opens a full-screen window on the TV.
        content
        #endif
    }
}
