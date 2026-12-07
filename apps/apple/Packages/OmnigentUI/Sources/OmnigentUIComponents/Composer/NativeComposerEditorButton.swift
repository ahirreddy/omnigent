import SwiftUI

struct NativeComposerEditorButton {
  let command: ComposerEditorCommand
  var shortcutOnly = false
  let action: @MainActor () -> Void
}

#if os(macOS)
  import AppKit
  typealias ComposerEditorButtonBase = MacPressButton

  extension NativeComposerEditorButton: NSViewRepresentable {
    func makeNSView(context: Context) -> ComposerEditorButtonView { .init(frame: .zero) }
    func updateNSView(_ button: ComposerEditorButtonView, context: Context) {
      button.update(self, environment: context.environment)
    }
  }
#else
  import UIKit
  typealias ComposerEditorButtonBase = TouchPrimaryActionButton

  extension NativeComposerEditorButton: UIViewRepresentable {
    func makeUIView(context: Context) -> ComposerEditorButtonView { .init(frame: .zero) }
    func updateUIView(_ button: ComposerEditorButtonView, context: Context) {
      button.update(self, environment: context.environment)
    }
  }
#endif

final class ComposerEditorButtonView: ComposerEditorButtonBase {
  private struct Face: Equatable {
    let command: ComposerEditorCommand
    let fontSize: CGFloat
    let locale: Locale
    let phonePortrait: Bool
    let shortcutOnly: Bool
  }
  private var face: Face?
  private var perform: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      cell = AccessibleCell(textCell: "")
      title = ""
      imagePosition = .imageOnly
      bezelStyle = .accessoryBarAction
      showsBorderOnlyWhileMouseInside = true
      target = self
      action = #selector(press)
    #else
      isPointerInteractionEnabled = true
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: CGSize {
    if face?.shortcutOnly == true { return .zero }
    let side = max(Theme.Control.target, ceil(face?.fontSize ?? 0) + 2 * Theme.Spacing.extraSmall)
    return CGSize(width: side, height: side)
  }

  func update(_ button: NativeComposerEditorButton, environment: EnvironmentValues) {
    perform = button.action
    if isEnabled != environment.isEnabled { isEnabled = environment.isEnabled }
    let next = Face(
      command: button.command,
      fontSize: Theme.Typography.label.resolve(in: environment.fontResolutionContext).pointSize,
      locale: environment.locale, phonePortrait: environment.usesPhonePortraitComposer,
      shortcutOnly: button.shortcutOnly)
    guard face != next else { return }
    let oldSize = intrinsicContentSize
    face = next
    let command = next.command
    let title = String(localized: command.title, locale: next.locale)
    let hint = String(localized: command.hint, locale: next.locale)
    toolTip = String(localized: command.help, locale: next.locale)
    #if os(macOS)
      let symbol = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
      image = symbol?.withSymbolConfiguration(.init(pointSize: next.fontSize, weight: .medium))
      contentTintColor = .secondaryLabelColor
      keyEquivalent = String(command.shortcut.key.character)
      var modifiers = NSEvent.ModifierFlags.command
      if command.shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
      if command.shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
      keyEquivalentModifierMask = modifiers
      setAccessibilityElement(!next.shortcutOnly)
      cell?.setAccessibilityElement(!next.shortcutOnly)
      setAccessibilityIdentifier(next.shortcutOnly ? nil : command.identifier)
      setAccessibilityLabel(title)
      setAccessibilityHelp(hint)
      cell?.setAccessibilityIdentifier(next.shortcutOnly ? nil : command.identifier)
      cell?.setAccessibilityLabel(title)
      cell?.setAccessibilityHelp(hint)
    #else
      var style = UIButton.Configuration.plain()
      style.contentInsets = .zero
      style.image = UIImage(systemName: command.symbol)
      style.preferredSymbolConfigurationForImage = .init(pointSize: next.fontSize, weight: .medium)
      style.baseForegroundColor = command == .dictate(listening: true) ? nil : .secondaryLabel
      style.cornerStyle = .capsule
      if next.phonePortrait {
        let inset = Theme.Spacing.extraSmall
        style.background.backgroundInsets = .init(
          top: inset, leading: inset, bottom: inset, trailing: inset)
        style.background.backgroundColor = .quaternaryLabel
      }
      configuration = style
      accessibilityIdentifier = command.identifier
      accessibilityLabel = title
      accessibilityHint = hint
    #endif
    if oldSize != intrinsicContentSize { invalidateIntrinsicContentSize() }
  }

  @objc private func press() {
    guard isEnabled, !isHidden else { return }
    perform?()
  }
}
