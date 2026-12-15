#if os(iOS)
  import UIKit

  /// One retained editor. Sensitive values live only in the field and are cleared on detachment.
  final class MobileAuthField: UITextField, UITextFieldDelegate {
    weak var host: AuthView?
    var changed: (() -> Void)?
    var ended: (() -> Void)?
    var submit: (() -> Void)?
    var initiallyFocused = false
    var lowersUsername = false
    var value: String { text ?? "" }

    override init(frame: CGRect) {
      super.init(frame: frame)
      borderStyle = .roundedRect
      autocapitalizationType = .none
      autocorrectionType = .no
      smartQuotesType = .no
      smartDashesType = .no
      adjustsFontForContentSizeCategory = true
      clearButtonMode = .whileEditing
      delegate = self
      addTarget(self, action: #selector(edited), for: .editingChanged)
      addTarget(self, action: #selector(finished), for: .editingDidEnd)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        if isSecureTextEntry { text = "" }
      } else if initiallyFocused {
        Task { @MainActor [weak self] in
          guard let self, window != nil, isEnabled else { return }
          becomeFirstResponder()
        }
      }
    }

    @objc private func edited() {
      if lowersUsername, markedTextRange == nil, value != value.lowercased() {
        let selection = selectedTextRange
        text = value.lowercased()
        selectedTextRange = selection
      }
      changed?()
    }

    @objc private func finished() { ended?() }

    func textFieldDidBeginEditing(_ textField: UITextField) {
      host?.focus(on: textField)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      submit?()
      return false
    }
  }

  extension AuthView {
    func field(
      _ key: String, title: String, content: UITextContentType, prompt: String? = nil,
      next: Bool = false, initial: Bool = false, enabled: Bool = true
    ) -> MobileAuthField {
      let caption = label("\(key).title", title, weight: .medium, gap: 12)
      caption.isAccessibilityElement = false
      let field = row(
        key, gap: AuthMetrics.fieldSpacing, make: { MobileAuthField(frame: .zero) },
        height: {
          max(44, $0.sizeThatFits(CGSize(width: $1, height: .greatestFiniteMagnitude)).height)
        })
      field.host = self
      field.font = authFont(.body)
      field.accessibilityLabel = title
      field.accessibilityIdentifier = key
      field.placeholder = prompt ?? title
      field.isEnabled = enabled && options.isEnabled
      field.initiallyFocused = initial
      field.keyboardType = content == .URL ? .URL : .default
      field.returnKeyType = next ? .next : .go
      let secure = content == .password || content == .newPassword
      if field.isSecureTextEntry != secure { field.isSecureTextEntry = secure }
      if field.textContentType != content { field.textContentType = content }
      field.changed = { [weak self] in self?.refresh() }
      return field
    }
  }
#endif
