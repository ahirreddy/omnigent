import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The child's layout stays at full height as the visible area expands from its upper edge.
final class RevealLayout: NativeSlot {
  var progress: CGFloat {
    didSet {
      fade(progress)
      invalidateMeasurement()
    }
  }

  init(progress: CGFloat) {
    self.progress = progress
    super.init(frame: .zero)
    clipsToBounds = true
    fade(progress)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let content else { return .zero }
    let size = content.contentSizeThatFits(width: limit.width)
    return CGSize(width: size.width, height: size.height * progress)
  }

  override func arrange(in rect: CGRect) {
    guard let content else { return }
    let size = content.contentSizeThatFits(width: rect.width)
    content.place(
      in: CGRect(origin: rect.origin, size: CGSize(width: rect.width, height: size.height)))
  }
}
