public import Foundation

#if os(macOS)
  public import AppKit
  /// Platform text content hint for autofill and keyboard hints.
  public typealias NativeTextContentType = NSTextContentType
#else
  public import UIKit
  /// Platform text content hint for autofill and keyboard hints.
  public typealias NativeTextContentType = UITextContentType
#endif

/// Single-line native text input with IME composition guards, secure entry, and keyboard hooks.
@MainActor
public final class NativeTextField: NativeLayoutView {
  #if os(macOS)
    /// Underlying AppKit field (`NSSecureTextField` when ``isSecure`` is true).
    public let textField: NSTextField
    private let bridge = TextFieldMacBridge()
  #else
    /// Underlying UIKit field.
    public let textField: UITextField
    private let input: TextFieldTouchInput
  #endif

  /// Whether input is masked as a password. Fixed at initialization.
  public let isSecure: Bool
  /// Disables autocorrection, autocapitalization, and smart punctuation.
  public var verbatim: Bool {
    didSet { applyVerbatim() }
  }
  /// Clears the field contents automatically when removed from a window.
  public var clearOnDetach: Bool
  /// Lowercases committed text edits (never interfering with active IME marked text).
  public var lowercasesInput: Bool
  /// Autofill and keyboard content type hint.
  public var contentType: NativeTextContentType? {
    didSet { applyContentType() }
  }

  /// Fired whenever the committed or live text changes.
  public var changed: ((String) -> Void)?
  /// Fired when editing begins.
  public var began: (() -> Void)?
  /// Fired when editing ends.
  public var ended: (() -> Void)?
  /// Fired on Return / Enter (ignored while IME marked text is active).
  public var submitted: (() -> Void)?
  /// Fired on Shift+Return (ignored while IME marked text is active).
  public var shiftSubmitted: (() -> Void)? {
    didSet {
      #if os(macOS)
        if shiftSubmitted != nil { installSubmissionCellIfNeeded() }
      #endif
    }
  }
  /// Fired on Escape (ignored while IME marked text is active).
  public var escaped: (() -> Void)?
  /// Fired on Tab (`false`) or Shift+Tab (`true`); return `true` if handled.
  public var navigateTab: ((Bool) -> Bool)?

  /// Creates a native single-line text field. Secure fields default to clearing on detach.
  public init(
    _ placeholder: String = "", id: String? = nil, label: String? = nil, isSecure: Bool = false,
    contentType: NativeTextContentType? = nil, verbatim: Bool = true, clearOnDetach: Bool = false,
    lowercasesInput: Bool = false, acceptsShiftReturn: Bool = false
  ) {
    self.isSecure = isSecure
    self.verbatim = verbatim
    self.clearOnDetach = clearOnDetach || isSecure
    self.lowercasesInput = lowercasesInput
    self.contentType = contentType
    #if os(macOS)
      let control: NSTextField = isSecure ? NSSecureTextField() : NSTextField()
      if !isSecure && acceptsShiftReturn {
        control.cell = SubmissionCell(textCell: "")
        control.isEditable = true
        control.isBezeled = true
        control.drawsBackground = true
      }
      control.usesSingleLineMode = true
      control.bezelStyle = .roundedBezel
      control.placeholderString = placeholder
      textField = control
    #else
      let control = TextFieldTouchInput(frame: .zero)
      control.placeholder = placeholder
      control.borderStyle = .roundedRect
      control.font = .preferredFont(forTextStyle: .callout)
      control.adjustsFontForContentSizeCategory = true
      control.isSecureTextEntry = isSecure
      input = control
      textField = control
    #endif
    super.init(frame: .zero)
    addSubview(textField)
    #if os(macOS)
      bridge.owner = self
      textField.delegate = bridge
      if let cell = textField.cell as? SubmissionCell { cell.owner = self }
    #else
      input.owner = self
    #endif
    applyVerbatim()
    applyContentType()
    textField.identify(id, label: label ?? placeholder)
  }

  /// Placeholder prompt displayed when the field is empty.
  public var placeholder: String {
    get {
      #if os(macOS)
        textField.placeholderString ?? ""
      #else
        textField.placeholder ?? ""
      #endif
    }
    set {
      #if os(macOS)
        textField.placeholderString = newValue
      #else
        textField.placeholder = newValue
      #endif
    }
  }

  /// Font used by the input field.
  public var font: NativeFont? {
    get { textField.font }
    set {
      textField.font = newValue
      invalidateMeasurement()
    }
  }

