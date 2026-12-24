import Foundation
import GameRender
import PoseLink
import SwiftUI

/// The ways to play, in order of preference on each device.
enum PlayMode: String, CaseIterable, Identifiable {
    case macStandalone, phoneController, phoneStandalone
    var id: String { rawValue }

    static var available: [PlayMode] {
        #if os(macOS)
        [.macStandalone, .phoneController]
        #else
        [.phoneStandalone, .phoneController]
        #endif
    }

    var title: String {
        switch self {
        case .macStandalone: "Mac only"
        case .phoneController: "iPhone camera, game on the Mac"
        case .phoneStandalone: "iPhone only"
        }
    }
    var detail: String {
        switch self {
        case .macStandalone: "This Mac watches you and shows the game. Connect the TV with HDMI."
        case .phoneController: "The iPhone tracks you and sends only joint positions over Wi-Fi. Connect the TV to the Mac with HDMI."
        case .phoneStandalone: "No computer. Mirror to the TV with AirPlay."
        }
    }
    var symbol: String {
        switch self {
        case .macStandalone: "macbook"
        case .phoneController: "iphone.radiowaves.left.and.right"
        case .phoneStandalone: "iphone"
        }
    }
}

/// Repeated a few times a second in both directions, so a lost packet needs no resending.
struct HostNote: Codable, Equatable {
    var phase: UInt8, isActive: Bool, players: Int, side: String
    var seed: UInt32, level: Int, song: Double
}
struct PhoneNote: Codable, Equatable {
    enum Command: String, Codable { case play, pause, leave, front, back }
    /// Rises with each button press. The Mac acts once per number.
    var number = 0
    var command: Command?
    var camera = ""
}

enum LinkMessage {
    static let body: UInt8 = 1, note: UInt8 = 2
    static func note<T: Encodable>(_ v: T) -> Data { Data([note]) + ((try? JSONEncoder().encode(v)) ?? Data()) }
    static func read<T: Decodable>(_: T.Type, _ d: Data) -> T? { d.first == note ? try? JSONDecoder().decode(T.self, from: Data(d.dropFirst())) : nil }
}

enum TrustStore {
    static func load() -> Set<Data> { Set(UserDefaults.standard.array(forKey: "trustedKeys") as? [Data] ?? []) }
    static func save(_ keys: Set<Data>) { UserDefaults.standard.set(Array(keys), forKey: "trustedKeys") }
}

extension View {
    /// Dark words on the yellow button. White on yellow is too faint.
    func prominent() -> some View { buttonStyle(ProminentStyle()) }
}
private struct ProminentStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    // Drawn here, because the system's version turns grey on a Mac whenever the window is not in front.
    func makeBody(configuration c: Configuration) -> some View {
        c.label.fontWeight(.semibold).foregroundStyle(isEnabled ? Palette.night : .secondary)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(isEnabled ? Palette.move : Color.white.opacity(0.12), in: .capsule)
            .opacity(c.isPressed ? 0.7 : 1).contentShape(.capsule)
    }
}
