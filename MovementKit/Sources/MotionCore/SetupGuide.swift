import Foundation
import simd

/// Tells players where to stand and how to aim the camera. A warning is advice; only a bad check holds the game back.
public struct SetupGuide: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable { case bodyInFrame, head, feet, distance, centred, light, angle, players }
    public enum State: Int, Comparable, Sendable {
        case ok, warn, bad
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }
    public struct Check: Sendable, Equatable {
        public var kind: Kind, state: State
        /// What to do about it. Empty when fine.
        public var text: String
    }
    /// A place to stand, in mirror space.
    public struct Zone: Sendable, Equatable {
        /// Counted from the left of the TV. Not a player's id: whoever stands furthest left takes the first.
        public var index: Int
        public var min: Vec, max: Vec
        public var center: Vec { (min + max) / 2 }
    }

    /// One per kind, in the order of `Kind`.
    public var checks: [Check]
    /// The one thing to do now.
    public var instruction: String
    public var isReady: Bool
    public var zones: [Zone]
    /// Rough metres to the camera by player id. Empty when the field of view is unknown.
    public var distances: [Int: Double]

    public subscript(_ kind: Kind) -> State { checks.first { $0.kind == kind }?.state ?? .ok }

    public static let readyText = "Ready to play"

    /// Body proportions in torsos, matching a typical adult.
    private static let crownAboveNose = 0.35, crownAboveNeck = 0.72, soleBelowAnkle = 0.15, soleBelowHips = 1.8

    /// - Parameters:
    ///   - light: average picture brightness 0...1, or nil when it was not measured.
    ///   - fieldOfView: degrees across the picture, for the distance estimate.
    ///   - tilt: degrees the camera points above the horizon, if the phone's motion sensor is read.
    public init(poses: [PlayerPose], aspect: Double, light: Double?, players wanted: Int, fieldOfView: Double? = nil, tilt: Double? = nil) {
        let wanted = Swift.max(1, wanted)
        zones = Self.zones(aspect: aspect, players: wanted)
        // Bystanders are usually further back, so the biggest bodies are the players.
        let seen = poses.filter { $0.isVisible && $0.torso > 0 }.sorted { $0.torso > $1.torso }.prefix(wanted)
            .sorted { Self.middle($0).x < Self.middle($1).x }
        var found: [Kind: Check] = [:]
        func note(_ kind: Kind, _ state: State, _ text: String) {
            if state > found[kind]?.state ?? .ok { found[kind] = Check(kind: kind, state: state, text: text) }
        }

        if let light {
            if light < 0.08 { note(.light, .bad, "Turn on a light") } else if light < 0.16 { note(.light, .warn, "Turn on a light") }
        }
        if seen.isEmpty {
            note(.players, .bad, "Stand where the camera can see you")
            for k in [Kind.bodyInFrame, .head, .feet, .distance, .centred] { note(k, .bad, "Stand where the camera can see you") }
        } else if seen.count < wanted {
            let missing = (0..<wanted).first { id in !seen.contains { $0.id == id } } ?? seen.count
            note(.players, .bad, "Waiting for player \(missing + 1)")
        }
        for (i, pose) in seen.enumerated() {
            // With someone missing, the one player there may still pick a side.
            let zone = seen.count < wanted ? zones.min { abs($0.center.x - Self.middle(pose).x) < abs($1.center.x - Self.middle(pose).x) }! : zones[i]
            Self.look(at: pose, zone: zone, share: aspect / Double(wanted), who: wanted > 1 ? "Player \(pose.id + 1): " : "", note)
        }
        if found[.angle] == nil, let tilt, abs(tilt) > 20 { note(.angle, .warn, tilt > 0 ? "Tilt the camera down" : "Tilt the camera up") }

        checks = Kind.allCases.map { found[$0] ?? Check(kind: $0, state: .ok, text: "") }
        isReady = !checks.contains { $0.state == .bad }
        // Too dark to see makes every other check unreliable. Merely dim can wait.
        let order: [Kind] = (found[.light]?.state == .bad ? [.light] : []) + [.players, .distance, .angle, .feet, .head, .centred, .bodyInFrame, .light]
        let first = [State.bad, .warn].lazy.compactMap { s in order.first { found[$0]?.state == s } }.first
        instruction = first.flatMap { found[$0]?.text } ?? Self.readyText

        distances = [:]
        if let fieldOfView { for p in seen { distances[p.id] = FieldOfView.distance(torso: p.torso, aspect: aspect, degrees: fieldOfView) } }
    }

    /// Side by side, with a gap between them.
    static func zones(aspect: Double, players: Int) -> [Zone] {
        let share = aspect / Double(players), width = Swift.min(0.6, share * 0.92)
        return (0..<players).map { i in
            let x = share * (Double(i) + 0.5)
            return Zone(index: i, min: Vec(x - width / 2, 0.15), max: Vec(x + width / 2, 0.87))
        }
    }

    private static func sure(_ p: PlayerPose, _ j: Joint) -> Vec? { p.joints[j].flatMap { $0.confidence >= 0.3 ? $0.position : nil } }
    private static func neck(_ p: PlayerPose) -> Vec? { sure(p, .neck) ?? midpoint(sure(p, .leftShoulder), sure(p, .rightShoulder)) }
    private static func hips(_ p: PlayerPose) -> Vec? { sure(p, .root) ?? midpoint(sure(p, .leftHip), sure(p, .rightHip)) }
    private static func middle(_ p: PlayerPose) -> Vec { midpoint(neck(p), hips(p)) ?? .zero }

    private static func look(at p: PlayerPose, zone: Zone, share: Double, who: String, _ note: (Kind, State, String) -> Void) {
        guard let neck = neck(p), let hips = hips(p) else { return note(.bodyInFrame, .bad, who + "Stand where the camera can see you") }
        let t = p.torso, nose = sure(p, .nose)
        let ankle = [Joint.leftAnkle, .rightAnkle].compactMap { sure(p, $0) }.map(\.y).max()
        // Parts out of view are placed by body proportions, to tell a badly aimed camera from someone too close.
        let crown = nose.map { $0.y - crownAboveNose * t } ?? neck.y - crownAboveNeck * t
        let sole = ankle.map { $0 + soleBelowAnkle * t } ?? hips.y + soleBelowHips * t
        let height = sole - crown

        if height > 0.88 { note(.distance, .bad, who + "Step back") }
        else if height > 0.8 { note(.distance, .warn, who + "Step back slightly") }
        else if height < 0.45 { note(.distance, .bad, who + "Step closer") }
        else if height < 0.6 { note(.distance, .warn, who + "Step closer slightly") }

        let head: State = crown < -0.02 ? .bad : crown < 0.02 || nose == nil ? .warn : .ok
        note(.head, head, who + (crown < 0.02 ? "Your head is outside the frame" : "Face the camera"))
        let feet: State = ankle.map { $0 > 1 ? .bad : sole > 1 ? .warn : .ok } ?? .bad
        note(.feet, feet, who + (sole > 0.93 ? "Your feet are outside the frame" : "Your feet are hidden"))

        // The body would fit, so aiming the camera helps more than moving.
        if height <= 0.88 {
            if crown < 0.02, sole < 0.9 { note(.angle, head, "Tilt the camera up") }
            if sole > 1, crown > 0.1 { note(.angle, feet, "Tilt the camera down") }
        }

        // The TV is a mirror: too far to its right is too far to the player's own right.
        let off = (neck.x + hips.x) / 2 - zone.center.x, half = (zone.max.x - zone.min.x) / 2
        // Alone there is room to wander as long as stretched arms stay in view. Two players each keep to their own half.
        let limit = max(min(max(half, share / 2 - 1.5 * t), share / 2 - 0.5 * t), 0.02)
        let centred: State = abs(off) > limit ? .bad : abs(off) > min(half / 2, limit) ? .warn : .ok
        note(.centred, centred, who + (off > 0 ? "Move left" : "Move right"))
        note(.bodyInFrame, max(head, feet, centred), who + "Get your whole body into view")
    }
}

