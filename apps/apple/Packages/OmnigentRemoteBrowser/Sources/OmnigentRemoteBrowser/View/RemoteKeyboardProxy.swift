#if os(iOS)
  import OmnigentCoreFFI
  import UIKit

  /// The software keyboard for a remote text field: an invisible first responder that takes
  /// over while the page's focused field is editable (after the user tapped the page), typing
  /// committed text and named keys into the remote page. Hardware keys go to the view.
  final class RemoteKeyboardProxy: UITextField {
    weak var owner: RemoteBrowserView?

    override init(frame: CGRect) {
      super.init(frame: frame)
      autocorrectionType = .no
      autocapitalizationType = .none
      spellCheckingType = .no
      smartQuotesType = .no
      smartDashesType = .no
      smartInsertDeleteType = .no
      textColor = .clear
      tintColor = .clear
      isAccessibilityElement = false
      accessibilityIdentifier = "remote-browser.keyboard"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      nil
    }

    override var canBecomeFirstResponder: Bool { true }

    /// Always true, so Delete stays enabled: the page owns the text.
    override var hasText: Bool { true }

    override func insertText(_ text: String) {
      clearMarkedText()
      owner?.typeText(text)
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
      guard let markedText, !markedText.isEmpty else {
        cancelComposition()
        return
      }
      super.setMarkedText(markedText, selectedRange: selectedRange)
      owner?.store.send(
        ImeInput(
          op: .setComposition, text: markedText, selection: ImeRange(selectedRange),
          replacement: nil))
    }

    override func unmarkText() {
      guard markedTextRange != nil else { return }
      clearMarkedText()
      owner?.store.send(ImeInput(op: .finish, text: nil, selection: nil, replacement: nil))
    }

    func cancelComposition() {
      guard markedTextRange != nil else { return }
      clearMarkedText()
      owner?.store.send(ImeInput(op: .cancel, text: nil, selection: nil, replacement: nil))
    }

    private func clearMarkedText() {
      super.unmarkText()
      text = ""
    }

    override func deleteBackward() {
      guard let marked = markedTextRange, let composing = text(in: marked),
        let selection = selectedTextRange
      else {
        owner?.pressNamedKey("Backspace", hidUsage: 0x2A)
        return
      }
      let start = min(
        max(0, offset(from: marked.start, to: selection.start)), composing.utf16.count)
      let end = min(
        max(start, offset(from: marked.start, to: selection.end)), composing.utf16.count)
      guard let selected = Range(NSRange(location: start, length: end - start), in: composing),
        !selected.isEmpty || selected.lowerBound != composing.startIndex
      else { return }
      let lower =
        selected.isEmpty ? composing.index(before: selected.lowerBound) : selected.lowerBound
      setMarkedText(
        composing.replacingCharacters(in: lower..<selected.upperBound, with: ""),
        selectedRange: NSRange(location: lower.utf16Offset(in: composing), length: 0))
    }

    /// Matches the keyboard to the remote field.
    /// - Parameter mode: The page's text input mode.
    /// - Returns: Whether the traits changed (the keyboard must reload).
    func configure(for mode: TextInputKind) -> Bool {
      let (type, returnKey): (UIKeyboardType, UIReturnKeyType) =
        switch mode {
        case .tel: (.phonePad, .default)
        case .url: (.URL, .go)
        case .email: (.emailAddress, .default)
        case .numeric: (.numberPad, .default)
        case .decimal: (.decimalPad, .default)
        case .search: (.webSearch, .search)
        case .text, .none: (.default, .default)
        }
      guard type != keyboardType || returnKey != returnKeyType else { return false }
      keyboardType = type
      returnKeyType = returnKey
      return true
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard owner?.sendKeys(presses, down: true) == true else {
        super.pressesBegan(presses, with: event)
        return
      }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard owner?.sendKeys(presses, down: false) == true else {
        super.pressesEnded(presses, with: event)
        return
      }
    }
  }
#endif
