public import Foundation

#if os(macOS)
  public import AppKit
  /// Platform text content hint for autofill and keyboard suggestions.
  public typealias NativeTextContentType = NSTextContentType
  private typealias PlatformField = NSTextField
#else
  public import UIKit
  /// Platform text content hint for autofill and keyboard suggestions.
  public typealias NativeTextContentType = UITextContentType
  private typealias PlatformField = UITextField
#endif
extension PlatformField {
  #if os(macOS)
    fileprivate var plainPlaceholder: String { get { placeholderString ?? "" } set { placeholderString = newValue } }
    fileprivate var hasActiveMarkedText: Bool { (currentEditor() as? NSTextView)?.hasMarkedText() == true }
    fileprivate var liveValue: String {
      get { currentEditor()?.string ?? stringValue }
      set {
        guard !hasActiveMarkedText, liveValue != newValue else { return }
        stringValue = newValue
        if let editor = currentEditor(), editor.string != newValue { editor.string = newValue }
      }
    }
    fileprivate func clearText() { stringValue = "" }
  #else
    fileprivate var plainPlaceholder: String { get { placeholder ?? "" } set { placeholder = newValue } }
    fileprivate var hasActiveMarkedText: Bool { markedTextRange != nil }
    fileprivate var liveValue: String {
      get { text ?? "" }
      set { if markedTextRange == nil && text != newValue { text = newValue } }
    }
    fileprivate func clearText() { text = "" }
  #endif
}
/// Single-line native text input with IME composition guards, secure entry, and key hooks.
@MainActor
public final class NativeTextField: NativeLayoutView {
  #if os(macOS)
    /// Underlying AppKit text field (`NSSecureTextField` when ``isSecure`` is true).
    public let textField: NSTextField
    private let bridge = TextFieldMacBridge()
  #else
    /// Underlying UIKit text field.
    public let textField: UITextField
    private let input: TextFieldTouchInput
  #endif
  /// Whether input is masked as a password.
  public let isSecure: Bool
  /// Disables autocorrection, autocapitalization, and smart substitutions.
  public var verbatim: Bool { didSet { applyVerbatim() } }
  /// Clears field contents automatically when removed from a window.
  public var clearOnDetach: Bool
  /// Lowercases committed text edits without disturbing active IME composition.
  public var lowercasesInput: Bool
  /// Autofill and keyboard content type hint.
  public var contentType: NativeTextContentType? { didSet { applyContentType() } }
  /// Invoked when live text changes.
  public var changed: ((String) -> Void)?
  /// Invoked when editing begins.
  public var began: (() -> Void)?
  /// Invoked when editing ends.
  public var ended: (() -> Void)?
  /// Invoked on Return / Enter when no IME marked text is active.
  public var submitted: (() -> Void)?
  /// Invoked on Shift+Return when no IME marked text is active.
  public var shiftSubmitted: (() -> Void)? {
    didSet {
      #if os(macOS)
        if shiftSubmitted != nil { installSubmissionCellIfNeeded() }
      #endif
    }
  }
  /// Invoked on Escape when no IME marked text is active.
  public var escaped: (() -> Void)?
  /// Invoked on Tab (`false`) or Shift+Tab (`true`); returns whether handled.
  public var navigateTab: ((Bool) -> Bool)?
  /// Creates a native single-line text field.
  public init(
    _ placeholder: String = "", id: String? = nil, label: String? = nil, isSecure: Bool = false,
    contentType: NativeTextContentType? = nil, verbatim: Bool = true, clearOnDetach: Bool = false,
    lowercasesInput: Bool = false, acceptsShiftReturn: Bool = false
  ) {
    (self.isSecure, self.verbatim, self.clearOnDetach, self.lowercasesInput, self.contentType) = (
      isSecure, verbatim, clearOnDetach || isSecure, lowercasesInput, contentType
    )
    #if os(macOS)
      let control: NSTextField = isSecure ? NSSecureTextField() : NSTextField()
      if !isSecure && acceptsShiftReturn {
        control.cell = SubmissionCell(textCell: "")
        (control.isEditable, control.isBezeled, control.drawsBackground) = (true, true, true)
      }
      (control.usesSingleLineMode, control.bezelStyle, control.placeholderString, textField) = (
        true, .roundedBezel, placeholder, control
      )
    #else
      let control = TextFieldTouchInput(frame: .zero)
      (control.placeholder, control.borderStyle, control.isSecureTextEntry) = (placeholder, .roundedRect, isSecure)
      (control.font, control.adjustsFontForContentSizeCategory, input, textField) = (
        .preferredFont(forTextStyle: .callout), true, control, control
      )
    #endif
    super.init(frame: .zero)
    addSubview(textField)
    #if os(macOS)
      (bridge.owner, textField.delegate) = (self, bridge)
      (textField.cell as? SubmissionCell)?.owner = self
    #else
      input.owner = self
    #endif
    applyVerbatim()
    applyContentType()
    textField.identify(id, label: label ?? placeholder)
    attachmentDidChange = { [weak self] attached in
      if !attached, let self, self.clearOnDetach { self.textField.clearText() }
    }
  }
  /// Placeholder prompt shown when empty.
  public var placeholder: String { get { textField.plainPlaceholder } set { textField.plainPlaceholder = newValue } }
  /// Font used by the input field.
  public var font: NativeFont? {
    get { textField.font }
    set {
      textField.font = newValue
      invalidateMeasurement()
    }
  }
  /// Whether the field accepts user interaction.
  public var isEnabled: Bool { get { textField.isEnabled } set { textField.isEnabled = newValue } }
  /// Current text value; ignored on write while IME composition is active.
  public var value: String { get { textField.liveValue } set { textField.liveValue = newValue } }
  /// Whether an input method currently has uncommitted marked text.
  public var hasMarkedText: Bool { textField.hasActiveMarkedText }
  /// Moves keyboard focus into the field.
  public func focus() { textField.focusKeyboard() }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    textField.contentSizeThatFits(width: limit.width, height: limit.height)
  }
  public override func arrange(in rect: CGRect) { textField.place(in: rect) }
  fileprivate func handleTextChange() {
    if lowercasesInput, !hasMarkedText {
      let lowered = value.lowercased()
      if value != lowered {
        #if os(macOS)
          replace(lowered, selection: textField.currentEditor()?.selectedRange)
        #else
          let selection = textField.selectedTextRange
          (textField.text, textField.selectedTextRange) = (lowered, selection)
        #endif
      }
    }
    changed?(value)
  }
  #if os(macOS)
    /// Unmarks active IME composition and replaces the text and optional selection range.
    public func replace(_ nextValue: String, selection: NSRange? = nil) {
      if let editor = textField.currentEditor() {
        if let textView = editor as? NSTextView, textView.hasMarkedText() { textView.unmarkText() }
        (editor.string, editor.selectedRange) = (
          nextValue, selection ?? NSRange(location: nextValue.utf16.count, length: 0)
        )
      }
      textField.stringValue = nextValue
    }
    private func applyVerbatim() {
      if let textView = textField.currentEditor() as? NSTextView { configureEditor(textView) }
    }
    private func applyContentType() { textField.contentType = contentType }
    private func installSubmissionCellIfNeeded() {
      guard !isSecure, !(textField.cell is SubmissionCell), textField.currentEditor() == nil else { return }
      let (text, placeholder, font, enabled) = (
        textField.stringValue, textField.placeholderString, textField.font, textField.isEnabled
      )
      let cell = SubmissionCell(textCell: text)
      (cell.owner, textField.cell) = (self, cell)
      (textField.isEditable, textField.isBezeled, textField.drawsBackground, textField.usesSingleLineMode, textField.bezelStyle) = (
        true, true, true, true, .roundedBezel
      )
      (textField.placeholderString, textField.font, textField.isEnabled, textField.stringValue) = (
        placeholder, font, enabled, text
      )
    }
    fileprivate func configureEditor(_ textView: NSTextView) {
      guard verbatim else { return }
      (
        textView.isAutomaticQuoteSubstitutionEnabled, textView.isAutomaticDashSubstitutionEnabled,
        textView.isAutomaticTextReplacementEnabled, textView.isAutomaticSpellingCorrectionEnabled,
        textView.isContinuousSpellCheckingEnabled
      ) = (false, false, false, false, false)
    }
  #else
    /// Unmarks active IME composition and replaces the text and optional selection range.
    public func replace(_ nextValue: String, selection: NSRange? = nil) {
      textField.unmarkText()
      textField.text = nextValue
      if let selection,
        let start = textField.position(from: textField.beginningOfDocument, offset: selection.location),
        let end = textField.position(from: start, offset: selection.length)
      {
        textField.selectedTextRange = textField.textRange(from: start, to: end)
      }
    }
    private func applyVerbatim() {
      (
        textField.autocapitalizationType, textField.autocorrectionType, textField.spellCheckingType,
        textField.smartQuotesType, textField.smartDashesType
      ) = (
        verbatim ? .none : .sentences, verbatim ? .no : .default, verbatim ? .no : .default,
        verbatim ? .no : .default, verbatim ? .no : .default
      )
    }
    private func applyContentType() {
      (textField.textContentType, textField.keyboardType) = (contentType, contentType == .URL ? .URL : .default)
    }
  #endif
}
/// Cross-platform search field with IME guards and submit/escape/navigation hooks.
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
  /// Invoked when search text changes or clears.
  public var onChange: ((String) -> Void)?
  /// Invoked on Return / Enter when no IME marked text is active.
  public var onSubmit: (() -> Void)?
  /// Invoked on Escape when no IME marked text is active.
  public var onEscape: (() -> Void)?
  /// Invoked on Down (`true`) or Up (`false`) arrow keys when no IME marked text is active.
  public var onMoveSelection: ((Bool) -> Void)?
  /// Creates a native search field with optional placeholder and accessibility identity.
  public init(_ placeholder: String = "", id: String? = nil, label: String? = nil) {
    #if os(macOS)
      let control = NSSearchField()
      (control.usesSingleLineMode, control.placeholderString, control.sendsSearchStringImmediately, control.sendsWholeSearchString, searchField) = (
        true, placeholder, true, false, control
      )
    #else
      let control = SearchFieldTouchInput(frame: .zero)
      (control.placeholder, control.autocapitalizationType, control.autocorrectionType, control.returnKeyType, control.clearButtonMode) = (
        placeholder, .none, .no, .search, .whileEditing
      )
      (input, searchField) = (control, control)
    #endif
    super.init(frame: .zero)
    addSubview(searchField)
    #if os(macOS)
      (bridge.owner, searchField.delegate) = (self, bridge)
    #else
      input.owner = self
    #endif
    searchField.identify(id, label: label ?? placeholder)
  }
  /// Current search text; ignored on write while IME composition is active.
  public var value: String { get { searchField.liveValue } set { searchField.liveValue = newValue } }
  /// Placeholder prompt shown when empty.
  public var placeholder: String { get { searchField.plainPlaceholder } set { searchField.plainPlaceholder = newValue } }
  /// Font used by the search field.
  public var font: NativeFont? {
    get { searchField.font }
    set {
      searchField.font = newValue
      invalidateMeasurement()
    }
  }
  /// Whether the search field accepts interaction.
  public var isEnabled: Bool { get { searchField.isEnabled } set { searchField.isEnabled = newValue } }
  /// Whether an input method currently has uncommitted marked text.
  public var hasMarkedText: Bool { searchField.hasActiveMarkedText }
  /// Moves keyboard focus into the search field.
  public func focus() { searchField.focusKeyboard() }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    searchField.contentSizeThatFits(width: limit.width, height: limit.height)
  }
  public override func arrange(in rect: CGRect) { searchField.place(in: rect) }
}
#if os(macOS)
  @MainActor private func fireCommand(_ action: (() -> Void)?) -> Bool {
    guard let action else { return false }
    action()
    return true
  }
  private final class SubmissionCell: NSTextFieldCell {
    weak var owner: NativeTextField?
    private lazy var editor = SubmissionEditor()
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
      (editor.isFieldEditor, editor.owner) = (true, owner)
      owner?.configureEditor(editor)
      return editor
    }
  }
  private final class SubmissionEditor: NSTextView {
    weak var owner: NativeTextField?
    override func keyDown(with event: NSEvent) {
      if event.keyCode == 36 || event.keyCode == 76,
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift,
        !hasMarkedText(), let submit = owner?.shiftSubmitted { submit() } else { super.keyDown(with: event) }
    }
  }
  @MainActor
  private final class TextFieldMacBridge: NSObject, NSTextFieldDelegate {
    weak var owner: NativeTextField?
    func controlTextDidBeginEditing(_ notification: Notification) {
      guard let owner else { return }
      if let textView = owner.textField.currentEditor() as? NSTextView { owner.configureEditor(textView) }
      owner.began?()
    }
    func controlTextDidEndEditing(_ notification: Notification) { owner?.ended?() }
    func controlTextDidChange(_ notification: Notification) { owner?.handleTextChange() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard let owner, !textView.hasMarkedText() else { return false }
      return switch command {
      case #selector(NSResponder.insertTab(_:)): owner.navigateTab?(false) ?? false
      case #selector(NSResponder.insertBacktab(_:)): owner.navigateTab?(true) ?? false
      case #selector(NSResponder.insertNewline(_:)): fireCommand(owner.submitted)
      case #selector(NSResponder.cancelOperation(_:)): fireCommand(owner.escaped)
      default: false
      }
    }
  }
  @MainActor
  private final class SearchFieldMacBridge: NSObject, NSSearchFieldDelegate {
    weak var owner: NativeSearchField?
    func controlTextDidChange(_ notification: Notification) { if let owner { owner.onChange?(owner.value) } }
    func searchFieldDidEndSearching(_ sender: NSSearchField) { owner?.onChange?(sender.stringValue) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard let owner, !textView.hasMarkedText() else { return false }
      return switch command {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
        fireCommand(owner.onMoveSelection.map { move in { move(command == #selector(NSResponder.moveDown(_:))) } })
      case #selector(NSResponder.insertNewline(_:)): fireCommand(owner.onSubmit)
      case #selector(NSResponder.cancelOperation(_:)): fireCommand(owner.onEscape)
      default: false
      }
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
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    @objc private func edited() { owner?.handleTextChange() }
    func textFieldDidBeginEditing(_ textField: UITextField) { owner?.began?() }
    func textFieldDidEndEditing(_ textField: UITextField) { owner?.ended?() }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if markedTextRange == nil { owner?.submitted?() }
      return false
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let key = presses.first?.key, markedTextRange == nil {
        if key.keyCode == .keyboardReturnOrEnter, key.modifierFlags == .shift, let fn = owner?.shiftSubmitted {
          fn()
          return
        }
        if key.keyCode == .keyboardEscape, key.modifierFlags.isEmpty, let fn = owner?.escaped {
          fn()
          return
        }
        if key.keyCode == .keyboardTab, key.modifierFlags.isSubset(of: [.shift]),
          owner?.navigateTab?(key.modifierFlags.contains(.shift)) == true { return }
      }
      super.pressesBegan(presses, with: event)
    }
  }
  @MainActor
  private final class SearchFieldTouchInput: UISearchTextField, UITextFieldDelegate {
    weak var owner: NativeSearchField?
    override init(frame: CGRect) {
      super.init(frame: frame)
      delegate = self
      addTarget(self, action: #selector(edited), for: .editingChanged)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    @objc private func edited() { owner?.onChange?(text ?? "") }
    func textFieldShouldClear(_ textField: UITextField) -> Bool {
      if !isEditing { owner?.onChange?("") }
      return true
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if markedTextRange == nil { owner?.onSubmit?() }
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
