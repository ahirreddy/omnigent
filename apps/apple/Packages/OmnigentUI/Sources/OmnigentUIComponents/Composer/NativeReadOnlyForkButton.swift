import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias ReadOnlyForkButtonBase = MacPressButton
#else
  import UIKit
  typealias ReadOnlyForkButtonBase = TouchPrimaryActionButton
#endif

final class NativeReadOnlyForkButton: ReadOnlyForkButtonBase {
  private var fork: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let identifier = "composer-fork-to-continue"
    #if os(macOS)
      cell = AccessibleCell(textCell: "")
      bezelStyle = .rounded
      controlSize = .small
      image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
      imagePosition = .imageLeading
      setAccessibilityIdentifier(identifier)
      cell?.setAccessibilityIdentifier(identifier)
      target = self
      action = #selector(press)
    #else
      var style = UIButton.Configuration.plain()
      style.buttonSize = .small
      style.image = UIImage(systemName: "arrow.triangle.branch")
      style.imagePadding = Theme.Spacing.extraSmall
      configuration = style
      accessibilityIdentifier = identifier
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(action: (@MainActor () -> Void)?, environment: NativeViewContext) {
    fork = action
    let enabled = environment.isEnabled && action != nil
    if isEnabled != enabled { isEnabled = enabled }
    let label = String(localized: "Fork to continue", locale: environment.locale)
    #if os(macOS)
      if title != label {
        title = label
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
      }
    #else
      if configuration?.title != label { configuration?.title = label }
    #endif
  }

  @objc private func press() {
    guard isEnabled, !isHidden else { return }
    fork?()
  }
}
