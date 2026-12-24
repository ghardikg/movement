import Arena
import CoreVideo
import Foundation
import Metal
import MotionCore
import simd

public enum StageQuality: String, CaseIterable, Sendable, Codable, Identifiable {
    case automatic, performance, balanced, high
    public var id: String { rawValue }
    public var title: String { ["automatic": "Automatic", "performance": "Performance", "balanced": "Balanced", "high": "High quality"][rawValue]! }
    /// Most pixels of height worth drawing, and whether things glow.
    var maxHeight: Double { switch self { case .performance: 720; case .balanced: 1080; case .automatic: 1440; case .high: 2160 } }
    var glows: Bool { self != .performance }
}

/// Draws a `StageScene` with the graphics chip, to a screen or into a picture.
public final class StageRenderer: @unchecked Sendable {
    public static let shared: StageRenderer? = StageRenderer()

    public let device: MTLDevice
    let queue: MTLCommandQueue
    private let picture, mark, box, shrink, blur: MTLRenderPipelineState
    private var finishes: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private let library: MTLLibrary
    private var cache: CVMetalTextureCache?
    private var targets: [String: Targets] = [:]
    private let blank: MTLTexture
    /// Three frames may be on their way at once. A fourth waits its turn.
    private let slots = DispatchSemaphore(value: 3)
    private var buffers: [MTLBuffer?] = [nil, nil, nil]
    private var frame = 0
    /// What the last frame cost, in seconds.
    public private(set) var cpuTime = 0.0
    private let lock = NSLock()
    private var _gpuTime = 0.0
    public var gpuTime: Double { lock.withLock { _gpuTime } }

    private struct Targets { var color, glow: MTLTexture; var small: [MTLTexture] }

