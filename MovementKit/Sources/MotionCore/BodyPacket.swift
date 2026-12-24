import Foundation

/// Detected bodies on their way from the phone to the Mac.
public struct BodySample: Sendable {
    /// Capture time on the sender's clock.
    public var time: Double
    public var bodies: [RawPose]
    /// Seconds.
    public var cameraDelay: Double, inference: Double
    /// Average picture brightness, 0...1, for the screen delay test.
    public var light: Double
    public init(time: Double, bodies: [RawPose], cameraDelay: Double, inference: Double, light: Double) {
        self.time = time; self.bodies = bodies; self.cameraDelay = cameraDelay; self.inference = inference; self.light = light
    }
}

/// Each packet repeats the previous frame, so one lost packet loses nothing. Two bodies twice is about 400 bytes.
public struct BodyPacket: Sendable {
    public var sentAt: Double
    public var aspect: Double
    /// Oldest first.
    public var samples: [BodySample]
    public init(sentAt: Double, aspect: Double, samples: [BodySample]) { self.sentAt = sentAt; self.aspect = aspect; self.samples = samples }

    public func encoded() -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        func ms(_ v: Double) -> UInt16 { UInt16(max(0, min(65_000, (v * 100_000).rounded()))) }
        func place(_ v: Double) -> Int16 { Int16(max(-32_000, min(32_000, (v * 8192).rounded()))) }
        put(UInt8(1)); put(sentAt.bitPattern); put(Float(aspect).bitPattern); put(UInt8(min(samples.count, 3)))
        for s in samples.suffix(3) {
            put(s.time.bitPattern); put(ms(s.cameraDelay)); put(ms(s.inference)); put(byte(s.light)); put(UInt8(min(s.bodies.count, 4)))
            for b in s.bodies.prefix(4) {
                var mask: UInt16 = b.signature == nil ? 0 : 1 << 15
                for j in Joint.allCases where b.joints[j] != nil { mask |= 1 << UInt16(j.rawValue) }
                put(mask)
                if let c = b.signature { put(byte(c.x)); put(byte(c.y)); put(byte(c.z)) }
                for j in Joint.allCases { if let p = b.joints[j] { put(place(p.position.x)); put(place(p.position.y)); put(byte(p.confidence)) } }
            }
        }
        return d
    }

    /// Nil for anything malformed.
    public init?(_ data: Data) {
        var bytes = data[...]
        func get<T: FixedWidthInteger>(_: T.Type) -> T? {
            let n = MemoryLayout<T>.size
            guard bytes.count >= n else { return nil }
            var v: T = 0
            withUnsafeMutableBytes(of: &v) { $0.copyBytes(from: bytes.prefix(n)) }
            bytes = bytes.dropFirst(n)
            return T(littleEndian: v)
        }
        func unit() -> Double? { get(UInt8.self).map { Double($0) / 255 } }
        guard get(UInt8.self) == 1, let sent = get(UInt64.self).map(Double.init(bitPattern:)), sent.isFinite,
              let shape = get(UInt32.self).map(Float.init(bitPattern:)), shape.isFinite, shape > 0.2, shape < 5,
              let count = get(UInt8.self), count <= 3 else { return nil }
        sentAt = sent; aspect = Double(shape); samples = []
        for _ in 0..<count {
            guard let time = get(UInt64.self).map(Double.init(bitPattern:)), time.isFinite, let camera = get(UInt16.self),
                  let inference = get(UInt16.self), let light = unit(), let n = get(UInt8.self), n <= 4 else { return nil }
            var bodies: [RawPose] = []
            for _ in 0..<n {
                guard let mask = get(UInt16.self) else { return nil }
                var pose = RawPose()
                if mask & (1 << 15) != 0 {
                    guard let a = unit(), let b = unit(), let c = unit() else { return nil }
                    pose.signature = SIMD3(a, b, c)
                }
                for j in Joint.allCases where mask & (1 << UInt16(j.rawValue)) != 0 {
                    guard let x = get(Int16.self), let y = get(Int16.self), let c = unit() else { return nil }
                    pose.joints[j] = JointSample(Vec(Double(x) / 8192, Double(y) / 8192), confidence: c)
                }
                bodies.append(pose)
            }
            samples.append(BodySample(time: time, bodies: bodies, cameraDelay: Double(camera) / 100_000, inference: Double(inference) / 100_000, light: light))
        }
    }
}
