#if os(iOS)
  public import UIKit

  /// Routes VoiceOver activation to the same primary action as a tap.
  public class TouchPrimaryActionButton: UIButton {
    public override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, window != nil else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }
  }
#endif
