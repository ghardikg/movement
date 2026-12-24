import GameCore
import GameRender
import PoseLink
import SwiftUI

/// Draws the game itself from small packets, instead of showing video of the phone's screen.
/// Runs on Apple TV, or on a Mac plugged into the TV.
@main
struct MovementTVApp: App {
    @State private var screen = TVScreen()

    var body: some Scene {
        WindowGroup {
            LumenView { [screen] in screen.current() }
                .overlay(alignment: .bottomTrailing) { LinkBadge(screen: screen) }
                .preferredColorScheme(.dark)
        }
    }
}

final class TVScreen: @unchecked Sendable {
    let link = LinkReceiver()
    private let lock = NSLock()
    private var snapshot = Snapshot()
    private var offset: Double?
    private var heard = 0.0

    init() {
        link.sentAt = { Snapshot($0)?.sentAt }
        link.onFrame = { [weak self] data, offset in
            guard let self, let s = Snapshot(data) else { return }
            self.lock.withLock {
                // Packets can arrive out of order. An old one is worthless, unless the phone app restarted.
                if s.sentAt < self.snapshot.sentAt, self.snapshot.sentAt - s.sentAt < 1 { return }
                self.snapshot = s; self.offset = offset; self.heard = Self.now
            }
        }
        link.start()
        // `-linklog YES` prints the link's timing every second, for measuring without watching the screen.
        if UserDefaults.standard.bool(forKey: "linklog") {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [link] _ in
                let s = link.stats()
                print(String(format: "median %.2f ms, 95%% %.2f ms, round trip %.2f ms, %.0f/s", s.oneWayMedian ?? .nan, s.oneWayWorst ?? .nan, s.roundTrip ?? .nan, s.packetsPerSecond))
                fflush(stdout)
            }
        }
    }

    private static var now: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    func current() -> (Snapshot, Double) {
        lock.withLock {
            let now = Self.now
            guard now - heard < 3 else { return (Snapshot(), 0) }
            // Run the song on between packets, so notes glide even when Wi-Fi hiccups.
            let age = offset.map { now - (snapshot.sentAt + $0) } ?? 0
            return (snapshot, snapshot.phase == .playing ? snapshot.songTime + min(max(age, 0), 0.5) : snapshot.songTime)
        }
    }
}

private struct LinkBadge: View {
    let screen: TVScreen

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let s = screen.link.stats()
            if let a = s.oneWayMedian, let b = s.oneWayWorst {
                Text(String(format: "Link %.1f ms, slowest 5%% %.1f ms, %.0f per second", a, b, s.packetsPerSecond))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).padding()
            }
        }
    }
}
