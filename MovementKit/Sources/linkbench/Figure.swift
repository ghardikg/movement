import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import MotionCore

/// A drawn person swinging both arms, and exactly where the joints are. The same style of figure as in trackbench, which
/// Vision is known to detect. Loops without a jump, so a long run needs few pictures.
struct Clip {
    static let frames = 60
    let width: Int, height: Int
    private(set) var pictures: [CVPixelBuffer] = []

    static func body(_ n: Int) -> SyntheticBody {
        let t = Double(n) / Double(frames), a = sin(t * 4 * .pi), c = cos(t * 4 * .pi)
        var b = SyntheticBody(home: Vec(0.9, 0.35), torso: 0.19)
        b.hands = [.left: Vec(-1.25 + 0.2 * a * a, 0.7 * a), .right: Vec(1.25 - 0.2 * c * c, 0.7 * c)]
        b.shift = 0.15 * sin(t * 2 * .pi)
        return b
    }

    init(width: Int, height: Int, isGrainy: Bool = true) {
        self.width = width; self.height = height
        let ci = CIContext()
        var rng = SeededRandom(3)
        for n in 0..<Self.frames {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            ci.render(CIImage(cgImage: draw(Self.body(n))), to: made!)
            if isGrainy { grain(made!, &rng) }
            pictures.append(made!)
        }
    }

    /// Fresh noise in every picture, like a camera indoors. Without it the codec would have far too easy a time.
    private func grain(_ b: CVPixelBuffer, _ rng: inout SeededRandom) {
        CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
        let base = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        for y in 0..<height {
            var bits = rng.next()
            for x in 0..<width {
                bits ^= bits << 13; bits ^= bits >> 7; bits ^= bits << 17
                // The sum of three small numbers, -4...5, clusters around zero.
                let n = Int(bits & 3) + Int(bits >> 8 & 3) + Int(bits >> 16 & 3) - 4
                base[y * row + x] = UInt8(max(0, min(255, Int(base[y * row + x]) + n)))
            }
        }
    }

    private func draw(_ body: SyntheticBody) -> CGImage {
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        func rgb(_ r: Double, _ g: Double, _ b: Double) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
        let skin = rgb(0.87, 0.67, 0.55), trousers = rgb(0.15, 0.2, 0.4), shirt = rgb(0.75, 0.15, 0.15)
        let k = Double(height), s = k / 720
        for (col, r) in [(rgb(0.78, 0.76, 0.72), CGRect(x: 0, y: 0, width: 1280, height: 720)), (rgb(0.5, 0.38, 0.28), CGRect(x: 0, y: 0, width: 1280, height: 150)),
                         (rgb(0.42, 0.45, 0.5), CGRect(x: 40, y: 120, width: 300, height: 170)), (rgb(0.3, 0.5, 0.42), CGRect(x: 960, y: 430, width: 190, height: 130)),
                         (rgb(0.32, 0.22, 0.16), CGRect(x: 1120, y: 110, width: 90, height: 260))] {
            c.setFillColor(col); c.fill(CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s))
        }
        let j = body.joints(), u = body.torso * k, aspect = Double(width) / k
        // Mirror space back to an unmirrored camera picture.
        func p(_ n: Joint) -> CGPoint { CGPoint(x: (aspect - j[n]!.x) * k, y: (1 - j[n]!.y) * k) }
        func limb(_ a: CGPoint, _ b: CGPoint, _ w: Double, _ col: CGColor) { c.setStrokeColor(col); c.setLineWidth(w * u); c.setLineCap(.round); c.move(to: a); c.addLine(to: b); c.strokePath() }
        func dot(_ a: CGPoint, _ rx: Double, _ ry: Double, _ col: CGColor) { c.setFillColor(col); c.fillEllipse(in: CGRect(x: a.x - rx * u, y: a.y - ry * u, width: 2 * rx * u, height: 2 * ry * u)) }
        for (hip, knee, ankle, way) in [(Joint.leftHip, Joint.leftKnee, Joint.leftAnkle, 1.0), (.rightHip, .rightKnee, .rightAnkle, -1)] {
            let a = p(ankle)
            limb(CGPoint(x: a.x, y: a.y - 0.08 * u), CGPoint(x: a.x + way * 0.12 * u, y: a.y - 0.14 * u), 0.14, rgb(0.12, 0.12, 0.12))
            limb(p(hip), p(knee), 0.27, trousers); limb(p(knee), a, 0.19, trousers)
        }
        c.setFillColor(shirt)
        c.addLines(between: [p(.leftShoulder), p(.rightShoulder), p(.rightHip), p(.leftHip)]); c.closePath(); c.fillPath()
        limb(p(.leftShoulder), p(.leftHip), 0.16, shirt); limb(p(.rightShoulder), p(.rightHip), 0.16, shirt)
        let nose = p(.nose)
        limb(p(.neck), nose, 0.18, skin)
        dot(CGPoint(x: nose.x, y: nose.y + 0.05 * u), 0.2, 0.25, rgb(0.25, 0.15, 0.1)); dot(nose, 0.165, 0.21, skin)
        for x in [-0.065, 0.065] { dot(CGPoint(x: nose.x + x * u, y: nose.y + 0.04 * u), 0.02, 0.016, rgb(0.1, 0.1, 0.1)) }
        for side in Side.allCases {
            let e = p(side.elbow), w = p(side.wrist), fist = CGPoint(x: w.x + (w.x - e.x) * 0.25, y: w.y + (w.y - e.y) * 0.25)
            limb(p(side.shoulder), e, 0.19, shirt); limb(e, w, 0.14, skin); limb(w, fist, 0.13, skin); dot(fist, 0.095, 0.095, skin)
        }
        return c.makeImage()!
    }
}
