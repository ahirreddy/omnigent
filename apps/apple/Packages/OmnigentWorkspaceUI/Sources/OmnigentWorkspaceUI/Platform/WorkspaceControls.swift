import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias WorkspaceLabelBase = NSTextField
  typealias WorkspaceButtonBase = NSButton
  typealias WorkspaceInputBase = NSTextField
#else
  import UIKit
  typealias WorkspaceLabelBase = UILabel
  typealias WorkspaceButtonBase = UIButton
  typealias WorkspaceInputBase = UITextField
#endif

enum WorkspaceTextStyle {
  case title, heading, body, small, caption, code

  var font: NativeFont {
    #if os(macOS)
      switch self {
      case .title: .systemFont(ofSize: 16, weight: .semibold)
      case .heading: .systemFont(ofSize: 13, weight: .semibold)
      case .body: .systemFont(ofSize: 13)
      case .small: .systemFont(ofSize: 12)
      case .caption: .systemFont(ofSize: 11)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    #else
      switch self {
      case .title: .preferredFont(forTextStyle: .title3)
      case .heading: .preferredFont(forTextStyle: .headline)
      case .body: .preferredFont(forTextStyle: .body)
      case .small: .preferredFont(forTextStyle: .callout)
      case .caption: .preferredFont(forTextStyle: .caption1)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    #endif
  }
}

extension NativeView {
  func identify(_ id: String?, label: String) {
    identify(id)
    #if os(macOS)
      setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
  }

  func place(x left: CGFloat, y top: CGFloat, width: CGFloat, height: CGFloat) {
    let rect = CGRect(x: left, y: top, width: max(0, width), height: max(0, height))
    place(in: rect)
  }
}

extension WorkspaceLabelBase {
  /// A manually positioned AppKit field needs the cell's horizontal insets, too.
  var workspaceLineWidth: CGFloat {
    #if os(macOS)
      ceil(cell?.cellSize.width ?? intrinsicContentSize.width)
    #else
      intrinsicContentSize.width
    #endif
  }
}

final class WorkspaceLabel: WorkspaceLabelBase {
  init(
    _ value: String = "", style: WorkspaceTextStyle = .body, secondary: Bool = false,
    lines: Int = 0
  ) {
    super.init(frame: .zero)
    font = style.font
    #if os(macOS)
      isEditable = false
      isBordered = false
      drawsBackground = false
      maximumNumberOfLines = lines
      cell?.wraps = lines != 1
      textColor = secondary ? .secondaryLabelColor : .labelColor
    #else
      adjustsFontForContentSizeCategory = style != .code
      numberOfLines = lines
      textColor = secondary ? .secondaryLabel : .label
    #endif
    lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    self.value = value
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    var value: String {
      get { stringValue }
      set { if newValue != stringValue { stringValue = newValue } }
    }
  #else
    var value: String {
      get { text ?? "" }
      set { if newValue != text { text = newValue } }
    }
  #endif

  convenience init(inline: AttributedString) {
    self.init()
    let value = NSAttributedString(inline)
    #if os(macOS)
      attributedStringValue = value
      isSelectable = true
    #else
      attributedText = value
    #endif
  }

  func height(for width: CGFloat) -> CGFloat {
    width > 0 ? contentSizeThatFits(width: width).height : 0
  }

  func align(_ alignment: NSTextAlignment) {
    #if os(macOS)
      self.alignment = alignment
    #else
      textAlignment = alignment
    #endif
  }
}

final class WorkspaceButton: WorkspaceButtonBase {
  var invoke: (() -> Void)?

  init(
    _ label: String, symbol: String? = nil, id: String? = nil, iconOnly: Bool = false,
    pressed: (() -> Void)? = nil
  ) {
    super.init(frame: .zero)
    invoke = pressed
    #if os(macOS)
      title = iconOnly ? "" : label
      isBordered = !iconOnly
      bezelStyle = .rounded
      imagePosition = iconOnly ? .imageOnly : (symbol == nil ? .noImage : .imageLeading)
      toolTip = label
      target = self
      action = #selector(run)
    #else
      var config = UIButton.Configuration.plain()
      config.title = iconOnly ? nil : label
      config.imagePadding = 4
      config.contentInsets = .init(top: 2, leading: 4, bottom: 2, trailing: 4)
      config.titleLineBreakMode = .byTruncatingTail
      configuration = config
      addTarget(self, action: #selector(run), for: .primaryActionTriggered)
    #endif
    if let symbol { setSymbol(symbol) }
    identify(id, label: label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func rename(_ label: String) {
    #if os(macOS)
      if imagePosition != .imageOnly { title = label }
      toolTip = label
      setAccessibilityLabel(label)
    #else
      if configuration?.title != nil { configuration?.title = label }
      accessibilityLabel = label
    #endif
  }

  func setSymbol(_ symbol: String) {
    #if os(macOS)
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    #else
      configuration?.image = UIImage(systemName: symbol)
    #endif
  }

  func toggle(_ selected: Bool) {
    #if os(macOS)
      state = selected ? .on : .off
    #else
      isSelected = selected
      configuration?.background.backgroundColor =
        selected ? tintColor.withAlphaComponent(0.15) : .clear
      accessibilityValue = selected ? String(localized: "On") : String(localized: "Off")
    #endif
  }

  #if os(iOS)
    override func accessibilityActivate() -> Bool {
      guard isEnabled, !isHidden, let invoke else { return false }
      invoke()
      return true
    }
  #endif

  @objc private func run() {
    if isEnabled && !isHidden { invoke?() }
  }
}

final class WorkspaceInput: WorkspaceInputBase {
  var changed: ((String) -> Void)?
  var submitted: (() -> Void)?
  var shiftSubmitted: (() -> Void)?
  var escaped: (() -> Void)?
  var ended: (() -> Void)?
  var navigate: ((Bool) -> Bool)?

  init(
    _ placeholder: String, id: String? = nil, label: String? = nil, acceptsShiftReturn: Bool = false
  ) {
    super.init(frame: .zero)
    #if os(macOS)
      if acceptsShiftReturn {
        cell = SubmissionCell(textCell: "")
        isEditable = true
        isBezeled = true
        drawsBackground = true
        usesSingleLineMode = true
      }
      bezelStyle = .roundedBezel
      font = .systemFont(ofSize: 12)
      placeholderString = placeholder
    #else
      self.placeholder = placeholder
      borderStyle = .roundedRect
      font = .preferredFont(forTextStyle: .callout)
      adjustsFontForContentSizeCategory = true
      autocapitalizationType = .none
      autocorrectionType = .no
      smartQuotesType = .no
      smartDashesType = .no
      addTarget(self, action: #selector(edited), for: .editingChanged)
    #endif
    delegate = self
    identify(id, label: label ?? placeholder)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    var value: String {
      get { stringValue }
      set {
        if newValue != stringValue, (currentEditor() as? NSTextView)?.hasMarkedText() != true {
          stringValue = newValue
        }
      }
    }
  #else
    var value: String {
      get { text ?? "" }
      set { if text != newValue, markedTextRange == nil { text = newValue } }
    }
  #endif

  #if os(iOS)
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let key = presses.first?.key, key.keyCode == .keyboardReturnOrEnter,
        key.modifierFlags == .shift, markedTextRange == nil, let shiftSubmitted
      {
        shiftSubmitted()
        return
      }
      if let key = presses.first?.key, key.keyCode == .keyboardTab,
        key.modifierFlags.isSubset(of: [.shift]), markedTextRange == nil,
        navigate?(key.modifierFlags.contains(.shift)) == true
      {
        return
      }
      super.pressesBegan(presses, with: event)
    }
  #endif

  func focus() {
    #if os(macOS)
      unsafe window?.makeFirstResponder(self)
    #else
      becomeFirstResponder()
    #endif
  }
}

#if os(macOS)
  /// The standard field editor maps Return and Shift-Return to the same insertNewline command.
  private final class SubmissionCell: NSTextFieldCell {
    private lazy var editor = SubmissionEditor()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
      editor.isFieldEditor = true
      editor.field = controlView as? WorkspaceInput
      return editor
    }
  }

  private final class SubmissionEditor: NSTextView {
    weak var field: WorkspaceInput?

    override func keyDown(with event: NSEvent) {
      if event.keyCode == 36 || event.keyCode == 76,
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift,
        !hasMarkedText(), let submit = field?.shiftSubmitted
      {
        submit()
      } else {
        super.keyDown(with: event)
      }
    }
  }

  extension WorkspaceInput: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ notification: Notification) { ended?() }
    func controlTextDidChange(_ notification: Notification) { changed?(value) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      guard !textView.hasMarkedText() else { return false }
      if command == #selector(NSResponder.insertTab(_:)), let navigate { return navigate(false) }
      if command == #selector(NSResponder.insertBacktab(_:)), let navigate { return navigate(true) }
      if command == #selector(NSResponder.insertNewline(_:)), let submitted {
        submitted()
        return true
      }
      if command == #selector(NSResponder.cancelOperation(_:)), let escaped {
        escaped()
        return true
      }
      return false
    }
  }
#else
  extension WorkspaceInput: UITextFieldDelegate {
    @objc fileprivate func edited() { changed?(value) }
    func textFieldDidEndEditing(_ textField: UITextField) { ended?() }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard markedTextRange == nil else { return false }
      submitted?()
      resignFirstResponder()
      return false
    }
  }
#endif
