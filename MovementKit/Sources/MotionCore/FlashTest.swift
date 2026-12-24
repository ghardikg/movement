import Foundation

/// Works out how late a screen is by flashing it and watching it with the camera.
public enum FlashTest {
    public struct Result: Sendable, Equatable {
        /// Seconds from drawing a flash to the camera seeing it.
        public var delay: Double
        /// Half the spread between the quickest and slowest flash.
        public var spread: Double
        public var seen: Int
        public var shown: Int
    }

    /// Flash start times, irregular so one flash cannot be mistaken for another.
    public static func schedule(count: Int = 10, seed: UInt64) -> [Double] {
        var rng = SeededRandom(seed), t = 1.0
        return (0..<count).map { _ in defer { t += Double.random(in: 0.65...1.05, using: &rng) }; return t }
    }
    public static let flashLength = 0.25

    /// `flashes`: when each flash was drawn. `light`: camera brightness, 0...1, with capture times on the same clock.
    /// Nil when the camera did not clearly see the screen.
    public static func measure(flashes: [Double], light: [(time: Double, value: Double)]) -> Result? {
        guard flashes.count >= 4, light.count > 20 else { return nil }
        let sorted = light.map(\.value).sorted()
        let dark = sorted[sorted.count / 10], bright = sorted[sorted.count * 95 / 100]
        guard bright - dark > 0.04 else { return nil }
        let middle = (dark + bright) / 2
        var delays: [Double] = []
        for (i, f) in flashes.enumerated() {
            let end = i + 1 < flashes.count ? flashes[i + 1] : f + 0.6
            // The first rise through the middle after the flash was drawn, placed between frames.
            for (a, b) in zip(light, light.dropFirst()) where b.time > f && b.time < min(end, f + 0.6) && a.value < middle && b.value >= middle {
                let u = (middle - a.value) / max(b.value - a.value, 1e-6)
                let t = a.time + (b.time - a.time) * u
                if t >= f - 0.005 { delays.append(t - f); break }
            }
        }
        guard delays.count >= max(4, flashes.count * 6 / 10) else { return nil }
        delays.sort()
        let result = Result(delay: delays[delays.count / 2], spread: (delays[delays.count * 9 / 10] - delays[delays.count / 10]) / 2,
                            seen: delays.count, shown: flashes.count)
        // Wildly different answers mean it saw something else, such as a lamp or a person moving.
        return result.spread < 0.06 ? result : nil
    }
}
