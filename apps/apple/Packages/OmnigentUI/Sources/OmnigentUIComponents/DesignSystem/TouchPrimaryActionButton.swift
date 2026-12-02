#if os(iOS)
  import UIKit

  final class TouchPrimaryActionButton: UIButton {
    override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, window != nil else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }
  }
#endif
