import GameRender
import SwiftUI

enum Tint {
    static let cyan = Color(Tone.cyan), violet = Color(Tone.violet), amber = Color(Tone.amber), coral = Color(Tone.coral)
    static let base = Color(red: 0.045, green: 0.05, blue: 0.07), panel = Color(red: 0.095, green: 0.105, blue: 0.14), raised = Color(red: 0.15, green: 0.165, blue: 0.215)
    static func seat(_ i: Int) -> Color { i == 0 ? cyan : violet }
}

/// Everything in the menus is measured in shares of the screen's height, so it reads the same on a laptop and a TV.
struct Scale {
    var h: CGFloat
    init(_ size: CGSize) { h = min(size.height, size.width * 0.6) }
    func callAsFunction(_ share: Double) -> CGFloat { h * share }
    func title(_ share: Double) -> Font { .system(size: h * share, weight: .heavy).width(.expanded) }
    func text(_ share: Double, _ w: Font.Weight = .medium) -> Font { .system(size: h * share, weight: w) }
}

/// The main action on a screen.
struct BigLabel: View {
    let text: String, symbol: String, s: Scale, isOver: Bool
    var body: some View {
        Label(text, systemImage: symbol).font(s.text(0.036, .bold)).foregroundStyle(.black).lineLimit(1).fixedSize()
            .padding(.horizontal, s(0.045)).padding(.vertical, s(0.022))
            .background(Tint.cyan, in: .capsule).clipShape(.capsule).brightness(isOver ? 0.12 : 0).scaleEffect(isOver ? 1.04 : 1)
    }
}

/// A choice among several, or a plain button.
struct ChipLabel: View {
    let text: String; var symbol: String?; let s: Scale; var isOn = false; let isOver: Bool; var wide = false
    var body: some View {
        HStack(spacing: s(0.012)) { if let symbol { Image(systemName: symbol) }; if wide { Text(text).lineLimit(1).minimumScaleFactor(0.8) } else { Text(text).lineLimit(1).fixedSize() } }
            .font(s.text(0.027, .semibold)).foregroundStyle(isOn ? .black : .white)
            .padding(.horizontal, s(0.024)).padding(.vertical, s(0.0165)).frame(maxWidth: wide ? .infinity : nil)
            .background(isOn ? Tint.cyan : isOver ? Tint.raised.opacity(1) : Tint.panel, in: .rect(cornerRadius: s(0.016))).clipShape(.rect(cornerRadius: s(0.016)))
            .overlay(RoundedRectangle(cornerRadius: s(0.016)).strokeBorder(.white.opacity(isOver ? 0.55 : 0.1)))
    }
}

/// Small round buttons over the game, for the mouse or a finger.
struct RoundButtonStyle: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.labelStyle(.iconOnly).font(.system(size: 17, weight: .bold)).foregroundStyle(.white).frame(width: 44, height: 44)
            .background(.black.opacity(c.isPressed ? 0.8 : 0.55), in: .circle).overlay(Circle().strokeBorder(.white.opacity(0.35))).contentShape(.circle)
    }
}
