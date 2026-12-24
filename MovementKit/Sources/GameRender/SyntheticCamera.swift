import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import MotionCore
import simd

/// Draws a living room with puppet players as if a camera had filmed them. Stands in for the camera in the demo, in tests
/// and in screenshots, so all of those go down the same path as a real picture. Like a real camera, it is not mirrored.
public final class SyntheticCamera: @unchecked Sendable {
    public let width: Int, height: Int
    private var pool: CVPixelBufferPool?
    private let room: CGImage
    /// Bright dots on the wrists, for the alignment test.
    public var showsMarkers = false
    public static let markerRadius = 0.012

    public init(width: Int = 960, height: Int = 540) {
        self.width = width; self.height = height
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                                           kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        room = Self.drawRoom(width, height)
    }
    public var aspect: Double { Double(width) / Double(height) }

    /// `joints` in mirror space, like everything the tracker says.
    public func picture(_ people: [JointMap<Vec>]) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let b = made, CVPixelBufferLockBaseAddress(b, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(b, []) }
        guard let g = CGContext(data: CVPixelBufferGetBaseAddress(b), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        g.draw(room, in: CGRect(x: 0, y: 0, width: width, height: height))
        let h = Double(height)
        // Undo the mirroring that `Vec.mirrored` applies, and turn y upward for CoreGraphics.
        func at(_ v: Vec) -> CGPoint { CGPoint(x: (aspect - v.x) * h, y: (1 - v.y) * h) }
        for (i, j) in people.enumerated() { person(g, j, at, h, i) }
        return b
    }

