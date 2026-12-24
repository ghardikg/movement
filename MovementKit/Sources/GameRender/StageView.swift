import Arena
import MetalKit
import MotionCore
import SwiftUI

/// Shows a `StageScene` at the display's own pace. The closure is asked for a fresh one before every picture.
public struct StageView {
    let key: String, quality: StageQuality
    let scene: @MainActor () -> StageScene?
    let onDraw: (@MainActor () -> Void)?
    public init(key: String = "main", quality: StageQuality = .automatic, onDraw: (@MainActor () -> Void)? = nil, scene: @escaping @MainActor () -> StageScene?) {
        self.key = key; self.quality = quality; self.onDraw = onDraw; self.scene = scene
    }

    @MainActor public final class Coordinator: NSObject, MTKViewDelegate {
        var parent: StageView
        init(_ p: StageView) { parent = p }
        public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        public func draw(in view: MTKView) {
            autoreleasepool {
                guard let r = StageRenderer.shared, let s = parent.scene(), let d = view.currentDrawable else { return }
                r.draw(s, to: d.texture, quality: parent.quality, key: parent.key, present: d)
                parent.onDraw?()
            }
        }
    }
    @MainActor public func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor private func make(_ c: Coordinator) -> MTKView {
        let v = MTKView(frame: .zero, device: StageRenderer.shared?.device)
        v.delegate = c
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 60
        v.clearColor = MTLClearColorMake(0.018, 0.02, 0.032, 1)
        return v
    }
}

#if os(macOS)
extension StageView: NSViewRepresentable {
    public func makeNSView(context: Context) -> MTKView { make(context.coordinator) }
    public func updateNSView(_ v: MTKView, context: Context) { context.coordinator.parent = self }
}
#else
extension StageView: UIViewRepresentable {
    public func makeUIView(context: Context) -> MTKView { let v = make(context.coordinator); v.isUserInteractionEnabled = false; return v }
    public func updateUIView(_ v: MTKView, context: Context) { context.coordinator.parent = self }
}
#endif

extension Color {
    public init(_ c: RGB, _ alpha: Double = 1) { self.init(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z), opacity: alpha) }
}

/// Large words that can be read across a room, over any picture.
struct Ink {
    let g: GraphicsContext
    let size: CGSize
    var h: CGFloat { min(size.height, size.width * 0.62) }

    func font(_ s: CGFloat, _ w: Font.Weight = .heavy) -> Font { .system(size: s, weight: w).width(.expanded) }

    func text(_ s: String, _ px: CGFloat, _ at: CGPoint, _ color: Color = .white, weight: Font.Weight = .heavy, anchor: UnitPoint = .center) {
        var c = g
        c.addFilter(.shadow(color: .black.opacity(0.75), radius: px * 0.10, x: 0, y: px * 0.03))
        // The system keeps every font size it has ever seen. Growing and shrinking words would add new ones for ever,
        // so they are drawn at the nearest of a few sizes and scaled.
        let step = pow(1.3, (log(max(px, 1)) / log(1.3)).rounded())
        c.translateBy(x: at.x, y: at.y); c.scaleBy(x: px / step, y: px / step)
        c.draw(Text(s).font(font(step, weight)).monospacedDigit().foregroundStyle(color), at: .zero, anchor: anchor)
    }
    func pill(_ r: CGRect, _ color: Color = .black.opacity(0.45)) { g.fill(Path(roundedRect: r, cornerRadius: r.height / 2), with: .color(color)) }
}
