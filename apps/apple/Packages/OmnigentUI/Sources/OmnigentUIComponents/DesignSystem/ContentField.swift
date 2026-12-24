public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Form field whose editor stays mounted when validation, suggestions, or nearby rows change.
@MainActor public final class ContentField: NativeLayoutView {
  /// Navigation and editing keys that a form can intercept before the editor handles them.
  public enum Key {
    case moveUp
    case moveDown
    case accept
    case cancel
  }

  /// Returns true when the form handles a key and the editor should skip it.
  public var keyPressed: (@MainActor (Key) -> Bool)? {
    didSet { syncSingleLineHooks() }
  }
  /// Invoked when the user submits the field.
  public var onSubmit: (@MainActor () -> Void)? {
    didSet { syncSingleLineHooks() }
  }
  /// Reports the selected text range, or nil when multiline editing ends.
  public var onSelection: (@MainActor (NSRange?) -> Void)?
  var onActivate: (@MainActor () -> Void)?
  private var binding: NativeValue<String>
  private let observation = NativeObservation()
  private let lines: ClosedRange<Int>
  private let input: NativeTextField
  private let placeholder: ContentLabel?
  private var updating = false
  private var lineHeight: CGFloat

  #if os(macOS)
    /// Underlying AppKit text field used for single-line and secure input.
    public let field: NSTextField
    private typealias NativeTextView = NSTextView
    private let editor: NativeTextView?
    private let scroll = NSScrollView()
    var multilineCommand: (@MainActor (NSTextView, Selector) -> Bool)?
  #else
    /// Underlying UIKit text field used for single-line and secure input.
    public let field: UITextField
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
    lineHeight = font.lineHeight
    let single = NativeTextField(prompt, label: prompt, isSecure: secure, verbatim: false)
    single.clearOnDetach = false
    input = single
    field = single.textField
    let multiline = self.lines.upperBound > 1
    placeholder =
      multiline ? contentLabel(prompt, font: font, color: .secondaryText, lines: 1) : nil
    #if os(macOS)
      editor = multiline ? MultilineEditor(frame: .zero) : nil
    #else
      editor = multiline ? MultilineEditor(frame: .zero, textContainer: nil) : nil
    #endif
    super.init(frame: .zero)
    if let editor {
      configureMultiline(editor, prompt: prompt, font: font, enabled: context.isEnabled)
      if let placeholder { addSubview(placeholder) }
    } else {
      input.font = font
      input.isEnabled = context.isEnabled
      input.changed = { [weak self] _ in self?.changed() }
      addSubview(input)
    }
    bind(text)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Switches the mounted editor to another text binding.
  public func bind(_ text: NativeValue<String>) {
    binding = text
    observation.bind({ text.value }, update: { [weak self] value in self?.display(value) })
  }

  /// Names the editable child even when a scroll view contains it.
  public func identifyEditor(_ identifier: String) {
    if let editor { editor.identify(identifier) } else { field.identify(identifier) }
  }

  /// Keeps paths, branch names, and syntax intact while typing.
  public func setVerbatim(uppercase: Bool = false) {
    input.verbatim = true
    #if os(macOS)
      field.allowsEditingTextAttributes = false
      editor?.isAutomaticSpellingCorrectionEnabled = false
      editor?.isAutomaticTextReplacementEnabled = false
      editor?.isContinuousSpellCheckingEnabled = false
    #else
      let caps: UITextAutocapitalizationType = uppercase ? .allCharacters : .none
      field.autocapitalizationType = caps
      editor?.autocorrectionType = .no
      editor?.autocapitalizationType = caps
      editor?.spellCheckingType = .no
      editor?.smartDashesType = .no
      editor?.smartQuotesType = .no
    #endif
  }

  /// Updates the editor's typeface and recomputes its line height.
  public func setFont(_ font: NativeFont) {
    if let editor { editor.font = font } else { input.font = font }
    placeholder?.font = font
    lineHeight = font.lineHeight
    invalidateMeasurement()
  }