    private func person(_ g: CGContext, _ j: JointMap<Vec>, _ at: (Vec) -> CGPoint, _ h: Double, _ index: Int) {
        guard let neck = j[.neck], let root = j[.root], let nose = j[.nose], let ls = j[.leftShoulder], let rs = j[.rightShoulder], let lh = j[.leftHip], let rh = j[.rightHip] else { return }
        let t = simd_distance(neck, root) * h
        func color(_ r: Double, _ gr: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: gr, blue: b, alpha: a) }
        let skin = index == 0 ? color(0.80, 0.60, 0.47) : color(0.55, 0.38, 0.28), shade = index == 0 ? color(0.68, 0.48, 0.37) : color(0.45, 0.30, 0.22)
        let shirt = index == 0 ? color(0.27, 0.43, 0.62) : color(0.66, 0.30, 0.28), sleeve = index == 0 ? color(0.23, 0.38, 0.56) : color(0.58, 0.25, 0.24), pants = color(0.20, 0.21, 0.26), shoe = color(0.86, 0.86, 0.84)
        g.setLineCap(.round); g.setLineJoin(.round)
        func limb(_ a: Vec?, _ b: Vec?, _ w: Double, _ c: CGColor) { guard let a, let b else { return }; g.setStrokeColor(c); g.setLineWidth(w * t); g.move(to: at(a)); g.addLine(to: at(b)); g.strokePath() }
        // Shadow on the floor.
        if let la = j[.leftAnkle], let ra = j[.rightAnkle] {
            let m = at((la + ra) / 2)
            g.setFillColor(color(0, 0, 0, 0.28)); g.fillEllipse(in: CGRect(x: m.x - t * 0.75, y: m.y - t * 0.24, width: t * 1.5, height: t * 0.26))
        }
        for (hip, knee, ankle) in [(Joint.leftHip, Joint.leftKnee, Joint.leftAnkle), (.rightHip, .rightKnee, .rightAnkle)] {
            limb(j[hip], j[knee], 0.29, pants); limb(j[knee], j[ankle], 0.22, pants)
            if let a = j[ankle] { let p = at(a); g.setFillColor(shoe); g.fillEllipse(in: CGRect(x: p.x - t * 0.14, y: p.y - t * 0.13, width: t * 0.28, height: t * 0.2)) }
        }
        let body = CGMutablePath(); body.move(to: at(ls)); body.addLine(to: at(rs)); body.addLine(to: at(rh)); body.addLine(to: at(lh)); body.closeSubpath()
        g.setFillColor(shirt); g.setStrokeColor(shirt); g.setLineWidth(0.22 * t); g.addPath(body); g.drawPath(using: .fillStroke)
        limb(neck, nose, 0.17, shade)
        let up = simd_normalize(nose - neck), c = at(nose + up * 0.05 * t / h)
        g.setFillColor(skin); g.fillEllipse(in: CGRect(x: c.x - t * 0.165, y: c.y - t * 0.21, width: t * 0.33, height: t * 0.42))
        g.saveGState(); g.clip(to: CGRect(x: c.x - t * 0.2, y: c.y + t * 0.05, width: t * 0.4, height: t * 0.22))
        g.setFillColor(color(0.17, 0.12, 0.09)); g.fillEllipse(in: CGRect(x: c.x - t * 0.18, y: c.y - t * 0.20, width: t * 0.36, height: t * 0.44)); g.restoreGState()
        g.setFillColor(color(0.12, 0.1, 0.1))
        for s in [-1.0, 1] { g.fillEllipse(in: CGRect(x: c.x + s * t * 0.065 - t * 0.018, y: c.y - t * 0.01, width: t * 0.036, height: t * 0.036)) }
        g.setStrokeColor(shade); g.setLineWidth(t * 0.018); g.addArc(center: CGPoint(x: c.x, y: c.y - t * 0.07), radius: t * 0.05, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false); g.strokePath()
        for s in Side.allCases {
            limb(j[s.shoulder], j[s.elbow], 0.2, sleeve); limb(j[s.elbow], j[s.wrist], 0.135, skin)
            if let e = j[s.elbow], let w = j[s.wrist] {
                let f = at(w + (w - e) * PlayerPose.fistBeyondWrist), r = t * 0.095
                g.setFillColor(skin); g.fillEllipse(in: CGRect(x: f.x - r, y: f.y - r, width: r * 2, height: r * 2))
                if showsMarkers { let p = at(w), q = Self.markerRadius * h; g.setFillColor(color(0, 1, 0)); g.fillEllipse(in: CGRect(x: p.x - q, y: p.y - q, width: q * 2, height: q * 2)) }
            }
        }
    }

    private static func drawRoom(_ w: Int, _ h: Int) -> CGImage {
        let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let s = Double(h), W = Double(w)
        func c(_ r: Double, _ gr: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: gr, blue: b, alpha: a) }
        func gradient(_ a: CGColor, _ b: CGColor, _ r: CGRect) {
            g.saveGState(); g.clip(to: r)
            g.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [a, b] as CFArray, locations: [0, 1])!, start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: []); g.restoreGState()
        }
        func rect(_ x: Double, _ y: Double, _ ww: Double, _ hh: Double, _ r: Double, _ col: CGColor) { g.setFillColor(col); g.addPath(CGPath(roundedRect: CGRect(x: x * s, y: y * s, width: ww * s, height: hh * s), cornerWidth: r * s, cornerHeight: r * s, transform: nil)); g.fillPath() }
        gradient(c(0.72, 0.69, 0.64), c(0.62, 0.58, 0.53), CGRect(x: 0, y: 0.24 * s, width: W, height: 0.76 * s))
        gradient(c(0.45, 0.33, 0.24), c(0.58, 0.44, 0.32), CGRect(x: 0, y: 0, width: W, height: 0.24 * s))
        g.setStrokeColor(c(0.36, 0.26, 0.19, 0.5)); g.setLineWidth(1)
        for i in -12...12 { let x = W / 2 + Double(i) * 0.09 * s; g.move(to: CGPoint(x: x, y: 0.24 * s)); g.addLine(to: CGPoint(x: W / 2 + Double(i) * 0.24 * s, y: 0)) }
        g.strokePath()
        rect(0, 0.235, W / s, 0.018, 0, c(0.85, 0.83, 0.80))
        // Window, picture, lamp, plant, sofa and rug.
        rect(0.10, 0.52, 0.34, 0.36, 0.008, c(0.92, 0.91, 0.89)); rect(0.12, 0.54, 0.145, 0.32, 0, c(0.62, 0.76, 0.88)); rect(0.275, 0.54, 0.145, 0.32, 0, c(0.66, 0.79, 0.90))
        rect(1.28, 0.60, 0.26, 0.2, 0.004, c(0.16, 0.15, 0.15)); rect(1.295, 0.615, 0.23, 0.17, 0, c(0.78, 0.60, 0.42)); rect(1.33, 0.615, 0.12, 0.09, 0.045, c(0.36, 0.45, 0.48))
        rect(0.40, 0.17, 0.98, 0.15, 0.03, c(0.44, 0.47, 0.49)); rect(0.40, 0.26, 0.98, 0.17, 0.035, c(0.50, 0.53, 0.55)); rect(0.36, 0.17, 0.09, 0.2, 0.03, c(0.41, 0.44, 0.46)); rect(1.33, 0.17, 0.09, 0.2, 0.03, c(0.41, 0.44, 0.46))
        rect(0.5, 0.3, 0.13, 0.12, 0.02, c(0.80, 0.56, 0.30)); rect(1.15, 0.3, 0.13, 0.12, 0.02, c(0.33, 0.48, 0.47))
        rect(1.62, 0.18, 0.012, 0.42, 0, c(0.25, 0.23, 0.22)); g.setFillColor(c(0.96, 0.88, 0.70)); g.move(to: CGPoint(x: 1.55 * s, y: 0.58 * s)); g.addLine(to: CGPoint(x: 1.70 * s, y: 0.58 * s)); g.addLine(to: CGPoint(x: 1.67 * s, y: 0.72 * s)); g.addLine(to: CGPoint(x: 1.58 * s, y: 0.72 * s)); g.fillPath()
        rect(0.13, 0.17, 0.09, 0.1, 0.01, c(0.75, 0.72, 0.68))
        g.setStrokeColor(c(0.24, 0.42, 0.27)); g.setLineWidth(0.012 * s); g.setLineCap(.round)
        for a in stride(from: -0.9, through: 0.91, by: 0.3) { g.move(to: CGPoint(x: 0.175 * s, y: 0.26 * s)); g.addQuadCurve(to: CGPoint(x: (0.175 + 0.16 * sin(a)) * s, y: (0.26 + 0.2 * cos(a)) * s), control: CGPoint(x: (0.175 + 0.03 * sin(a)) * s, y: 0.42 * s)) }
        g.strokePath()
        g.setFillColor(c(0.70, 0.66, 0.60, 0.75)); g.fillEllipse(in: CGRect(x: 0.30 * s, y: 0.005 * s, width: 1.18 * s, height: 0.15 * s))
        return g.makeImage()!
    }
}