  /// Whether the field accepts user interaction.
  public var isEnabled: Bool {
    get { textField.isEnabled }
    set { textField.isEnabled = newValue }
  }

  /// Current text value; setting is ignored while IME composition is active.
  public var value: String {
    get {
      #if os(macOS)
        textField.currentEditor()?.string ?? textField.stringValue
      #else
        textField.text ?? ""
      #endif
    }
    set {
      #if os(macOS)
        guard !hasMarkedText else { return }
        if value != newValue {
          textField.stringValue = newValue
          if let editor = textField.currentEditor(), editor.string != newValue {
            editor.string = newValue
          }
        }
      #else
        guard textField.markedTextRange == nil else { return }
        if textField.text != newValue { textField.text = newValue }
      #endif
    }
  }

  /// True while an input method is composing uncommitted marked text.
  public var hasMarkedText: Bool {
    #if os(macOS)
      (textField.currentEditor() as? NSTextView)?.hasMarkedText() == true
    #else
      textField.markedTextRange != nil
    #endif
  }

  /// Moves keyboard focus into the underlying text field.
  public func focus() {
    #if os(macOS)
      unsafe window?.makeFirstResponder(textField)
    #else
      textField.becomeFirstResponder()
    #endif
  }

  /// Unmarks any active composition and replaces the field value and optional selection range.
  public func replace(_ nextValue: String, selection: NSRange? = nil) {
    #if os(macOS)
      if let editor = textField.currentEditor() {
        if let textView = editor as? NSTextView, textView.hasMarkedText() {
          textView.unmarkText()
        }
        editor.string = nextValue
        editor.selectedRange = selection ?? NSRange(location: nextValue.utf16.count, length: 0)
      }
      textField.stringValue = nextValue
    #else
      textField.unmarkText()
      textField.text = nextValue
      if let selection,
        let start = textField.position(
          from: textField.beginningOfDocument, offset: selection.location),
        let end = textField.position(from: start, offset: selection.length)
      {
        textField.selectedTextRange = textField.textRange(from: start, to: end)
      }
    #endif
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    textField.contentSizeThatFits(width: limit.width, height: limit.height)
  }

  public override func arrange(in rect: CGRect) {
    textField.place(in: rect)
  }

  #if os(macOS)
    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil && clearOnDetach { textField.stringValue = "" }
    }
  #else
    public override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil && clearOnDetach { textField.text = "" }
    }
  #endif

  private func applyVerbatim() {
    #if os(macOS)
      if let textView = textField.currentEditor() as? NSTextView {
        configureEditor(textView)
      }
    #else
      textField.autocapitalizationType = verbatim ? .none : .sentences
      textField.autocorrectionType = verbatim ? .no : .default
      textField.spellCheckingType = verbatim ? .no : .default
      textField.smartQuotesType = verbatim ? .no : .default
      textField.smartDashesType = verbatim ? .no : .default
    #endif
  }

  private func applyContentType() {
    #if os(macOS)
      textField.contentType = contentType
    #else
      textField.textContentType = contentType
      textField.keyboardType = contentType == .URL ? .URL : .default
    #endif
  }

  #if os(macOS)
    private func installSubmissionCellIfNeeded() {
      guard !isSecure, !(textField.cell is SubmissionCell), textField.currentEditor() == nil else {
        return
      }
      let currentText = textField.stringValue
      let currentPlaceholder = textField.placeholderString
      let currentFont = textField.font
      let enabled = textField.isEnabled
      let cell = SubmissionCell(textCell: currentText)
      cell.owner = self
      textField.cell = cell
      textField.isEditable = true
      textField.isBezeled = true
      textField.drawsBackground = true
      textField.usesSingleLineMode = true
      textField.bezelStyle = .roundedBezel
      textField.placeholderString = currentPlaceholder
      textField.font = currentFont
      textField.isEnabled = enabled
      textField.stringValue = currentText
    }

    fileprivate func configureEditor(_ textView: NSTextView) {
      guard verbatim else { return }
      textView.isAutomaticQuoteSubstitutionEnabled = false
      textView.isAutomaticDashSubstitutionEnabled = false
      textView.isAutomaticTextReplacementEnabled = false
      textView.isAutomaticSpellingCorrectionEnabled = false
      textView.isContinuousSpellCheckingEnabled = false
    }

    fileprivate func handleMacChange() {
      if lowercasesInput, !hasMarkedText {
        let current = value
        let lowered = current.lowercased()
        if current != lowered {
          let selection = textField.currentEditor()?.selectedRange
          replace(lowered, selection: selection)
        }
      }
      changed?(value)
    }
  #else
    fileprivate func handleTouchChange() {
      if lowercasesInput, textField.markedTextRange == nil {
        let current = value
        let lowered = current.lowercased()
        if current != lowered {
          let selection = textField.selectedTextRange
          textField.text = lowered
          textField.selectedTextRange = selection
        }
      }
      changed?(value)
    }
  #endif
}