  /// Enables or disables input in the active editor.
  public func setEditable(_ enabled: Bool) {
    if let editor { editor.isEditable = enabled } else { input.isEnabled = enabled }
  }

  /// Focuses the editor and optionally selects a range in its text.
  public func focus(selection: NSRange? = nil) {
    display(binding.value)
    guard let editor else {
      input.focus()
      return
    }
    #if os(macOS)
      unsafe window?.makeFirstResponder(editor)
      if let selection { editor.setSelectedRange(selection) }
    #else
      editor.becomeFirstResponder()
      if let selection { editor.selectedRange = selection }
    #endif
  }

  private func syncSingleLineHooks() {
    guard editor == nil else { return }
    input.submitted =
      (keyPressed != nil || onSubmit != nil)
      ? { [weak self] in
        guard let self, self.keyPressed?(.accept) != true else { return }
        self.onSubmit?()
      } : nil
    input.escaped = keyPressed == nil ? nil : { [weak self] in _ = self?.keyPressed?(.cancel) }
  }

  private var current: String { editor?.plainText ?? input.value }
  private var hasMarkedText: Bool { editor?.isComposing ?? input.hasMarkedText }

  private func display(_ value: String) {
    placeholder?.isHidden = !value.isEmpty
    guard value != current, !hasMarkedText else { return }
    updating = true
    defer { updating = false }
    if let editor {
      editor.plainText = value
      invalidateMeasurement()
    } else {
      input.value = value
    }
  }

  private func changed() {
    guard !updating else { return }
    let value = current
    placeholder?.isHidden = !value.isEmpty
    if editor != nil { invalidateMeasurement() }
    guard !hasMarkedText else { return }
    if binding.value != value {
      binding.value = value
      let accepted = binding.value
      if accepted != value { display(accepted) }
    }
    if let editor { onSelection?(editor.activeSelection) }
  }

  #if os(macOS)
    /// Routes clicks over the empty-state placeholder straight into the multiline editor.
    public override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      if let editor, let placeholder, hit?.isDescendant(of: placeholder) == true { return editor }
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
      let measured = editor.attributedString().boundingRect(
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
      input.place(in: rect)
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
    placeholder?.place(
      in: CGRect(
        x: rect.minX + 9, y: rect.minY + 6, width: max(0, rect.width - 18), height: lineHeight))
  }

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
      editor.setSurface(
        background: .surfaceFill, border: .separator, borderWidth: 0.5, cornerRadius: 8)
      addSubview(editor)
      placeholder?.isUserInteractionEnabled = false
    #endif
  }
}

