#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileSessionFamilyDisclosure {
    let sessionID: String
    let isExpanded: Bool
    let toggle: @MainActor () -> Void

    func configure(_ button: TouchPrimaryActionButton, environment: NativeViewContext) {
      button.isEnabled = environment.isEnabled
      button.contentHorizontalAlignment = .leading
      button.isPointerInteractionEnabled = true
      button.accessibilityIdentifier = "session-family-toggle-\(sessionID)"
      button.accessibilityValue = isExpanded ? "Expanded" : "Collapsed"
      button.accessibilityLabel = isExpanded ? "Collapse session family" : "Expand session family"
      button.toolTip = button.accessibilityLabel
      button.tintColor = Theme.mutedText.resolve(in: environment)
      button.semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let symbol = isExpanded ? "chevron.down" : "chevron.forward"
      let configuration = UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
      button.setImage(UIImage(systemName: symbol, withConfiguration: configuration), for: .normal)
    }
  }
#endif
