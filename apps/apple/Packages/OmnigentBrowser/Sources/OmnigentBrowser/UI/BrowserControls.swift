import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias BrowserButtonBase = NSButton
  typealias BrowserFieldBase = NSTextField
  typealias BrowserLabel = NSTextField
  typealias BrowserImageView = NSImageView
  typealias BrowserSwitch = NSSwitch
#else
  import UIKit
  typealias BrowserButtonBase = UIButton
  typealias BrowserFieldBase = UITextField
  typealias BrowserLabel = UILabel
  typealias BrowserImageView = UIImageView
  typealias BrowserSwitch = UISwitch
#endif

extension BrowserPlatformView {
  func browserID(_ identifier: String) {
    #if os(macOS)
      setAccessibilityIdentifier(identifier)
      (self as? NSControl)?.cell?.setAccessibilityIdentifier(identifier)
    #else
      accessibilityIdentifier = identifier
    #endif
  }

  func pinToBrowserBounds(of parent: BrowserPlatformView) {
    frame = parent.bounds
    #if os(macOS)
      autoresizingMask = [.width, .height]
    #else
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
    #endif
    parent.addSubview(self)
  }
}

extension BrowserLabel {
  static func browserLabel(_ text: String, secondary: Bool = false, lines: Int = 1) -> BrowserLabel
  {
    #if os(macOS)
      let label = NSTextField(wrappingLabelWithString: text)
      label.maximumNumberOfLines = lines
      label.textColor = secondary ? .secondaryLabelColor : .labelColor
    #else
      let label = UILabel()
      label.text = text
      label.numberOfLines = lines
      label.textColor = secondary ? .secondaryLabel : .label
      label.adjustsFontForContentSizeCategory = true
    #endif
    label.font = .preferredFont(forTextStyle: .body)
    if lines == 1 { label.lineBreakMode = .byTruncatingTail }
    return label
  }

  var browserText: String {
    get {
      #if os(macOS)
        stringValue
      #else
        text ?? ""
      #endif
    }
    set {
      #if os(macOS)
        stringValue = newValue
      #else
        text = newValue
      #endif
    }
  }

}

/// A target-action button whose command can change when its table row is reused.
final class BrowserButton: BrowserButtonBase {
  enum Style { case plain, normal, primary, destructive }
  var pressed: (() -> Void)?

  init(
    _ title: String, icon: String? = nil, identifier: String? = nil,
    style: Style = .normal, action: (() -> Void)? = nil
  ) {
    pressed = action
    super.init(frame: .zero)
    #if os(macOS)
      bezelStyle = .rounded
      isBordered = style != .plain
      if style == .primary { bezelColor = .controlAccentColor }
      if style == .destructive { contentTintColor = .systemRed }
      target = self
      self.action = #selector(invoke)
    #else
      switch style {
      case .plain: configuration = .plain()
      case .normal: configuration = .bordered()
      case .primary: configuration = .filled()
      case .destructive:
        configuration = .bordered()
        tintColor = .systemRed
      }
      addTarget(self, action: #selector(invoke), for: .primaryActionTriggered)
    #endif
    setLabel(title, icon: icon)
    if let identifier { browserID(identifier) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func setLabel(_ title: String, icon: String? = nil) {
    #if os(macOS)
      self.title = icon == nil ? title : ""
      image = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: title) }
      imagePosition = icon == nil ? .noImage : .imageOnly
      toolTip = icon == nil ? nil : title
      setAccessibilityLabel(title)
    #else
      configuration?.title = icon == nil ? title : nil
      configuration?.image = icon.flatMap { UIImage(systemName: $0) }
      if icon != nil { configuration?.contentInsets = .zero }
      accessibilityLabel = title
    #endif
  }

  @objc private func invoke() { pressed?() }
}

/// Editable controls preserve the native input context, selection and marked text.
final class BrowserTextField: BrowserFieldBase {
  var edit: ((String) -> Void)?
  var submit: (() -> Void)?
  var commandSubmit: (() -> Void)?
  var focusChanged: ((Bool) -> Void)?
  var moveSelection: ((Int) -> Void)?
  var cancel: (() -> Void)?

  init(_ placeholder: String, identifier: String? = nil) {
    super.init(frame: .zero)
    #if os(macOS)
      placeholderString = placeholder
      bezelStyle = .roundedBezel
      setAccessibilityLabel(placeholder)
      delegate = self
    #else
      self.placeholder = placeholder
      accessibilityLabel = placeholder
      font = .preferredFont(forTextStyle: .body)
      adjustsFontForContentSizeCategory = true
      borderStyle = .roundedRect
      clearButtonMode = .whileEditing
      returnKeyType = .done
      delegate = self
      addTarget(self, action: #selector(valueChanged), for: .editingChanged)
    #endif
    if let identifier { browserID(identifier) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if let commandSubmit, currentEditor() != nil, event.charactersIgnoringModifiers == "\r",
        event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command
      {
        commandSubmit()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }

    override func becomeFirstResponder() -> Bool {
      let accepted = super.becomeFirstResponder()
      if accepted { focusChanged?(true) }
      return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
      super.textDidEndEditing(notification)
      focusChanged?(false)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      var inputs: [String] =
        moveSelection == nil ? [] : [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow]
      if cancel != nil { inputs.append(UIKeyCommand.inputEscape) }
      var commands = inputs.map {
        let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(moveResult(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
      if commandSubmit != nil {
        commands.append(
          UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(moveResult(_:))))
      }
      return commands + (super.keyCommands ?? [])
    }

    @objc private func moveResult(_ command: UIKeyCommand) {
      if command.input == "\r" {
        commandSubmit?()
      } else if command.input == UIKeyCommand.inputEscape {
        cancel?()
      } else {
        moveSelection?(command.input == UIKeyCommand.inputDownArrow ? 1 : -1)
      }
    }
  #endif

  var value: String {
    get {
      #if os(macOS)
        stringValue
      #else
        text ?? ""
      #endif
    }
    set {
      guard newValue != value else { return }
      #if os(macOS)
        stringValue = newValue
      #else
        text = newValue
      #endif
    }
  }
}

#if os(macOS)
  extension BrowserTextField: NSTextFieldDelegate {
    func controlTextDidBeginEditing(_ notification: Notification) { focusChanged?(true) }

    func controlTextDidChange(_ notification: Notification) { edit?(stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      guard !textView.hasMarkedText() else { return false }
      if selector == #selector(NSResponder.moveDown(_:)), let moveSelection {
        moveSelection(1)
        return true
      }
      if selector == #selector(NSResponder.moveUp(_:)), let moveSelection {
        moveSelection(-1)
        return true
      }
      if selector == #selector(NSResponder.insertNewline(_:)), let submit {
        submit()
        return true
      }
      if selector == #selector(NSResponder.cancelOperation(_:)), let cancel {
        cancel()
        return true
      }
      return false
    }
  }
#else
  extension BrowserTextField: UITextFieldDelegate {
    func textFieldDidBeginEditing(_ textField: UITextField) { focusChanged?(true) }
    func textFieldDidEndEditing(_ textField: UITextField) { focusChanged?(false) }
    @objc fileprivate func valueChanged() { edit?(value) }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if let submit { submit() } else { resignFirstResponder() }
      return false
    }
  }
#endif

extension BrowserButton {
  func browserHelp(_ text: String) {
    #if os(macOS)
      toolTip = text
      setAccessibilityHelp(text)
    #else
      accessibilityHint = text
    #endif
  }
}
