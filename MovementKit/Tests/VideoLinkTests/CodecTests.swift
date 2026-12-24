import CoreVideo
import Foundation
import MotionCore
import PoseLink
import Testing
@testable import VideoLink

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T
    init(_ v: T) { self.v = v }
    func with<R>(_ f: (inout T) -> R) -> R { lock.withLock { f(&v) } }
    var value: T { with { $0 } }
}

/// A gradient with a moving box, like the camera's own format.
func picture(_ n: Int, width: Int = 1280, height: Int = 720) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
    let b = made!
    CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let y = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
    for j in 0..<height { for i in 0..<width { y[j * row + i] = UInt8(i * 255 / width) } }
    let left = 100 + n * 8 % (width - 300)
    for j in height / 3..<height * 2 / 3 { memset(y + j * row + left, 255, 120) }
    memset(CVPixelBufferGetBaseAddressOfPlane(b, 1)!, 128, CVPixelBufferGetBytesPerRowOfPlane(b, 1) * height / 2)
    return b
}

/// Mean difference in brightness between two pictures of any size, 0...255.
func difference(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
    CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    func at(_ p: CVPixelBuffer, _ u: Double, _ v: Double) -> Double {
        let base = CVPixelBufferGetBaseAddressOfPlane(p, 0)!.assumingMemoryBound(to: UInt8.self)
        return Double(base[Int(v * Double(CVPixelBufferGetHeight(p))) * CVPixelBufferGetBytesPerRowOfPlane(p, 0) + Int(u * Double(CVPixelBufferGetWidth(p)))])
    }
    var sum = 0.0
    for i in 0..<50 { for j in 0..<50 { let u = (Double(i) + 0.5) / 50, v = (Double(j) + 0.5) / 50; sum += abs(at(a, u, v) - at(b, u, v)) } }
    return sum / 2500
}

private func until(_ seconds: Double = 5, _ test: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if test() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
    return test()
}

@Suite(.serialized) struct CodecTests {
    @Test(arguments: VideoCodec.allCases) func picturesSurviveTheHardwareCodec(_ codec: VideoCodec) async throws {
        let frames = Box<[EncodedFrame]>([]), seen = Box<[VideoDecoder.Decoded]>([]), failures = Box(0)
        let encoder = VideoEncoder(codec: codec) { f in frames.with { $0.append(f) } }
        let decoder = VideoDecoder(onPicture: { d in seen.with { $0.append(d) } }, onFailure: { failures.with { $0 += 1 } })
        for n in 0..<20 {
            if n == 10 { encoder.requestKeyframe() }
            encoder.encode(picture(n), time: 5 + Double(n) / 60)
            #expect(await until { frames.value.count == n + 1 })
        }
        let all = frames.value
        #expect(all.map(\.time) == (0..<20).map { 5 + Double($0) / 60 })
        #expect(all.indices.filter { all[$0].isKey } == [0, 10] && all.allSatisfy { $0.codec == codec })
        // Leave out one that nothing builds on, when the chip makes such frames.
        let spare = all.indices.first { i in i > 0 && i + 1 < all.count && all[i + 1].back == 2 }
        for (i, f) in all.enumerated() where i != spare { decoder.decode(f) }
        let expected = 20 - (spare == nil ? 0 : 1)
        #expect(await until { seen.value.count == expected } && failures.value == 0)
        for d in seen.value {
            #expect(CVPixelBufferGetPixelFormatType(d.picture.buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange && CVPixelBufferGetIOSurface(d.picture.buffer) != nil)
            #expect(difference(d.picture.buffer, picture(Int(((d.time - 5) * 60).rounded()))) < 4)
        }
    }

    @Test func sizeAndRateChangeWhileRunning() async {
        let frames = Box<[EncodedFrame]>([]), sizes = Box<[Int]>([])
        let encoder = VideoEncoder { f in frames.with { $0.append(f) } }
        let decoder = VideoDecoder(onPicture: { d in sizes.with { $0.append(d.picture.height) } }, onFailure: {})
        let big = picture(0, width: 1920, height: 1080)
        for (n, rung) in [3, 3, 0, 0, 5, 5].enumerated() {
            encoder.apply(VideoRung.ladder[rung]); encoder.encode(big, time: Double(n + 1))
            #expect(await until { frames.value.count == n + 1 })
        }
        frames.value.forEach(decoder.decode)
        #expect(await until { sizes.value == [1080, 1080, 720, 720, 1080, 1080] })
        #expect(frames.value.map(\.isKey) == [true, false, true, false, true, false])
        // Never enlarged.
        encoder.encode(picture(0, width: 640, height: 360), time: 9)
        #expect(await until { frames.value.count == 7 })
        decoder.decode(frames.value[6])
        #expect(await until { sizes.value.last == 360 })
    }

