public import AppKit
public import OmnigentPlatform

/// Reports the window minimum without measuring its entire content on each streamed update.
public final class WindowMinimumSize: NativeLayoutView {
  private let minimum: CGSize

  /// Places the supplied content in the available window area.
  public init(_ minimum: CGSize, content: () -> NSView) {
    self.minimum = minimum
    super.init(frame: CGRect(origin: .zero, size: minimum))
    addSubview(content())
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    MinimumSizeLayout.size(for: limit, minimum: minimum)
  }
}
