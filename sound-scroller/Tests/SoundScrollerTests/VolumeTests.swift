import Testing
@testable import SoundScroller

@Test func wheelStepsAndBounds() {
    #expect(Volume.step(0.5, direction: 1) == 0.5625)
    #expect(Volume.step(0.5, direction: -1) == 0.4375)
    #expect(Volume.step(1, direction: 1) == 1)
    #expect(Volume.step(0, direction: -1) == 0)
}