    @Test func aBusyEncoderDropsInsteadOfQueueing() async {
        let frames = Box(0), encoder = VideoEncoder { _ in frames.with { $0 += 1 } }
        let p = picture(0, width: 1920, height: 1080), start = videoClock()
        let taken = (0..<200).filter { encoder.encode(p, time: Double($0 + 1)) }.count
        #expect(videoClock() - start < 0.1 && taken < 100)
        #expect(await until { frames.value == taken } && encoder.totals.dropped == 200 - taken)
    }

    @Test func damagedDataAsksForAKeyframeAndRecovers() async {
        let frames = Box<[EncodedFrame]>([]), seen = Box(0), failures = Box(0)
        let encoder = VideoEncoder { f in frames.with { $0.append(f) } }
        let decoder = VideoDecoder(onPicture: { _ in seen.with { $0 += 1 } }, onFailure: { failures.with { $0 += 1 } })
        for n in 0..<4 { if n == 2 { encoder.requestKeyframe() }; encoder.encode(picture(n), time: Double(n + 1)); #expect(await until { frames.value.count == n + 1 }) }
        var bad = frames.value[0]; bad.data = Data([3, 0, 200, 1, 2])
        decoder.decode(frames.value[1]); decoder.decode(bad)
        bad.data = ParameterSets.pack([Data([1, 2, 3]), Data([4])]) + Data(count: 50)
        decoder.decode(bad)
        #expect(failures.value == 3 && seen.value == 0)
        decoder.decode(frames.value[2]); decoder.decode(frames.value[3])
        #expect(await until { seen.value == 2 })
    }

    /// The whole way with real sockets and encryption on this machine: pictures and bodies in, pairs out.
    @Test func picturesAndBodiesArriveTogetherOverTheLink() async throws {
        let host = BodyHost(identity: LinkIdentity(name: "Mac")), client = BodyClient(identity: LinkIdentity(name: "Phone")), out = Box<[PairedBodies]>([])
        let receiver = VideoReceiver(reply: { [weak host] in host?.sendVideoReply($0) }, output: { p in out.with { $0.append(p) } })
        let sender = VideoSender(send: { [weak client] in client?.sendVideo($0) ?? false })
        host.onVideo = { receiver.take(piece: $0, offset: $2, at: $1) }
        host.onMessage = { d, now, offset in for s in BodyPacket(d)?.samples ?? [] { receiver.take(s, aspect: 16.0 / 9, offset: offset, at: now) } }
        client.onVideoReply = { sender.hear($0) }
        host.start(); client.start()
        defer { host.stop(); client.stop() }
        #expect(await until { host.pairingCode() != nil })
        var code = try #require(host.pairingCode())
        code.addresses = ["127.0.0.1"]
        #expect(!client.sendVideo([Data([1])]))
        client.connect(with: code)
        #expect(await until { client.send(Data([0])) })
        let pictures = (0..<8).map { VideoPicture(picture($0)) }
        // Nothing is sent until the Mac asks.
        sender.add(pictures[0].buffer, time: videoClock())
        #expect(sender.mode == nil)
        sender.isOn = true
        for n in 0..<120 {
            let time = videoClock()
            sender.add(pictures[n % 8].buffer, time: time)
            client.send(BodyPacket(sentAt: time, aspect: 16.0 / 9, samples: [BodySample(time: time, bodies: [], cameraDelay: 0, inference: 0, light: 0)]).encoded())
            try await Task.sleep(for: .milliseconds(16))
        }
        let all = out.value, paired = all.filter { $0.picture != nil }
        #expect(all.count > 110 && paired.count > 90)
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.sample.time < $1.sample.time })
        let s = receiver.stats()
        #expect(s.framesPerSecond > 30 && s.width == 1280 && s.height == 720 && (s.encode ?? 0) > 0 && s.total ?? 999 < 100)
        #expect(s.codec == .hevc || s.codec == .h264)
    }
}
