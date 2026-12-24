public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A form field whose editor stays mounted when validation, suggestions or nearby rows change.
@MainActor public final class ContentField: NativeLayoutView {
  /// Navigation and editing keys that a form can handle before the editor does.
  public enum Key { case moveUp, moveDown, accept, cancel }
  /// Returns true when the form handles a key and the editor should skip it.
  public var keyPressed: (@MainActor (Key) -> Bool)?
  /// Invoked when the user submits the field.
  public var onSubmit: (@MainActor () -> Void)?
  /// Reports the selected text range, or nil when multiline editing ends.
  public var onSelection: (@MainActor (NSRange?) -> Void)?
  /// Activates an associated choice when the user clicks into the multiline editor.
  var onActivate: (@MainActor () -> Void)?
  private var binding: NativeValue<String>
  private let observation = NativeObservation()
  private let lines: ClosedRange<Int>
  private let placeholder: ContentLabel
  private var updating = false
  private var lineHeight: CGFloat

  #if os(macOS)
    /// The AppKit text field used for single-line and secure input.
    public let field: NSTextField
    private typealias NativeTextView = NSTextView
    private let editor: NativeTextView?
    private let scroll = NSScrollView()
    var multilineCommand: (@MainActor (NSTextView, Selector) -> Bool)?
  #else
    /// The UIKit text field used for single-line and secure input.
    public let field = UITextField()
    private typealias NativeTextView = UITextView
    private let editor: NativeTextView?
  #endif

