import Foundation

/// Vertical touch momentum in points per second, integrated between presentation times.
struct TerminalMomentum {
  private var velocity: CGFloat
  private var previousTarget: TimeInterval?

  init(velocity: CGFloat) {
    self.velocity = velocity.isFinite && abs(velocity) > 60 ? velocity : 0
  }

  var isFinished: Bool { velocity == 0 }

  mutating func step(timestamp: TimeInterval, target: TimeInterval) -> CGFloat {
    let elapsed = target - (previousTarget ?? timestamp)
    guard elapsed.isFinite, elapsed <= 0.1 else {
      // Do not replay a fling when the app resumes after being suspended.
      velocity = 0
      return 0
    }
    guard elapsed > 0, !isFinished else { return 0 }
    previousTarget = target
    // The sum of the 60 Hz steps, including fractional steps at other refresh rates.
    let retention: CGFloat = 0.94
    let speed = abs(velocity)
    let remaining = max(20, speed * pow(retention, elapsed * 60))
    let direction: CGFloat = velocity.sign == .minus ? -1 : 1
    velocity = remaining > 20 ? remaining * direction : 0
    return direction * (speed - remaining) * retention / (60 * (1 - retention))
  }
}
