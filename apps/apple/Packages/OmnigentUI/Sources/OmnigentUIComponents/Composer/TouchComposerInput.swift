#if os(iOS)
  import SwiftUI
  import UIKit

  extension TouchComposerTextEditor {
    final class Input: UITextView {
      weak var owner: Coordinator?
      let measurement = ComposerDraftMeasurement()
      private let placeholderLabel = UILabel()
      private var placeholderStyle: ComposerDraftStyle?
      private var marking = false
      private var handled: Set<UIKeyboardHIDUsage> = []

      var composing: Bool { marking || markedTextRange != nil }

      func installPlaceholder() {
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
      }

      func setPlaceholder(_ text: String, style: ComposerDraftStyle) {
        if placeholderLabel.text != text || placeholderStyle != style {
          placeholderStyle = style
          let paragraph = NSMutableParagraphStyle()
          paragraph.lineSpacing = style.leading
          placeholderLabel.attributedText = NSAttributedString(
            string: text,
            attributes: [
              .font: style.nativeFont,
              .foregroundColor: style.cli?.placeholder.platformColor ?? UIColor.secondaryLabel,
              .paragraphStyle: paragraph,
            ])
          setNeedsLayout()
        }
        updatePlaceholderVisibility()
      }

      func updatePlaceholderVisibility() {
        let hidden = textStorage.length > 0
        guard placeholderLabel.isHidden != hidden else { return }
        placeholderLabel.isHidden = hidden
        if !hidden { setNeedsLayout() }
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        guard !placeholderLabel.isHidden else { return }
        let inset = textContainerInset
        let margin = textContainer.lineFragmentPadding
        let width = max(0, bounds.width - inset.left - inset.right - 2 * margin)
        let alignment: NSTextAlignment =
          effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        if placeholderLabel.textAlignment != alignment {
          placeholderLabel.textAlignment = alignment
        }
        let size = placeholderLabel.sizeThatFits(
          CGSize(width: width, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(
          x: inset.left + margin, y: inset.top, width: width, height: size.height)
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { owner?.syncFocus(self) }
      }

      @discardableResult
      override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { handled.removeAll() }
        return resigned
      }

      override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        marking = true
        super.setMarkedText(markedText, selectedRange: selectedRange)
        marking = false
        updatePlaceholderVisibility()
        invalidateIntrinsicContentSize()
        if !composing { owner?.textViewDidChange(self) }
      }

      override func unmarkText() {
        super.unmarkText()
        owner?.textViewDidChange(self)
      }

      func handle(_ code: UIKeyboardHIDUsage, flags: UIKeyModifierFlags) -> Bool {
        guard isEditable, !composing, let owner, let key = Self.keys[code] else { return false }
        var modifiers: EventModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        let edge = key == .upArrow ? 0 : textStorage.length
        let atBoundary = selectedRange.length == 0 && selectedRange.location == edge
        return owner.parent.shortcut(key, modifiers, atBoundary, undoManager) == .handled
      }

      private static let keys: [UIKeyboardHIDUsage: KeyEquivalent] = [
        .keyboardReturnOrEnter: .return, .keypadEnter: .return, .keyboardTab: .tab,
        .keyboardUpArrow: .upArrow, .keyboardDownArrow: .downArrow,
        .keyboardDeleteOrBackspace: .delete, .keyboardEscape: .escape,
      ]

      override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = presses.filter { press in
          guard let key = press.key else { return true }
          if handled.contains(key.keyCode) { return false }
          guard handle(key.keyCode, flags: key.modifierFlags) else { return true }
          handled.insert(key.keyCode)
          return false
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
      }

      override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = finish(presses)
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
      }

      override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = finish(presses)
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
      }

      private func finish(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { press in
          guard let code = press.key?.keyCode else { return true }
          return handled.remove(code) == nil
        }
      }
    }
  }
#endif