#if os(macOS)
  extension NSTextView {
    fileprivate var plainText: String {
      get { string }
      set { string = newValue }
    }
    fileprivate var isComposing: Bool { hasMarkedText() }
    fileprivate var activeSelection: NSRange { selectedRange() }
  }

  extension ContentField: NSTextViewDelegate {
    /// Publishes edits from the multiline editor.
    public func textDidChange(_ notification: Notification) { changed() }

    /// Reports the selection when multiline editing begins.
    public func textDidBeginEditing(_ notification: Notification) {
      onSelection?(editor?.selectedRange())
    }

    /// Forwards selection changes from the multiline editor.
    public func textViewDidChangeSelection(_ notification: Notification) {
      if !updating && !hasMarkedText { onSelection?(editor?.selectedRange()) }
    }

    /// Clears the reported selection when editing ends.
    public func textDidEndEditing(_ notification: Notification) { onSelection?(nil) }

    /// Routes multiline editor commands to the form's key handler.
    public func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      if !textView.hasMarkedText(), multilineCommand?(textView, selector) == true { return true }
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
  extension UITextView {
    fileprivate var plainText: String {
      get { text ?? "" }
      set { text = newValue }
    }
    fileprivate var isComposing: Bool { markedTextRange != nil }
    fileprivate var activeSelection: NSRange { selectedRange }
  }

  extension ContentField: UITextViewDelegate {
    /// Publishes edits from the multiline editor.
    public func textViewDidChange(_ textView: UITextView) { changed() }

    /// Reports the selection when multiline editing begins.
    public func textViewDidBeginEditing(_ textView: UITextView) {
      onActivate?()
      onSelection?(textView.selectedRange)
    }

    /// Forwards selection changes from the multiline editor.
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

struct SearchField {
  let prompt: String
  @NativeValue var text: String
  var identifier: String?
  var isFocused: NativeValue<Bool>?
  var submit: (@MainActor () -> Void)?
  var escape: (@MainActor () -> Bool)?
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

  final class Coordinator: NSObject {
    var field: SearchField
    #if os(macOS)
      var focusToken: Int?
    #endif
    init(_ field: SearchField) { self.field = field }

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
      view.identify(identifier)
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
      if let view = notification.object as? NSSearchField { changed(view.stringValue) }
    }

    func controlTextDidBeginEditing(_ notification: Notification) { focusChanged(true) }
    func controlTextDidEndEditing(_ notification: Notification) { focusChanged(false) }
    func searchFieldDidEndSearching(_ sender: NSSearchField) { changed("") }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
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

  struct MacSearchField: NativeControlConfiguration {
    @NativeValue var text: String
    let placeholder: String
    let identifier: String
    var focusOnInsertion = false
    var dismiss: (@MainActor () -> Void)?
    let focusToken: Int
    let submit: @MainActor () -> Void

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
        guard needsKeyboard, isAttachedToWindow else { return }
        RunLoop.main.perform { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.needsKeyboard, let window = unsafe self.window else { return }
            self.needsKeyboard = false
            window.makeFirstResponder(self)
          }
        }
      }
    }

    typealias Coordinator = SearchField.Coordinator
    typealias Control = Field
    func makeCoordinator() -> SearchField.Coordinator { searchField(for: nil).makeCoordinator() }

    func makeControl(context: Context) -> Field {
      let field = searchField(for: nil).makeTextField(delegate: context.coordinator)
      field.sendsSearchStringImmediately = true
      context.coordinator.focusToken = focusOnInsertion ? nil : focusToken
      return field
    }

    func refresh(_ field: Field, context: Context) {
      searchField(for: field).update(
        field, coordinator: context.coordinator, enabled: context.environment.isEnabled,
        size: context.environment.controlSize)
      guard context.coordinator.focusToken != focusToken else { return }
      context.coordinator.focusToken = focusToken
      field.requestFocus()
    }

    private func searchField(for view: Field?) -> SearchField {
      SearchField(
        placeholder, text: $text, identifier: identifier, submit: submit,
        escape: { [weak view] in
          if let dismiss {
            dismiss()
            return true
          }
          guard !text.isEmpty else { return false }
          view?.stringValue = ""
          text = ""
          return true
        })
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
      view.addTarget(delegate, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
      view.setContentHuggingPriority(.defaultLow, for: .horizontal)
      view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      view.identify(identifier)
      return view
    }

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
      Task { @MainActor [weak view] in
        guard let view, !view.isFirstResponder else { return }
        view.becomeFirstResponder()
      }
    }
  }

  extension SearchField.Coordinator: UITextFieldDelegate {
    @objc func edited(_ sender: UISearchTextField) { changed(sender.text ?? "") }
    func textFieldDidBeginEditing(_ textField: UITextField) { focusChanged(true) }
    func textFieldDidEndEditing(_ textField: UITextField) { focusChanged(false) }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if textField.markedTextRange != nil {
        textField.unmarkText()
        return false
      }
      if let submit = field.submit { submit() } else { textField.resignFirstResponder() }
      return true
    }
  }
#endif