  /// Creates a bound editor with a line range. Secure input always occupies one line.
  public init(
    _ prompt: String, text: NativeValue<String>, secure: Bool = false,
    lines: ClosedRange<Int> = 1...1, in context: NativeViewContext
  ) {
    binding = text
    self.lines = secure ? 1...1 : lines
    let font = context.font(.body)
    lineHeight = ceil(font.ascender - font.descender + font.leading)
    placeholder = contentLabel(prompt, font: font, color: .secondaryText, lines: 1)
    #if os(macOS)
      field = secure ? NSSecureTextField() : NSTextField()
      editor = self.lines.upperBound > 1 ? MultilineEditor(frame: .zero) : nil
    #else
      editor = self.lines.upperBound > 1 ? MultilineEditor(frame: .zero, textContainer: nil) : nil
    #endif
    super.init(frame: .zero)
    if let editor {
      configureMultiline(editor, prompt: prompt, font: font, enabled: context.isEnabled)
      addSubview(placeholder)
    } else {
      field.font = font
      field.isEnabled = context.isEnabled
      field.describeContent(prompt)
      #if os(macOS)
        field.placeholderString = prompt
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.delegate = self
      #else
        field.placeholder = prompt
        field.borderStyle = .roundedRect
        field.isSecureTextEntry = secure
        field.delegate = self
        field.addTarget(self, action: #selector(changed), for: .editingChanged)
      #endif
      addSubview(field)
    }
    bind(text)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Switches the mounted editor to another text binding.
  public func bind(_ text: NativeValue<String>) {
    binding = text
    observation.bind {
      text.value
    } update: { [weak self] value in
      self?.display(value)
    }
  }

  /// Names the editable child even when a scroll view contains it.
  public func identifyEditor(_ identifier: String) {
    if let editor { editor.identify(identifier) } else { field.identify(identifier) }
  }

  /// Keeps paths, branch names and syntax intact while typing.
  public func setVerbatim(uppercase: Bool = false) {
    #if os(macOS)
      editor?.isAutomaticSpellingCorrectionEnabled = false
      editor?.isAutomaticTextReplacementEnabled = false
      editor?.isContinuousSpellCheckingEnabled = false
      field.allowsEditingTextAttributes = false
    #else
      field.autocorrectionType = .no
      field.autocapitalizationType = uppercase ? .allCharacters : .none
      field.spellCheckingType = .no
      field.smartDashesType = .no
      field.smartQuotesType = .no
      editor?.autocorrectionType = .no
      editor?.autocapitalizationType = field.autocapitalizationType
      editor?.spellCheckingType = .no
      editor?.smartDashesType = .no
      editor?.smartQuotesType = .no
    #endif
  }

  /// Updates the editor's typeface and recomputes its line height.
  public func setFont(_ font: NativeFont) {
    if let editor { editor.font = font } else { field.font = font }
    placeholder.font = font
    lineHeight = ceil(font.ascender - font.descender + font.leading)
    invalidateMeasurement()
  }

  /// Enables or disables input in the active editor.
  public func setEditable(_ enabled: Bool) {
    if let editor { editor.isEditable = enabled } else { field.isEnabled = enabled }
  }

  private var current: String {
    #if os(macOS)
      editor?.string ?? field.stringValue
    #else
      editor?.text ?? field.text ?? ""
    #endif
  }

  private func display(_ value: String) {
    placeholder.isHidden = !value.isEmpty
    guard value != current, !hasMarkedText else { return }
    updating = true
    defer { updating = false }
    #if os(macOS)
      if let editor { editor.string = value } else { field.stringValue = value }
    #else
      if let editor { editor.text = value } else { field.text = value }
    #endif
    if editor != nil { invalidateMeasurement() }
  }

  private var hasMarkedText: Bool {
    #if os(macOS)
      editor?.hasMarkedText() ?? (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
    #else
      editor?.markedTextRange != nil || field.markedTextRange != nil
    #endif
  }

  @objc private func changed() {
    guard !updating else { return }
    let value = current
    placeholder.isHidden = !value.isEmpty
    if editor != nil { invalidateMeasurement() }
    guard !hasMarkedText else { return }
    if binding.value != value {
      binding.value = value
      let accepted = binding.value
      if accepted != value { display(accepted) }
    }
    if let editor {
      #if os(macOS)
        onSelection?(editor.selectedRange())
      #else
        onSelection?(editor.selectedRange)
      #endif
    }
  }

  /// Focuses the editor and optionally selects a range in its text.
  public func focus(selection: NSRange? = nil) {
    display(binding.value)
    #if os(macOS)
      let owner = unsafe window
      if let editor {
        owner?.makeFirstResponder(editor)
        if let selection { editor.setSelectedRange(selection) }
      } else {
        owner?.makeFirstResponder(field)
      }
    #else
      if let editor {
        editor.becomeFirstResponder()
        if let selection { editor.selectedRange = selection }
      } else {
        field.becomeFirstResponder()
      }
    #endif
  }

  #if os(macOS)
    /// The placeholder covers the first line of the editor, including its empty space.
    public override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      if let editor, hit?.isDescendant(of: placeholder) == true { return editor }
      return hit
    }

    private final class MultilineEditor: NSTextView {
      override func mouseDown(with event: NSEvent) {
        if isEditable { (delegate as? ContentField)?.onActivate?() }
        super.mouseDown(with: event)
      }
    }
  #endif

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? max(160, field.intrinsicContentSize.width)
    guard let editor else {
      return CGSize(
        width: width, height: max(Theme.Control.target, field.intrinsicContentSize.height))
    }
    let maximum = CGFloat(lines.upperBound) * lineHeight + 15
    let minimum = CGFloat(lines.lowerBound) * lineHeight + 15
    #if os(macOS)
      let text = editor.attributedString()
      let measured = text.boundingRect(
        with: CGSize(width: max(1, width - 20), height: maximum),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
      ).height
      let needed = ceil(measured) + 15 + (editor.string.hasSuffix("\n") ? lineHeight : 0)
    #else
      let needed = ceil(
        editor.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    #endif
    return CGSize(width: width, height: max(minimum, min(maximum, needed)))
  }

  public override func arrange(in rect: CGRect) {
    guard let editor else {
      field.place(in: rect)
      return
    }
    #if os(macOS)
      scroll.place(in: rect)
      let width = scroll.contentSize.width
      if editor.frame.width != width {
        editor.setFrameSize(
          CGSize(width: width, height: max(scroll.contentSize.height, editor.frame.height)))
      }
    #else
      editor.place(in: rect)
    #endif
    placeholder.place(
      in: CGRect(
        x: rect.minX + 9, y: rect.minY + 6, width: max(0, rect.width - 18), height: lineHeight))
  }
}

extension ContentField {
  private func configureMultiline(
    _ editor: NativeTextView, prompt: String, font: NativeFont, enabled: Bool
  ) {
    editor.font = font
    editor.isEditable = enabled
    editor.delegate = self
    editor.describeContent(prompt)
    #if os(macOS)
      editor.isRichText = false
      editor.isAutomaticQuoteSubstitutionEnabled = false
      editor.isAutomaticDashSubstitutionEnabled = false
      editor.allowsUndo = true
      editor.isVerticallyResizable = true
      editor.isHorizontallyResizable = false
      editor.minSize = .zero
      editor.maxSize = CGSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      editor.textContainerInset = CGSize(width: 3, height: 6)
      unsafe editor.textContainer?.widthTracksTextView = true
      editor.autoresizingMask = [.width]
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.borderType = .bezelBorder
      scroll.documentView = editor
      addSubview(scroll)
    #else
      (editor as? MultilineEditor)?.receiver = self
      editor.textContainerInset = UIEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
      editor.layer.cornerRadius = 8
      editor.layer.borderWidth = 0.5
      editor.layer.borderColor = UIColor.separator.cgColor
      editor.backgroundColor = .secondarySystemBackground
      addSubview(editor)
      placeholder.isUserInteractionEnabled = false
    #endif
  }
}

#if os(macOS)
  extension ContentField: NSTextFieldDelegate, NSTextViewDelegate {
    /// Publishes a change from the single-line field.
    public func controlTextDidChange(_ notification: Notification) { changed() }
    /// Publishes a change from the multiline editor.
    public func textDidChange(_ notification: Notification) { changed() }
    /// Reports the selection when multiline editing starts.
    public func textDidBeginEditing(_ notification: Notification) {
      onSelection?(editor?.selectedRange())
    }
    /// Forwards changes to the active text view's selection.
    public func textViewDidChangeSelection(_ notification: Notification) {
      guard !updating, !hasMarkedText else { return }
      onSelection?(editor?.selectedRange())
    }
    /// Clears the reported selection when editing ends.
    public func textDidEndEditing(_ notification: Notification) { onSelection?(nil) }
    /// Routes commands from the field editor to the form's key handler.
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
      -> Bool
    {
      handle(selector)
    }
    /// Routes multiline editor commands to the form's key handler.
    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      if !textView.hasMarkedText(), multilineCommand?(textView, selector) == true { return true }
      return handle(selector)
    }

    private func handle(_ selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.moveUp(_:)): return keyPressed?(.moveUp) ?? false
      case #selector(NSResponder.moveDown(_:)): return keyPressed?(.moveDown) ?? false
      case #selector(NSResponder.cancelOperation(_:)): return keyPressed?(.cancel) ?? false
      case #selector(NSResponder.insertNewline(_:)):
        if keyPressed?(.accept) == true { return true }
        guard let onSubmit else { return false }
        onSubmit()
        return true
      default: return false
      }
    }
  }
