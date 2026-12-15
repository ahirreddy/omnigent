import Foundation
import Testing

@testable import OmnigentTerminalUI

struct TerminalMomentumTests {
  @Test("The same flick travels the same distance at 60, 120 and changing refresh rates")
  func variableCadence() {
    let frame = 1.0 / 120
    for speed: CGFloat in [900, -900] {
      var original = TerminalMomentum(velocity: speed)
      #expect(abs(original.step(timestamp: 0, target: 2 * frame) - speed * 0.94 / 60) < 1e-8)
      for steps in [[2], [1], [1, 2, 4, 1]] {
        var motion = TerminalMomentum(velocity: speed)
        var distance: CGFloat = 0
        var time = 0.0
        for index in 0..<180 where !motion.isFinished {
          time += Double(steps[index % steps.count]) * frame
          distance += motion.step(timestamp: index == 0 ? 0 : time - frame, target: time)
          if abs(time - 0.2) < 1e-8 {
            let expected = speed * 0.94 * (1 - pow(0.94, 12)) / (60 * 0.06)
            #expect(abs(distance - expected) < 1e-8)
          }
        }
        #expect(motion.isFinished)
        let expected = (abs(speed) - 20) * 0.94 / (60 * 0.06)
        #expect(distance.sign == speed.sign)
        #expect(abs(abs(distance) - expected) < 1e-8)
      }
    }
  }

  @Test("A slow release, repeated target or suspended view produces no extra scroll")
  func stops() {
    #expect(TerminalMomentum(velocity: 60).isFinished)
    var motion = TerminalMomentum(velocity: 800)
    #expect(motion.step(timestamp: 0, target: 0.01) > 0)
    #expect(motion.step(timestamp: 0, target: 0.01) == 0)
    #expect(motion.step(timestamp: 5, target: 5.01) == 0)
    #expect(motion.isFinished)
  }
}
