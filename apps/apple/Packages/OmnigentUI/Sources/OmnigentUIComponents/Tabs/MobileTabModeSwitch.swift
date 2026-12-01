#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileTabButton: UIButton {
    override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, window != nil else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }
  }

  final class MobileTabModeSwitch: UIView {
    private var choices: [UIButton] = []
    var choose: ((SessionViewMode) -> Void)?
    var accessibilityButtons: [UIButton] { choices }

    override init(frame: CGRect) {
      super.init(frame: frame)
      layer.cornerRadius = TabViewModeSwitch.radius + 1
      accessibilityIdentifier = TabViewModeSwitch.groupIdentifier
      accessibilityLabel = TabViewModeSwitch.label
      for side in SessionViewMode.allCases {
        let button = MobileTabButton(type: .system)
        button.isPointerInteractionEnabled = true
        button.accessibilityLabel = side.title
        button.accessibilityIdentifier = TabViewModeSwitch.identifier(side)
        button.toolTip = TabViewModeSwitch.help(side)
        button.setImage(
          UIImage(
            systemName: side.systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
          for: .normal)
        button.layer.cornerRadius = TabViewModeSwitch.radius
        button.addAction(
          UIAction { [weak self] _ in self?.choose?(side) }, for: .primaryActionTriggered)
        addSubview(button)
        choices.append(button)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ mode: SessionViewMode, in environment: EnvironmentValues) {
      let accent = UIColor(Theme.accent.resolve(in: environment))
      backgroundColor = UIColor(ThemeColor.hover.resolve(in: environment))
      for (side, button) in zip(SessionViewMode.allCases, choices) {
        let selected = side == mode
        button.accessibilityValue = selected ? TabViewModeSwitch.shown : nil
        button.accessibilityTraits = selected ? [.button, .selected] : [.button]
        button.tintColor = selected ? accent : .tertiaryLabel
        button.backgroundColor = selected ? accent.withAlphaComponent(0.18) : .clear
        button.layer.borderWidth = selected ? 1 : 0
        button.layer.borderColor = accent.withAlphaComponent(0.45).cgColor
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let side = TabViewModeSwitch.side
      for (index, button) in choices.enumerated() {
        let column =
          effectiveUserInterfaceLayoutDirection == .rightToLeft ? choices.count - index - 1 : index
        button.frame = CGRect(
          x: 1 + CGFloat(column) * side.width, y: 1, width: side.width, height: side.height)
      }
    }
  }
#endif
