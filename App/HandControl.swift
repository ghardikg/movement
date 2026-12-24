import MotionCore
import Observation
import SwiftUI

/// Hands instead of a mouse: a pointer for menus with a ring that fills while it rests on something.
@MainActor @Observable
final class HandControl {
    private(set) var cursor: HandPointer.Cursor?
    private(set) var target: String?
    private(set) var progress = 0.0
    private(set) var held: PoseButtons.Held?
    @ObservationIgnored var dwell = DwellSelector(duration: UserDefaults.standard.object(forKey: "dwell") == nil ? 1.1 : UserDefaults.standard.double(forKey: "dwell"))
    /// A pose that was held long enough on this very frame.
    @ObservationIgnored private(set) var pressed: PoseButtons.Button?
    @ObservationIgnored private var pointer = HandPointer()
    @ObservationIgnored private var poses = PoseButtons()
    /// What can be pressed, as shares of the screen the players look at.
    @ObservationIgnored var targets: [String: HandTarget] = [:]

    func reset() { pointer = HandPointer(); cursor = nil; target = nil; progress = 0; let d = dwell.duration; dwell = DwellSelector(duration: d) }

    func update(_ players: [PlayerPose], time: Double, points: Bool) {
        pressed = poses.update(players, time: time)
        if poses.held != held { held = poses.held }
        guard points else { if cursor != nil { cursor = nil; target = nil; progress = 0 }; return }
        let c = pointer.update(players, time: time)
        if c != cursor { cursor = c }
        // The smallest thing under the pointer, in case a button sits on a larger one.
        let over = c.flatMap { c in targets.filter { $0.value.frame.insetBy(dx: -0.008, dy: -0.012).contains(CGPoint(x: c.at.x, y: c.at.y)) }.min { $0.value.frame.width * $0.value.frame.height < $1.value.frame.width * $1.value.frame.height }?.key }
        let chosen = dwell.update(over: over, time: time)
        if target != dwell.target { target = dwell.target }
        if progress != dwell.progress { progress = dwell.progress }
        if let chosen, let t = targets[chosen] { t.action() }
    }
}

struct HandTarget: Equatable {
    var frame: CGRect
    var action: @MainActor () -> Void
    static func == (a: Self, b: Self) -> Bool { a.frame == b.frame }
}
private struct TargetsKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: [String: HandTarget] = [:]
    static func reduce(value: inout [String: HandTarget], nextValue: () -> [String: HandTarget]) { value.merge(nextValue()) { $1 } }
}

/// A button for the mouse, a finger, the keyboard and a hand held over it.
struct StageButton<Label: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isEnabled) private var isEnabled
    let id: String
    let action: @MainActor () -> Void
    @ViewBuilder let label: (Bool) -> Label
    @State private var isOver = false

    var body: some View {
        let isAimed = model.hands.target == id
        Button(action: action) {
            label(isOver || isAimed)
                .overlay { if isAimed { GeometryReader { g in Rectangle().fill(.white.opacity(0.22)).frame(width: g.size.width * model.hands.progress) }.allowsHitTesting(false) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { isOver = $0 }
        .background(GeometryReader { g in Color.clear.preference(key: TargetsKey.self, value: isEnabled ? [id: HandTarget(frame: g.frame(in: .named("stage")), action: action)] : [:]) })
        .animation(.easeOut(duration: 0.15), value: isOver || isAimed)
    }
}

/// Collects the buttons inside and draws the pointer on top.
struct HandLayer: ViewModifier {
    @Environment(AppModel.self) private var model
    /// Only the screen the players look at listens to hands.
    let isPrimary: Bool

    func body(content: Content) -> some View {
        GeometryReader { geo in
            content.frame(width: geo.size.width, height: geo.size.height)
                .coordinateSpace(name: "stage")
                .onPreferenceChange(TargetsKey.self) { t in
                    let size = geo.size
                    MainActor.assumeIsolated {
                        guard isPrimary, size.width > 0 else { return }
                        model.hands.targets = t.mapValues { HandTarget(frame: CGRect(x: $0.frame.minX / size.width, y: $0.frame.minY / size.height, width: $0.frame.width / size.width, height: $0.frame.height / size.height), action: $0.action) }
                    }
                }
                .overlay {
                    if let c = model.hands.cursor {
                        let d = min(geo.size.height, geo.size.width * 0.6) * 0.085
                        ZStack {
                            Circle().fill(.black.opacity(0.35)); Circle().strokeBorder(.white.opacity(0.9), lineWidth: d * 0.05)
                            Circle().inset(by: d * 0.04).trim(to: model.hands.progress).stroke(Tint.cyan, style: .init(lineWidth: d * 0.12, lineCap: .round)).rotationEffect(.degrees(-90))
                            Image(systemName: "hand.raised.fill").font(.system(size: d * 0.42)).foregroundStyle(.white).scaleEffect(x: c.side == .left ? -1 : 1)
                        }
                        .frame(width: d, height: d).position(x: c.at.x * geo.size.width, y: c.at.y * geo.size.height).allowsHitTesting(false)
                    }
                }
        }
    }
}
