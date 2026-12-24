#if os(macOS)
import Observation
import SwiftUI

/// Puts the game full screen on a TV or monitor while the main window keeps the camera picture and the controls.
@MainActor @Observable
final class GameDisplay {
    struct Choice: Identifiable, Equatable { var id: String { name }; var name: String; var hertz: Int }

    static let automatic = "", here = "this window"
    /// Screens other than the one with the main window.
    private(set) var others: [Choice] = []
    /// A screen's name, `automatic`, or `here`. Names survive unplugging, unlike the system's numbers.
    var selection = UserDefaults.standard.string(forKey: "display") ?? GameDisplay.automatic { didSet { UserDefaults.standard.set(selection, forKey: "display") } }
    /// Fill the whole screen when the game has to share the main window's screen.
    var fillsScreen = UserDefaults.standard.object(forKey: "fullScreen") == nil || UserDefaults.standard.bool(forKey: "fullScreen") { didSet { UserDefaults.standard.set(fillsScreen, forKey: "fullScreen") } }
    private(set) var isShowing = false
    private(set) var showingOn = ""
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var madeFullScreen = false

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.refresh() } }
    }

    private var main: NSWindow? { NSApp?.windows.first { $0 !== window && $0.canBecomeMain && $0.isVisible } }

    private func refresh() {
        let mine = main?.screen ?? NSScreen.main
        others = NSScreen.screens.filter { $0 != mine }.map { Choice(name: $0.localizedName, hertz: $0.maximumFramesPerSecond) }
    }

    /// The remembered screen if it is there, else any other screen.
    private var target: NSScreen? {
        guard selection != Self.here else { return nil }
        let mine = main?.screen ?? NSScreen.main, rest = NSScreen.screens.filter { $0 != mine }
        #if DEBUG
        // `-fakeDisplay YES` shows the TV picture in a second window, for testing without a TV.
        if rest.isEmpty, UserDefaults.standard.bool(forKey: "fakeDisplay") { return mine }
        #endif
        return rest.first { $0.localizedName == selection } ?? rest.first { CGDisplayIsBuiltin($0.number) == 0 } ?? rest.first
    }

    func show(_ model: AppModel) {
        self.model = model
        refresh()
        guard let screen = target else {
            closeWindow()
            if fillsScreen, model.screen == .playing, let w = main, !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil); madeFullScreen = true }
            return
        }
        let w = window ?? NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        if window == nil {
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            // Above the menu bar, which macOS also draws on the TV.
            w.level = .init(NSWindow.Level.mainMenu.rawValue + 1)
            w.title = "TV"
            w.contentView = NSHostingView(rootView: GameScreen().environment(model).preferredColorScheme(.dark))
            window = w
        }
        var frame = screen.frame
        if screen == main?.screen, !UserDefaults.standard.bool(forKey: "fakeFull") { frame = CGRect(x: frame.minX, y: frame.minY, width: 960, height: 540); w.level = .normal }
        w.setFrame(frame, display: true)
        w.orderFrontRegardless()
        isShowing = true
        showingOn = "\(screen.localizedName), \(Int(screen.frame.width * screen.backingScaleFactor))×\(Int(screen.frame.height * screen.backingScaleFactor)), \(screen.maximumFramesPerSecond) Hz"
    }

    func hide() {
        closeWindow()
        if madeFullScreen, let w = main, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        madeFullScreen = false
    }

    private func closeWindow() { window?.orderOut(nil); window = nil; isShowing = false; showingOn = "" }

    private func screensChanged() {
        refresh()
        guard let model, model.screen != .home else { return }
        let had = isShowing
        show(model)
        // Unplugging the TV mid-song pauses instead of playing on unseen.
        if had, !isShowing { model.pauseIfPlaying() }
    }
}

private extension NSScreen {
    var number: CGDirectDisplayID { deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID ?? 0 }
}
#endif
