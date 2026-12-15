import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The system's search field, for a search or filter inside a pane, a list or a sheet:
/// `NSSearchField` on a Mac, `UISearchTextField` on iPhone and iPad. Return calls `submit`;
/// Escape calls `escape`, which says whether it took the key (otherwise the field clears itself).
/// `isFocused` follows the keyboard and, set to `true`, puts the keyboard in the field.
struct SearchField {
  let prompt: String
  @NativeValue var text: String
  var identifier: String?
  var isFocused: NativeValue<Bool>?
  var submit: (@MainActor () -> Void)?
  var escape: (@MainActor () -> Bool)?
  /// Moves the result selection forward for Down or backward for Up.
  var moveSelection: (@MainActor (Bool) -> Void)?

  init(
    _ prompt: String, text: NativeValue<String>, identifier: String? = nil,
    isFocused: NativeValue<Bool>? = nil, submit: (@MainActor () -> Void)? = nil,
    escape: (@MainActor () -> Bool)? = nil
  ) {
    self.prompt = prompt
    _text = text
    self.identifier = identifier
    self.isFocused = isFocused
    self.submit = submit
    self.escape = escape
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  /// Keeps the field's binding, focus and keys current.
  final class Coordinator: NSObject {
    var field: SearchField

    init(_ field: SearchField) {
      self.field = field
    }

    func changed(_ text: String) {
      if field.text != text { field.text = text }
    }

    func focusChanged(_ focused: Bool) {
      if let isFocused = field.isFocused, isFocused.wrappedValue != focused {
        isFocused.wrappedValue = focused
      }
    }
  }
}

#if os(macOS)
  extension SearchField: NativeControlConfiguration {
    typealias Control = MacSearchField.Field
    func makeControl(context: Context) -> MacSearchField.Field {
      makeTextField(delegate: context.coordinator)
    }

    func makeTextField(delegate: Coordinator) -> MacSearchField.Field {
      let view = MacSearchField.Field()
      view.placeholderString = prompt
      view.delegate = delegate
      view.setContentHuggingPriority(.defaultLow, for: .horizontal)
      if let identifier { view.setAccessibilityIdentifier(identifier) }
      return view
    }

    func refresh(_ view: MacSearchField.Field, context: Context) {
      update(
        view, coordinator: context.coordinator, enabled: context.environment.isEnabled,
        size: context.environment.controlSize)
    }

    func update(
      _ view: MacSearchField.Field, coordinator: Coordinator, enabled: Bool,
      size: NSControl.ControlSize
    ) {
      coordinator.field = self
      if view.stringValue != text, (view.currentEditor() as? NSTextView)?.hasMarkedText() != true {
        view.stringValue = text
      }
      if view.placeholderString != prompt { view.placeholderString = prompt }
      if view.controlSize != size { view.controlSize = size }
      if view.isEnabled != enabled { view.isEnabled = enabled }
      guard isFocused?.wrappedValue == true, view.currentEditor() == nil else { return }
      view.requestFocus()
    }

  }

  extension SearchField.Coordinator: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
      guard let view = notification.object as? NSSearchField else { return }
      changed(view.stringValue)
    }

    func controlTextDidBeginEditing(_ notification: Notification) { focusChanged(true) }

    func controlTextDidEndEditing(_ notification: Notification) { focusChanged(false) }

    /// The clear button, which empties the field without a text change.
    func searchFieldDidEndSearching(_ sender: NSSearchField) { changed("") }

    func control(
      _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
    ) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch selector {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
        guard let move = field.moveSelection else { return false }
        move(selector == #selector(NSResponder.moveDown(_:)))
        return true
      case #selector(NSResponder.insertNewline(_:)):
        guard let submit = field.submit else { return false }
        submit()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        return field.escape?() ?? false
      default:
        return false
      }
    }
  }
#else
  extension SearchField: NativeControlConfiguration {
    typealias Control = UISearchTextField
    func makeControl(context: Context) -> UISearchTextField {
      makeTextField(delegate: context.coordinator)
    }

    func makeTextField(delegate: Coordinator) -> UISearchTextField {
      let view = UISearchTextField()
      view.placeholder = prompt
      view.autocapitalizationType = .none
      view.returnKeyType = .search
      view.delegate = delegate
      view.addTarget(
        delegate, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
      view.setContentHuggingPriority(.defaultLow, for: .horizontal)
      view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      if let identifier { view.accessibilityIdentifier = identifier }
      return view
    }

    /// The width offered and the field's own height: a text field otherwise stretches to the
    /// height a stack offers it.
    func measure(
      _ proposal: ControlSizeLimit, control view: UISearchTextField, context: Context
    ) -> CGSize? {
      let natural = view.intrinsicContentSize
      return CGSize(width: proposal.width ?? natural.width, height: natural.height)
    }

    func refresh(_ view: UISearchTextField, context: Context) {
      update(view, coordinator: context.coordinator, enabled: context.environment.isEnabled)
    }

    func update(_ view: UISearchTextField, coordinator: Coordinator, enabled: Bool) {
      coordinator.field = self
      if view.text != text, view.markedTextRange == nil { view.text = text }
      if view.placeholder != prompt { view.placeholder = prompt }
      if view.isEnabled != enabled { view.isEnabled = enabled }
      guard isFocused?.wrappedValue == true, !view.isFirstResponder else { return }
      // The field may not be in its window yet on the update that asks for the keyboard.
      Task { @MainActor [weak view] in
        guard let view, !view.isFirstResponder else { return }
        view.becomeFirstResponder()
      }
    }
  }

  extension SearchField.Coordinator: UITextFieldDelegate {
    /// Typing, pasting and the clear button.
    @objc func edited(_ sender: UISearchTextField) { changed(sender.text ?? "") }

    func textFieldDidBeginEditing(_ textField: UITextField) { focusChanged(true) }

    func textFieldDidEndEditing(_ textField: UITextField) { focusChanged(false) }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if textField.markedTextRange != nil {
        textField.unmarkText()
        return false
      }
      if let submit = field.submit {
        submit()
      } else {
        textField.resignFirstResponder()
      }
      return true
    }
  }
#endif