    struct Uniforms {
        var screen, origin, center: SIMD2<Float>
        var scale, aspect, distance, mirrored: Float
        var dim, blur, brightness, time: Float
        var hasMask: Float = 0, hasImage: Float = 0, fullRange: Float = 1, isRGB: Float = 0
        var edge: SIMD4<Float>
        var color = matrix_identity_float4x4
    }
    struct MarkData { var p: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>); var color, more: SIMD4<Float> }
    struct BoxData { var center, half, color, edge, more: SIMD4<Float> }

    public init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        do {
            let lib = try d.makeLibrary(source: stageShaders, options: nil)
            func pipe(_ v: String, _ f: String, _ formats: [MTLPixelFormat], blend: Bool) throws -> MTLRenderPipelineState {
                let p = MTLRenderPipelineDescriptor()
                p.vertexFunction = lib.makeFunction(name: v); p.fragmentFunction = lib.makeFunction(name: f)
                for (i, format) in formats.enumerated() {
                    let a = p.colorAttachments[i]!
                    a.pixelFormat = format
                    guard blend else { continue }
                    a.isBlendingEnabled = true
                    a.sourceRGBBlendFactor = .one; a.sourceAlphaBlendFactor = .one
                    a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try d.makeRenderPipelineState(descriptor: p)
            }
            let two: [MTLPixelFormat] = [.rgba16Float, .rgba16Float]
            picture = try pipe("fullScreen", "cameraPicture", two, blend: false)
            mark = try pipe("markVertex", "markFragment", two, blend: true)
            box = try pipe("boxVertex", "boxFragment", two, blend: true)
            shrink = try pipe("fullScreen", "shrink", [.rgba16Float], blend: false)
            blur = try pipe("fullScreen", "blurPass", [.rgba16Float], blend: false)
            for f in [MTLPixelFormat.bgra8Unorm, .rgba16Float] { finishes[f] = try pipe("fullScreen", "finish", [f], blend: false) }
            library = lib
        } catch { print("Stage shaders:", error); return nil }
        device = d; queue = q
        CVMetalTextureCacheCreate(nil, nil, d, nil, &cache)
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        t.usage = [.shaderRead]
        guard let b = d.makeTexture(descriptor: t) else { return nil }
        blank = b
    }

    private func makeTargets(_ w: Int, _ h: Int, key: String) -> Targets? {
        if let t = targets[key], t.color.width == w, t.color.height == h { return t }
        func tex(_ w: Int, _ h: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, w), height: max(1, h), mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let c = tex(w, h), let g = tex(w, h) else { return nil }
        var small: [MTLTexture] = []
        for k in [4, 4, 12, 12] { guard let t = tex(w / k, h / k) else { return nil }; small.append(t) }
        let t = Targets(color: c, glow: g, small: small)
        targets[key] = t
        return t
    }

    /// The picture's planes as textures, without copying. The second value keeps them alive.
    private func textures(_ b: CVPixelBuffer) -> ([MTLTexture], [CVMetalTexture], isRGB: Bool, full: Bool)? {
        guard let cache else { return nil }
        let format = CVPixelBufferGetPixelFormatType(b)
        let planes: [MTLPixelFormat]
        switch format {
        case kCVPixelFormatType_32BGRA: planes = [.bgra8Unorm]
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: planes = [.r8Unorm, .rg8Unorm]
        case kCVPixelFormatType_OneComponent8: planes = [.r8Unorm]
        default: return nil
        }
        var out: [MTLTexture] = [], keep: [CVMetalTexture] = []
        for (i, f) in planes.enumerated() {
            var t: CVMetalTexture?
            let w = CVPixelBufferIsPlanar(b) ? CVPixelBufferGetWidthOfPlane(b, i) : CVPixelBufferGetWidth(b), h = CVPixelBufferIsPlanar(b) ? CVPixelBufferGetHeightOfPlane(b, i) : CVPixelBufferGetHeight(b)
            guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, nil, f, w, h, i, &t) == kCVReturnSuccess, let t, let m = CVMetalTextureGetTexture(t) else { return nil }
            out.append(m); keep.append(t)
        }
        return (out, keep, planes.count == 1, format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
    }

    private static func matrix(_ b: CVPixelBuffer) -> float4x4 {
        let name = CVBufferCopyAttachment(b, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let (r, g1, g2, bl): (Float, Float, Float, Float) = name == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? (1.402, -0.344136, -0.714136, 1.772) : (1.5748, -0.187324, -0.468124, 1.8556)
        return float4x4(columns: (SIMD4(1, 1, 1, 0), SIMD4(0, g1, bl, 0), SIMD4(r, g2, 0, 0), SIMD4(0, 0, 0, 1)))
    }

    /// Draws into `texture`. Give each screen its own `key`, so their working pictures do not get in each other's way.
    public func draw(_ scene: StageScene, to texture: MTLTexture, quality: StageQuality = .automatic, key: String = "main", present: MTLDrawable? = nil, wait: Bool = false) {
        let start = DispatchTime.now().uptimeNanoseconds
        slots.wait()
        let k = min(1, quality.maxHeight / Double(texture.height)), w = Int(Double(texture.width) * k), h = Int(Double(texture.height) * k)
        guard let t = makeTargets(w, h, key: key), let commands = queue.makeCommandBuffer() else { slots.signal(); return }
        let map = scene.map(Vec(Double(w), Double(h)))
        var u = Uniforms(screen: SIMD2(Float(w), Float(h)), origin: SIMD2(Float(map.origin.x), Float(map.origin.y)), center: SIMD2(Float(scene.eye.center.x), Float(scene.eye.center.y)),
                         scale: Float(map.scale), aspect: Float(scene.aspect), distance: Float(scene.eye.distance), mirrored: scene.isMirrored ? 1 : 0,
                         dim: Float(scene.dim), blur: Float(scene.blur), brightness: Float(scene.brightness), time: Float(scene.time.truncatingRemainder(dividingBy: 1000)),
                         edge: SIMD4(Float(scene.edge.x), Float(scene.edge.y), Float(scene.edge.z), Float(scene.edge.w)))
        var keep: [CVMetalTexture] = [], planes = [blank, blank, blank]
        if let b = scene.image, let (tex, refs, rgb, full) = textures(b) {
            planes[0] = tex[0]; if tex.count > 1 { planes[1] = tex[1] }
            u.hasImage = 1; u.isRGB = rgb ? 1 : 0; u.fullRange = full ? 1 : 0; u.color = Self.matrix(b); keep += refs
        }
        if let m = scene.mask, let (tex, refs, _, _) = textures(m) { planes[2] = tex[0]; u.hasMask = 1; keep += refs }

        // Far things first.
        let marks = scene.marks.enumerated().sorted { ($0.element.depth, -$0.offset) > ($1.element.depth, -$1.offset) }.map(\.element)
        let boxes = scene.boxes.sorted { $0.center.z + $0.half.z > $1.center.z + $1.half.z }
        let markSize = MemoryLayout<MarkData>.stride, boxSize = MemoryLayout<BoxData>.stride
        let boxStart = (marks.count * markSize + 255) & ~255, need = max(256, boxStart + boxes.count * boxSize)
        frame = (frame + 1) % 3
        if (buffers[frame]?.length ?? 0) < need { buffers[frame] = device.makeBuffer(length: need * 2, options: .storageModeShared) }
        guard let data = buffers[frame] else { slots.signal(); return }
        let mp = data.contents().bindMemory(to: MarkData.self, capacity: max(1, marks.count))
        func f(_ p: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(p.x), Float(p.y), Float(p.z), 1) }
        for (i, m) in marks.enumerated() {
            mp[i] = MarkData(p: (f(m.corners.0), f(m.corners.1), f(m.corners.2), f(m.corners.3)), color: SIMD4(m.color, Float(m.alpha)), more: SIMD4(Float(m.kind.rawValue), Float(m.glow), Float(m.a), Float(m.b)))
        }
        let bp = (data.contents() + boxStart).bindMemory(to: BoxData.self, capacity: max(1, boxes.count))
        for (i, b) in boxes.enumerated() {
            bp[i] = BoxData(center: SIMD4(Float(b.center.x), Float(b.center.y), Float(b.center.z), Float(b.angle)), half: SIMD4(Float(b.half.x), Float(b.half.y), Float(b.half.z), Float(b.corner)),
                            color: SIMD4(b.color, Float(b.alpha)), edge: SIMD4(b.edge, 1), more: SIMD4(Float(b.glow), Float(b.phase), b.isWarning ? 1 : 0, 0))
        }

        func pass(_ out: [MTLTexture], clear: Bool, _ body: (MTLRenderCommandEncoder) -> Void) {
            let p = MTLRenderPassDescriptor()
            for (i, o) in out.enumerated() { p.colorAttachments[i].texture = o; p.colorAttachments[i].loadAction = clear ? .clear : .dontCare; p.colorAttachments[i].storeAction = .store; p.colorAttachments[i].clearColor = MTLClearColorMake(0, 0, 0, 0) }
            guard let e = commands.makeRenderCommandEncoder(descriptor: p) else { return }
            body(e); e.endEncoding()
        }
        pass([t.color, t.glow], clear: true) { e in
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0); e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            for i in 0..<3 { e.setFragmentTexture(planes[i], index: i) }
            e.setRenderPipelineState(picture); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            // Marks and boxes in one far-to-near order.
            var m = 0, b = 0
            while m < marks.count || b < boxes.count {
                let nextBox = b < boxes.count ? boxes[b].center.z : -.infinity
                var n = m
                while n < marks.count, marks[n].depth >= nextBox { n += 1 }
                if n > m {
                    e.setRenderPipelineState(mark); e.setVertexBuffer(data, offset: 0, index: 1)
                    e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n - m, baseInstance: m)
                    m = n; continue
                }
                let nextMark = m < marks.count ? marks[m].depth : -.infinity
                var c = b
                while c < boxes.count, boxes[c].center.z > nextMark { c += 1 }
                if c == b { c = b + 1 }
                e.setRenderPipelineState(box); e.setVertexBuffer(data, offset: boxStart, index: 1); e.setFragmentBuffer(data, offset: boxStart, index: 1)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: c - b, baseInstance: b)
                b = c
            }
        }
        if quality.glows {
            func step(_ from: MTLTexture, _ to: MTLTexture, _ dir: SIMD2<Float>?) {
                pass([to], clear: false) { e in
                    e.setRenderPipelineState(dir == nil ? shrink : blur); e.setFragmentTexture(from, index: 0)
                    if var dir { e.setFragmentBytes(&dir, length: 8, index: 0) }
                    e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
            }
            let s = t.small
            step(t.glow, s[0], nil); step(s[0], s[1], SIMD2(1, 0)); step(s[1], s[0], SIMD2(0, 1))
            step(s[0], s[2], nil); step(s[2], s[3], SIMD2(1.3, 0)); step(s[3], s[2], SIMD2(0, 1.3))
        }
        pass([texture], clear: false) { e in
            e.setRenderPipelineState(finishes[texture.pixelFormat] ?? finishes[.bgra8Unorm]!)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setFragmentTexture(t.color, index: 0); e.setFragmentTexture(quality.glows ? t.small[0] : blank, index: 1); e.setFragmentTexture(quality.glows ? t.small[2] : blank, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let present { commands.present(present) }
        let held = keep, image = scene.image
        nonisolated(unsafe) let alive: (Any, Any?) = (held, image)
        commands.addCompletedHandler { [slots, weak self] c in
            _ = alive
            let took = c.gpuEndTime - c.gpuStartTime
            self?.lock.withLock { self?._gpuTime = took }
            slots.signal()
        }
        commands.commit()
        if wait { commands.waitUntilCompleted() }
        cpuTime = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    }

    /// A finished picture, for tests, screenshots and films.
    public func image(_ scene: StageScene, width: Int, height: Int, quality: StageQuality = .high) -> CGImage? {
        guard let pixels = pixels(scene, width: width, height: height, quality: quality) else { return nil }
        let data = Data(pixels) as CFData
        guard let p = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Blue, green, red, alpha for each pixel.
    public func pixels(_ scene: StageScene, width: Int, height: Int, quality: StageQuality = .high) -> [UInt8]? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        draw(scene, to: t, quality: quality, key: "offscreen", wait: true)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        t.getBytes(&out, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return out
    }
}
