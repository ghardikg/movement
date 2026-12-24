import Foundation
import Testing
@testable import PoseLink

@Suite struct LinkTests {
    @Test func timesSurviveTheTrip() {
        let d = PoseLink.packet(.pong, PoseLink.bytes(123.456) + PoseLink.bytes(-7))
        #expect(PoseLink.seconds(d, at: 1) == 123.456)
        #expect(PoseLink.seconds(d, at: 9) == -7)
        #expect(PoseLink.seconds(d, at: 12) == nil)
    }
}