#if os(macOS)
  private final class SubmissionCell: NSTextFieldCell {
    weak var owner: NativeTextField?
    private lazy var editor = SubmissionEditor()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
      editor.isFieldEditor = true
      editor.owner = owner
      if let owner { owner.configureEditor(editor) }
      return editor
    }
  }

  private final class SubmissionEditor: NSTextView {
    weak var owner: NativeTextField?

    override func keyDown(with event: NSEvent) {
      if event.keyCode == 36 || event.keyCode == 76,
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift,
        !hasMarkedText(), let submit = owner?.shiftSubmitted
      {
        submit()
      } else {
        super.keyDown(with: event)
      }
    }
  }

  @MainActor
  private final class TextFieldMacBridge: NSObject, NSTextFieldDelegate {
    weak var owner: NativeTextField?

    func controlTextDidBeginEditing(_ notification: Notification) {
      guard let owner else { return }
      if let textView = owner.textField.currentEditor() as? NSTextView {
        owner.configureEditor(textView)
      }
      owner.began?()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      owner?.ended?()
    }

    func controlTextDidChange(_ notification: Notification) {
      owner?.handleMacChange()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      guard let owner, !textView.hasMarkedText() else { return false }
      if command == #selector(NSResponder.insertTab(_:)), let navigate = owner.navigateTab {
        return navigate(false)
      }
      if command == #selector(NSResponder.insertBacktab(_:)), let navigate = owner.navigateTab {
        return navigate(true)
      }
      if command == #selector(NSResponder.insertNewline(_:)), let submitted = owner.submitted {
        submitted()
        return true
      }
      if command == #selector(NSResponder.cancelOperation(_:)), let escaped = owner.escaped {
        escaped()
        return true
      }
      return false
    }
  }
