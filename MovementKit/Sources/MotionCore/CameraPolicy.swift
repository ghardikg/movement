import Foundation

/// The phone's own heat report, coolest first.
public enum HeatLevel: Int, Comparable, Sendable {
    case nominal, fair, serious, critical
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Steps the camera down at once when the phone is hot, and back up slowly, so it does not bounce between settings.
public struct ThermalStepper: Sendable {
    /// Seconds the phone must stay cool before each step back up.
    public var coolPeriod = 60.0
    /// 0 is full quality, 1 the next lower setting, 2 the lowest.
    public private(set) var steps = 0
    private var coolSince: Double?

    public init() {}

    @discardableResult public mutating func update(_ heat: HeatLevel, at time: Double) -> Int {
        let needed = heat == .critical ? 2 : heat == .serious ? 1 : 0
        if needed >= steps {
            steps = needed; coolSince = nil
        } else if heat > .fair {
            coolSince = nil
        } else if let since = coolSince {
            if time - since >= coolPeriod { steps -= 1; coolSince = time }
        } else { coolSince = time }
        return steps
    }

    /// The setting to run when `base` is what the camera does while cool.
    public func quality(from base: CameraQuality) -> CameraQuality {
        steps == 0 ? base : steps == 1 ? base.lower ?? base : .p720x30
    }
}

/// The longest shutter time allowed. Short keeps fast hands sharp; a dark room gets twice the light, and more blur.
public struct ShutterGovernor: Sendable {
    public static let fast = 1.0 / 120, slow = 1.0 / 60
    /// Seconds the light must stay low, or good, before changing.
    public var darkAfter = 1.0, brightAfter = 2.0
    public private(set) var limit = Self.fast
    private var since: Double?

    public init() {}

    /// `offset` is how far the picture is from properly exposed, in EV. Negative is too dark.
    @discardableResult public mutating func update(iso: Double, maxISO: Double, offset: Double = 0, at time: Double) -> Double {
        guard maxISO > 0 else { return limit }
        let share = iso / maxISO
        // Going back to the short shutter doubles the ISO, so it must land well under the dark mark.
        let change = limit == Self.fast ? share >= 0.9 || offset < -0.7 : share <= 0.35 && offset > -0.3
        guard change else { since = nil; return limit }
        let start = since ?? time
        since = start
        if time - start >= (limit == Self.fast ? darkAfter : brightAfter) {
            limit = limit == Self.fast ? Self.slow : Self.fast
            since = nil
        }
        return limit
    }
}