#else
  extension ContentField: UITextFieldDelegate, UITextViewDelegate {
    /// Handles Return in the single-line field.
    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard let onSubmit else { return true }
      onSubmit()
      return false
    }

    /// Publishes a change from the multiline editor.
    public func textViewDidChange(_ textView: UITextView) { changed() }
    /// Reports the selection when multiline editing starts.
    public func textViewDidBeginEditing(_ textView: UITextView) {
      onActivate?()
      onSelection?(textView.selectedRange)
    }
    /// Forwards changes to the active text view's selection.
    public func textViewDidChangeSelection(_ textView: UITextView) {
      if !updating && !hasMarkedText { onSelection?(textView.selectedRange) }
    }
    /// Clears the reported selection when editing ends.
    public func textViewDidEndEditing(_ textView: UITextView) { onSelection?(nil) }

    private final class MultilineEditor: UITextView {
      weak var receiver: ContentField?
      override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key, key.modifierFlags.isEmpty {
          let action: ContentField.Key? =
            switch key.keyCode {
            case .keyboardUpArrow: .moveUp
            case .keyboardDownArrow: .moveDown
            case .keyboardEscape: .cancel
            case .keyboardReturnOrEnter: .accept
            default: nil
            }
          if let action, receiver?.keyPressed?(action) == true { return }
        }
        super.pressesBegan(presses, with: event)
      }
    }
  }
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

#if os(macOS)
  /// A native search field that takes the keyboard when its focus token changes.
  struct MacSearchField: NativeControlConfiguration {
    @NativeValue var text: String
    let placeholder: String
    let identifier: String
    var focusOnInsertion = false
    var dismiss: (@MainActor () -> Void)?
    /// Takes the keyboard each time this changes.
    let focusToken: Int
    let submit: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    typealias Control = Field
    func makeControl(context: Context) -> Field {
      makeField(coordinator: context.coordinator)
    }

    func makeField(coordinator: Coordinator) -> Field {
      let field = Field()
      field.placeholderString = placeholder
      field.sendsSearchStringImmediately = true
      field.delegate = coordinator
      field.setAccessibilityIdentifier(identifier)
      coordinator.focusToken = focusOnInsertion ? nil : focusToken
      return field
    }

    func refresh(_ field: Field, context: Context) {
      update(field, coordinator: context.coordinator)
    }

    func update(_ field: Field, coordinator: Coordinator) {
      coordinator.parent = self
      if field.placeholderString != placeholder { field.placeholderString = placeholder }
      if field.stringValue != text { field.stringValue = text }
      guard coordinator.focusToken != focusToken else { return }
      coordinator.focusToken = focusToken
      field.requestFocus()
    }

    final class Field: NSSearchField {
      private var needsKeyboard = false

      func requestFocus() {
        needsKeyboard = true
        focusWhenMounted()
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusWhenMounted()
      }

      private func focusWhenMounted() {
        guard needsKeyboard, unsafe window != nil else { return }
        RunLoop.main.perform { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.needsKeyboard, let window = unsafe self.window else { return }
            self.needsKeyboard = false
            window.makeFirstResponder(self)
          }
        }
      }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
      var parent: MacSearchField
      /// The focus request already met.
      var focusToken: Int?

      init(_ parent: MacSearchField) { self.parent = parent }

      func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        parent.text = field.stringValue
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
          parent.submit()
          return true
        case #selector(NSResponder.cancelOperation(_:)) where parent.dismiss != nil:
          parent.dismiss?()
          return true
        case #selector(NSResponder.cancelOperation(_:)) where !parent.text.isEmpty:
          // Escape clears the query; with none, it goes on to leave Settings.
          (control as? NSSearchField)?.stringValue = ""
          parent.text = ""
          return true
        default:
          return false
        }
      }
    }
  }
#endif