#else
  @MainActor
  private final class TextFieldTouchInput: UITextField, UITextFieldDelegate {
    weak var owner: NativeTextField?

    override init(frame: CGRect) {
      super.init(frame: frame)
      delegate = self
      addTarget(self, action: #selector(edited), for: .editingChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func edited() { owner?.handleTouchChange() }

    func textFieldDidBeginEditing(_ textField: UITextField) { owner?.began?() }

    func textFieldDidEndEditing(_ textField: UITextField) { owner?.ended?() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard markedTextRange == nil else { return false }
      owner?.submitted?()
      return false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let key = presses.first?.key, markedTextRange == nil {
        if key.keyCode == .keyboardReturnOrEnter, key.modifierFlags == .shift,
          let shiftSubmitted = owner?.shiftSubmitted
        {
          shiftSubmitted()
          return
        }
        if key.keyCode == .keyboardEscape, key.modifierFlags.isEmpty, let escaped = owner?.escaped {
          escaped()
          return
        }
        if key.keyCode == .keyboardTab, key.modifierFlags.isSubset(of: [.shift]),
          owner?.navigateTab?(key.modifierFlags.contains(.shift)) == true
        {
          return
        }
      }
      super.pressesBegan(presses, with: event)
    }
  }
#endif

// MARK: - NativeSearchField

/// Cross-platform search field with IME composition guards, submit/escape hooks, and arrow navigation.
@MainActor
public final class NativeSearchField: NativeLayoutView {
  #if os(macOS)
    /// Underlying AppKit search field.
    public let searchField: NSSearchField
    private let bridge = SearchFieldMacBridge()
  #else
    /// Underlying UIKit search text field.
    public let searchField: UISearchTextField
    private let input: SearchFieldTouchInput
  #endif

  /// Fired when the search text changes or is cleared.
  public var onChange: ((String) -> Void)?
  /// Fired on Return / Enter (ignored while IME marked text is active).
  public var onSubmit: (() -> Void)?
  /// Fired on Escape (ignored while IME marked text is active).
  public var onEscape: (() -> Void)?
  /// Fired on Down (`true`) or Up (`false`) arrow keys while no IME marked text is active.
  public var onMoveSelection: ((Bool) -> Void)?

  /// Creates a native search field with optional placeholder and accessibility identity.
  public init(_ placeholder: String = "", id: String? = nil, label: String? = nil) {
    #if os(macOS)
      let control = NSSearchField()
      control.usesSingleLineMode = true
      control.placeholderString = placeholder
      control.sendsSearchStringImmediately = true
      control.sendsWholeSearchString = false
      searchField = control
    #else
      let control = SearchFieldTouchInput(frame: .zero)
      control.placeholder = placeholder
      control.autocapitalizationType = .none
      control.autocorrectionType = .no
      control.returnKeyType = .search
      control.clearButtonMode = .whileEditing
      input = control
      searchField = control
    #endif
    super.init(frame: .zero)
    addSubview(searchField)
    #if os(macOS)
      bridge.owner = self
      searchField.delegate = bridge
    #else
      input.owner = self
    #endif
    searchField.identify(id, label: label ?? placeholder)
  }

  /// Current search text; programmatic updates are ignored while IME composition is active.
  public var value: String {
    get {
      #if os(macOS)
        searchField.currentEditor()?.string ?? searchField.stringValue
      #else
        searchField.text ?? ""
      #endif
    }
    set {
      guard !hasMarkedText, value != newValue else { return }
      #if os(macOS)
        searchField.stringValue = newValue
        if let editor = searchField.currentEditor(), editor.string != newValue {
          editor.string = newValue
        }
      #else
        searchField.text = newValue
      #endif
    }
  }

  /// Placeholder prompt shown when the search field is empty.
  public var placeholder: String {
    get {
      #if os(macOS)
        searchField.placeholderString ?? ""
      #else
        searchField.placeholder ?? ""
      #endif
    }
    set {
      #if os(macOS)
        searchField.placeholderString = newValue
      #else
        searchField.placeholder = newValue
      #endif
    }
  }

  /// Font applied to the search field text.
  public var font: NativeFont? {
    get { searchField.font }
    set {
      searchField.font = newValue
      invalidateMeasurement()
    }
  }

  /// Whether the search field accepts interaction.
  public var isEnabled: Bool {
    get { searchField.isEnabled }
    set { searchField.isEnabled = newValue }
  }

  /// True while an input method is composing uncommitted marked text.
  public var hasMarkedText: Bool {
    #if os(macOS)
      (searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true
    #else
      searchField.markedTextRange != nil
    #endif
  }

  /// Moves keyboard focus into the underlying search field.
  public func focus() {
    #if os(macOS)
      unsafe window?.makeFirstResponder(searchField)
    #else
      searchField.becomeFirstResponder()
    #endif
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    searchField.contentSizeThatFits(width: limit.width, height: limit.height)
  }

  public override func arrange(in rect: CGRect) { searchField.place(in: rect) }
}

#if os(macOS)
  @MainActor
  private final class SearchFieldMacBridge: NSObject, NSSearchFieldDelegate {
    weak var owner: NativeSearchField?

    func controlTextDidChange(_ notification: Notification) {
      if let owner { owner.onChange?(owner.value) }
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
      owner?.onChange?(sender.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      guard let owner, !textView.hasMarkedText() else { return false }
      switch command {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
        guard let onMoveSelection = owner.onMoveSelection else { return false }
        onMoveSelection(command == #selector(NSResponder.moveDown(_:)))
        return true
      case #selector(NSResponder.insertNewline(_:)):
        guard let onSubmit = owner.onSubmit else { return false }
        onSubmit()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        guard let onEscape = owner.onEscape else { return false }
        onEscape()
        return true
      default: return false
      }
    }
  }
#else
  @MainActor
  private final class SearchFieldTouchInput: UISearchTextField, UITextFieldDelegate {
    weak var owner: NativeSearchField?

    override init(frame: CGRect) {
      super.init(frame: frame)
      delegate = self
      addTarget(self, action: #selector(edited), for: .editingChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func edited() { owner?.onChange?(text ?? "") }

    func textFieldShouldClear(_ textField: UITextField) -> Bool {
      if !isEditing { owner?.onChange?("") }
      return true
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard markedTextRange == nil else { return false }
      owner?.onSubmit?()
      return false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let key = presses.first?.key, markedTextRange == nil, key.modifierFlags.isEmpty {
        switch key.keyCode {
        case .keyboardEscape where owner?.onEscape != nil:
          owner?.onEscape?()
          return
        case .keyboardUpArrow where owner?.onMoveSelection != nil:
          owner?.onMoveSelection?(false)
          return
        case .keyboardDownArrow where owner?.onMoveSelection != nil:
          owner?.onMoveSelection?(true)
          return
        default: break
        }
      }
      super.pressesBegan(presses, with: event)
    }
  }
#endif
