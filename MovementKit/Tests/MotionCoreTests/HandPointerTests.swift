import Foundation
import simd
import Testing
@testable import MotionCore

@Suite struct HandPointerTests {
    func pose(_ hands: [Side: Vec], id: Int = 0, time: Double) -> PlayerPose {
        var b = SyntheticBody(home: Vec(0.9, 0.3), torso: 0.2); b.hands = hands
        var out = JointMap<TrackedJoint>(); let j = b.joints()
        for k in Joint.allCases { out[k] = j[k].map { TrackedJoint(position: $0, velocity: .zero, confidence: 0.8, isInferred: false) } }
        return PlayerPose(id: id, time: time, joints: out, torso: 0.2, isVisible: true)
    }
    let rest = Vec(0.45, -1.25)

    @Test func aRaisedHandCoversTheScreen() {
        var p = HandPointer(), t = 0.0
        func hold(_ v: Vec) -> Vec? { for _ in 0..<60 { t += 1 / 30; p.update([pose([.left: Vec(-0.45, -1.25), .right: v], time: t)], time: t) }; return p.cursor?.at }
        #expect(hold(rest) == nil, "a hanging arm must not point")
        let a = hold(Vec(-0.1, 0.45))!, b = hold(Vec(1.35, -0.4))!
        #expect(a.x < 0.15 && a.y < 0.2); #expect(b.x > 0.85 && b.y > 0.8)
        #expect(hold(rest) == nil)
    }
    @Test func theFirstPlayerKeepsThePointer() {
        var p = HandPointer(), t = 0.0
        for i in 0..<90 { t += 1 / 30; p.update([pose([.left: Vec(-0.45, -1.25), .right: i < 30 ? rest : Vec(0.6, 0.9)], id: 0, time: t), pose([.left: Vec(-0.45, -1.25), .right: Vec(0.6, 0.2)], id: 1, time: t)], time: t) }
        #expect(p.cursor?.player == 1)
    }
    @Test func dwellNeedsTimeAndDoesNotRepeat() {
        var d = DwellSelector(duration: 1), t = 0.0, got: [String] = []
        func over(_ s: String?, _ n: Int) { for _ in 0..<n { t += 1 / 30; if let x = d.update(over: s, time: t) { got.append(x) } } }
        over("a", 6); over("b", 6); over("c", 6); #expect(got.isEmpty, "passing over things must not choose them")
        over("a", 120); #expect(got == ["a"], "holding on must not press again"); over(nil, 10); over("a", 50); #expect(got == ["a", "a"])
        over("b", 25); over(nil, 3); over("b", 25); #expect(got == ["a", "a", "b"], "a short slip must not start over")
    }
    @Test func pausePoseIsHeldAndUnlikePlaying() {
        var b = PoseButtons(), t = 0.0, got: [PoseButtons.Button] = []
        func hold(_ l: Vec, _ r: Vec, _ s: Double) { for _ in 0..<Int(s * 30) { t += 1 / 30; if let x = b.update([pose([.left: l, .right: r], time: t)], time: t) { got.append(x) } } }
        let down = Vec(-0.36 - 0.9, -0.9)
        hold(down, rest, 0.8); hold(Vec(-0.45, -1.25), rest, 1); #expect(got.isEmpty)
        hold(down, rest, 3); #expect(got == [.pause])
        hold(Vec(-0.4, 1.24), Vec(0.4, 1.24), 2); #expect(got == [.pause, .again])
        got = []; hold(Vec(-1.5, 0), Vec(1.5, 0), 3); hold(Vec(-0.1, 0.04), Vec(0.1, 0.04), 3); hold(Vec(-0.45, -1.25), rest, 3); #expect(got.isEmpty)
    }
}