/// Keeps the instruction readable while the checks flicker from frame to frame.
public struct SetupGuideSmoother: Sendable {
    public var holdInstruction = 0.4, holdReady = 1.0
    private var shown: String?
    private var ready = false
    /// When the new guide last agreed with what is shown, and since when it has been ready.
    private var agreedAt = 0.0, readySince: Double?, readyAt = 0.0, last = 0.0

    public init() {}

    /// The same guide with a steady instruction and readiness. Everything else passes through.
    public mutating func update(_ guide: SetupGuide, at time: Double) -> SetupGuide {
        // Another camera or clock: start over.
        if time < last { let (i, r) = (holdInstruction, holdReady); self = Self(); holdInstruction = i; holdReady = r }
        last = time

        if guide.isReady {
            let since = readySince ?? time
            readySince = since; readyAt = time
            if time - since >= holdReady { ready = true }
        } else {
            readySince = nil
            // One lost frame does not take readiness away.
            if time - readyAt >= holdInstruction { ready = false }
        }

        // "Ready to play" waits for real readiness, so the words and the flag never disagree.
        let early = guide.instruction == SetupGuide.readyText && !ready
        if shown == nil {
            shown = early ? "Hold still" : guide.instruction; agreedAt = time
        } else if guide.instruction == shown {
            agreedAt = time
        } else if time - agreedAt >= holdInstruction, !early {
            shown = guide.instruction; agreedAt = time
        }
        var out = guide
        out.instruction = shown ?? guide.instruction
        out.isReady = ready
        return out
    }
}
