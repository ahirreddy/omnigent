public import CoreGraphics

/// Clamps a native window or column without measuring its content.
public enum MinimumSizeLayout {
  /// The proposal with unspecified dimensions read as the minimum, never below it.
  public static func size(for proposal: ControlSizeLimit, minimum: CGSize) -> CGSize {
    CGSize(
      width: max(minimum.width, proposal.width ?? minimum.width),
      height: max(minimum.height, proposal.height ?? minimum.height))
  }
}
