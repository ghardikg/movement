import Foundation

/// Where the time goes between a move and the picture. Each stage is timed on its own.
public enum LatencyStage: Int, CaseIterable, Sendable {
    /// Shutter to the frame reaching the app, by the camera's own timestamps.
    case camera
    case inference
    /// Phone to Mac. Uses two clocks, so it is only as good as their synchronisation.
    case network
    /// Tracking, game rules and hand-over to the screen code.
    case processing
    /// Newest pose waiting for, and being drawn into, the next frame.
    case rendering
    /// Shutter to drawn, timed directly instead of added up.
    case total

    public var name: String {
        switch self {
        case .camera: "Camera"
        case .inference: "Body detection"
        case .network: "Network"
        case .processing: "Tracking and game"
        case .rendering: "Drawing"
        case .total: "Move to drawn picture"
        }
    }
}

public struct StageTiming: Sendable, Equatable {
    /// Milliseconds.
    public var median: Double, worst: Double
}

/// Keeps the last few seconds of every stage.
public final class LatencyTracker {
    private var samples: [LatencyStage: [(at: Double, value: Double)]] = [:]
    private let window: Double
    public init(window: Double = 3) { self.window = window }

    /// `seconds` may be slightly negative when two clocks are compared. That is kept, not hidden.
    public func add(_ stage: LatencyStage, _ seconds: Double, at time: Double) {
        guard seconds.isFinite, abs(seconds) < 5 else { return }
        samples[stage, default: []].append((time, seconds))
        if let first = samples[stage]?.first, first.at < time - window * 1.5 { samples[stage]?.removeAll { $0.at < time - window } }
    }

    public func timing(_ stage: LatencyStage, at time: Double) -> StageTiming? {
        let v = (samples[stage] ?? []).filter { $0.at >= time - window }.map(\.value).sorted()
        guard !v.isEmpty else { return nil }
        return StageTiming(median: v[v.count / 2] * 1000, worst: v[min(v.count - 1, v.count * 95 / 100)] * 1000)
    }

    public func reset() { samples = [:] }
}
