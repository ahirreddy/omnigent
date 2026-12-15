public import QuartzCore

/// Request ProMotion during interactive work. The display and system power policy set the pace.
public enum DisplayCadence {
  /// Prefer 120 Hz while allowing slower displays and power-saving modes to set a lower rate.
  public static var interactive: CAFrameRateRange {
    CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
  }
}
