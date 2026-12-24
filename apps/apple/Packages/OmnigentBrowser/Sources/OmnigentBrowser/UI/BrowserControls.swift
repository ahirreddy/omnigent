internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

#if os(macOS)
  typealias BrowserButtonBase = NSButton
  typealias BrowserFieldBase = NSTextField
  typealias BrowserLabel = NSTextField
  typealias BrowserImageView = NSImageView
  typealias BrowserSwitch = NSSwitch
#else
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

/// Selectable details remain reachable even in a short split pane.
final class BrowserMessagePanel: NativeLayoutView {
  private let icon = BrowserImageView()
  private let heading: BrowserLabel
  private let actions: [BrowserButton]
  #if os(macOS)
    private let scroll = NSScrollView()
    private let message = NSTextField(wrappingLabelWithString: "")
  #else
    private let scroll = UITextView()
  #endif

  static func unavailable(
    requested: BrowserEngineKind, error: BrowserError, controller: BrowserController
  ) -> BrowserMessagePanel {
    var buttons: [BrowserButton] = []
    if requested != .system {
      buttons.append(
        BrowserButton("Use \(BrowserEngineKind.system.displayName)", style: .primary) {
          controller.switchEngine(to: .system)
        })
    }
    buttons.append(BrowserButton("Retry") { controller.retry() })
    let panel = BrowserMessagePanel(
      title: "\(requested.displayName) is unavailable",
      message: error.localizedDescription, actions: buttons)
    panel.identify("browser.engineUnavailable")
    return panel
  }

  static func certificate(
    _ prompt: BrowserCertificatePrompt, allowsProceeding: Bool, resolve: @escaping (Bool) -> Void
  ) -> BrowserMessagePanel {
    let back = BrowserButton("Go Back", identifier: "browser.certificate.back", style: .primary) {
      resolve(false)
    }
    #if os(macOS)
      back.keyEquivalent = "\r"
    #endif
    var actions = [back]
    let host = prompt.url?.host(percentEncoded: false)
    if prompt.isOverridable && allowsProceeding {
      actions.append(
        BrowserButton(
          "Proceed to \(host ?? "the site") (unsafe)",
          identifier: "browser.certificate.proceed"
        ) { resolve(true) })
    }
    let message = "\(host ?? "This site") may be impersonating the real site. \(prompt.message)"
    let certificate =
      prompt.subject.isEmpty && prompt.issuer.isEmpty
      ? ""
      : "Certificate: \(prompt.subject), issued by \(prompt.issuer). Error \(prompt.errorCode)."
    let panel = BrowserMessagePanel(
      title: "Your connection is not private",
      message: message, detail: certificate, actions: actions)
    panel.identify("browser.certificate.interstitial")
    return panel
  }

  private init(title: String, message text: String, detail: String? = nil, actions: [BrowserButton])
  {
    self.actions = actions
    heading = BrowserLabel.browserLabel(title, lines: 0)
    super.init(frame: .zero)
    heading.font = .preferredFont(forTextStyle: .title2)
    let name = detail == nil ? "exclamationmark.triangle" : "exclamationmark.shield.fill"
    let body = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: NativeFont.preferredFont(forTextStyle: .body),
        .foregroundColor: heading.textColor ?? .systemGray,
      ])
    if let detail, !detail.isEmpty {
      body.append(
        NSAttributedString(
          string: "\n\n\(detail)",
          attributes: [
            .font: NativeFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NativeColor.systemGray,
          ]))
    }
    if detail != nil { heading.textColor = .systemRed }
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 24, weight: .medium))
      icon.contentTintColor = heading.textColor
      message.attributedStringValue = body
      message.isSelectable = true
      scroll.documentView = message
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
    #else
      backgroundColor = .systemBackground
      icon.image = UIImage(systemName: name)
      icon.contentMode = .scaleAspectFit
      icon.tintColor = heading.textColor
      scroll.backgroundColor = .clear
      scroll.isEditable = false
      scroll.isSelectable = true
      scroll.textContainerInset = .zero
      scroll.textContainer.lineFragmentPadding = 0
      scroll.attributedText = body
    #endif
    addSubview(icon)
    addSubview(heading)
    addSubview(scroll)
    for button in actions { addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func draw(_ dirtyRect: NSRect) {
      NSColor.windowBackgroundColor.setFill()
      dirtyRect.fill()
    }
  #endif

  override func arrange(in rect: CGRect) {
    let width = max(1, min(rect.width - 48, 520))
    let left = floor((rect.width - width) / 2)
    let titleHeight = max(28, heading.contentSizeThatFits(width: width - 40).height)
    #if os(macOS)
      let height = message.contentSizeThatFits(width: width).height
      let step: CGFloat = 32
    #else
      let height = ceil(
        scroll.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      let step: CGFloat = 44
    #endif
    let widths = actions.map { max(88, ceil($0.intrinsicContentSize.width) + 8) }
    let stacked = widths.reduce(0, +) + CGFloat(actions.count - 1) * 8 > width
    let footer = stacked ? CGFloat(actions.count) * (step + 6) - 6 : step
    let messageHeight = min(height, max(0, rect.height - titleHeight - footer - 52))
    let top = max(0, floor((rect.height - titleHeight - footer - messageHeight - 28) / 2))
    icon.frame = CGRect(
      x: isLayoutRightToLeft ? left + width - 30 : left, y: top, width: 30, height: 28)
    heading.frame = CGRect(
      x: isLayoutRightToLeft ? left : left + 40, y: top, width: max(1, width - 40),
      height: titleHeight)
    scroll.frame = CGRect(x: left, y: heading.frame.maxY + 14, width: width, height: messageHeight)
    #if os(macOS)
      let room = max(1, scroll.contentSize.width)
      message.frame = CGRect(
        x: 0, y: 0, width: room, height: message.contentSizeThatFits(width: room).height)
    #endif
    var offset: CGFloat = 0
    for (button, intrinsic) in zip(actions, widths) {
      let span = stacked ? width : intrinsic
      let start = isLayoutRightToLeft ? left + width - span : left
      let displacement = stacked ? 0 : (isLayoutRightToLeft ? -offset : offset)
      button.frame = CGRect(
        x: start + displacement, y: scroll.frame.maxY + 14 + (stacked ? offset : 0),
        width: span, height: step)
      offset += stacked ? step + 6 : span + 8
    }
  }
}

final class BrowserBanner: NativeLayoutView {
  private let label: BrowserLabel
  private let icon = BrowserImageView()
  private let actions: [BrowserButton]
  #if os(macOS)
    private let material = NSVisualEffectView()
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
  #endif

  convenience init(error: BrowserError, dismiss: (() -> Void)? = nil) {
    let button = dismiss.map { BrowserButton("Dismiss", icon: "xmark", style: .plain, action: $0) }
    self.init(
      text: error.localizedDescription, symbol: "exclamationmark.triangle.fill",
      actions: button.map { [$0] } ?? [], lines: 3)
    identify(dismiss == nil ? "browser.errorBanner" : "browser.tab.errorBanner")
  }

  convenience init(
    blocked: BrowserBlockedPopup, open: @escaping () -> Void, dismiss: @escaping () -> Void
  ) {
    var actions: [BrowserButton] = []
    if blocked.url != nil { actions.append(BrowserButton("Open", action: open)) }
    actions.append(BrowserButton("Dismiss", icon: "xmark", style: .plain, action: dismiss))
    self.init(
      text: "Popup blocked: \(blocked.url?.absoluteString ?? "a window")",
      symbol: "rectangle.on.rectangle.slash", actions: actions)
    identify("browser.popupBlocked")
  }

  private init(text: String, symbol: String, actions: [BrowserButton], lines: Int = 1) {
    self.actions = actions
    label = BrowserLabel.browserLabel(text, lines: lines)
    super.init(frame: .zero)
    label.font = .preferredFont(forTextStyle: .callout)
    #if os(macOS)
      material.material = .popover
      material.blendingMode = .withinWindow
      material.wantsLayer = true
      material.layer?.cornerRadius = 8
      material.layer?.masksToBounds = true
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      label.toolTip = text
    #else
      material.layer.cornerRadius = 8
      material.clipsToBounds = true
      icon.image = UIImage(systemName: symbol)
      icon.contentMode = .scaleAspectFit
    #endif
    for view in [material, icon, label] as [BrowserPlatformView] { addSubview(view) }
    for button in actions { addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let room = actions.reduce(CGFloat(44)) { $0 + max(32, $1.intrinsicContentSize.width) + 8 }
    let width = min(limit.width ?? 480, ceil(label.intrinsicContentSize.width) + room)
    let text = label.contentSizeThatFits(width: max(1, width - room))
    return CGSize(width: width, height: max(actions.isEmpty ? 30 : 48, text.height + 16))
  }

  override func arrange(in rect: CGRect) {
    material.place(in: rect)
    let rtl = isLayoutRightToLeft
    icon.frame = CGRect(x: rtl ? rect.width - 28 : 8, y: rect.midY - 10, width: 20, height: 20)
    var offset: CGFloat = 8
    for button in actions.reversed() {
      let width = max(32, button.intrinsicContentSize.width)
      button.frame = CGRect(
        x: rtl ? offset : rect.width - offset - width, y: 2, width: width, height: rect.height - 4)
      offset += width + 8
    }
    let width = max(1, rect.width - offset - 36)
    let height = min(rect.height, label.contentSizeThatFits(width: width).height)
    label.frame = CGRect(
      x: rtl ? offset : 36, y: floor(rect.midY - height / 2), width: width, height: height)
  }
}

#if os(macOS)
  typealias BrowserMenuElement = NSMenuItem
  typealias BrowserPopupBase = NSPopUpButton
#else
  typealias BrowserMenuElement = UIMenuElement
  typealias BrowserPopupBase = UIButton
#endif

/// Creates platform menu items directly, including checkmarks for model-backed toggles.
enum BrowserMenus {
  static func action(
    _ title: String, icon: String? = nil, checked: Bool = false, identifier: String? = nil,
    destructive: Bool = false, perform: @escaping () -> Void
  ) -> BrowserMenuElement {
    #if os(macOS)
      let item = BrowserMenuItem(title: title) { perform() }
      item.image = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      item.state = checked ? .on : .off
      item.setAccessibilityIdentifier(identifier)
      return item
    #else
      let action = UIAction(
        title: title, image: icon.flatMap { UIImage(systemName: $0) },
        attributes: destructive ? .destructive : [], state: checked ? .on : .off
      ) { _ in perform() }
      action.accessibilityIdentifier = identifier
      return action
    #endif
  }

  static func submenu(_ title: String, items: [BrowserMenuElement]) -> BrowserMenuElement {
    #if os(macOS)
      let item = NSMenuItem()
      item.title = title
      let menu = NSMenu(title: title)
      for child in items { menu.addItem(child) }
      item.submenu = menu
      return item
    #else
      return UIMenu(title: title, children: items)
    #endif
  }
}

/// A native pull-down control, used for the page menu and bookmark folders.
final class BrowserPopupButton: BrowserPopupBase {
  private let label: String
  private let symbol: String?

  init(_ label: String, symbol: String? = nil, identifier: String? = nil) {
    self.label = label
    self.symbol = symbol
    #if os(macOS)
      super.init(frame: .zero, pullsDown: true)
      isBordered = false
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      if symbol != nil { imagePosition = .imageOnly }
      toolTip = label
      setAccessibilityLabel(label)
    #else
      super.init(frame: .zero)
      configuration = .plain()
      configuration?.baseForegroundColor = .label
      configuration?.contentInsets = .zero
      if let symbol {
        configuration?.image = UIImage(systemName: symbol)
      } else {
        configuration?.title = label
      }
      showsMenuAsPrimaryAction = true
      accessibilityLabel = label
    #endif
    if let identifier { browserID(identifier) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func setGroups(_ groups: [[BrowserMenuElement]]) {
    #if os(macOS)
      let result = NSMenu()
      let title = result.addItem(withTitle: label, action: nil, keyEquivalent: "")
      if let symbol {
        title.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
      }
      for group in groups where !group.isEmpty {
        if result.numberOfItems > 1 { result.addItem(.separator()) }
        for item in group { result.addItem(item) }
      }
      menu = result
    #else
      menu = UIMenu(
        children: groups.filter { !$0.isEmpty }.map {
          UIMenu(options: .displayInline, children: $0)
        })
    #endif
  }
}

/// Virtualizes the browser's library and settings rows. The native table owns scroll position.
final class BrowserRowList: NativeLayoutView {
  private let list: NativeListView<Int, Int>
  private var currentReuseID = "browser.row"
  #if os(macOS)
    var selectionChanged: ((Int) -> Void)? {
      didSet { list.selectionMode = selectionChanged == nil ? .none : .single() }
    }
    var selectionTable: NSTableView { list.tableView }
  #endif

  init(rowHeight: CGFloat) {
    list = NativeListView(style: .plain, rowHeight: .fixed(rowHeight))
    super.init(frame: .zero)
    list.usesAlternatingRowBackgrounds = true
    #if os(macOS)
      list.onSelectionChanged = { [weak self] selection in
        self?.selectionChanged?(selection.first ?? -1)
      }
    #else
      list.showsSeparators = true
      list.tableView.separatorInset = .zero
      list.tableView.keyboardDismissMode = .onDrag
    #endif
    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show<Item, Row: BrowserPlatformView>(
    _ items: [Item], make: @escaping () -> Row, update: @escaping (Row, Item) -> Void
  ) {
    let reuseID = String(reflecting: Row.self)
    let rowTypeChanged = reuseID != currentReuseID
    currentReuseID = reuseID
    list.reuseID = { _ in reuseID }
    list.makeRow = { _ in make() }
    list.configureRow = { view, index, _ in
      guard let row = view as? Row, items.indices.contains(index) else { return }
      update(row, items[index])
    }
    list.apply(rows: Array(items.indices), forceReload: rowTypeChanged)
  }
}

/// A plain-text multiline field for a design request or a pasted list of addresses.
final class BrowserTextEditor: NativeLayoutView {
  private let placeholder = BrowserLabel.browserLabel("", secondary: true)
  var changed: ((String) -> Void)?
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === placeholder ? editor : hit
    }
    let editor = NSTextView()
    private let scroll = NSScrollView()
    var text: String {
      get { editor.string }
      set {
        editor.string = newValue
        placeholder.isHidden = !newValue.isEmpty
      }
    }
  #else
    let editor = UITextView()
    var text: String {
      get { editor.text }
      set {
        editor.text = newValue
        placeholder.isHidden = !newValue.isEmpty
      }
    }
  #endif

  init(_ title: String, identifier: String) {
    super.init(frame: .zero)
    placeholder.browserText = title
    editor.browserID(identifier)
    editor.font = .preferredFont(forTextStyle: .body)
    editor.delegate = self
    #if os(macOS)
      scroll.documentView = editor
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.borderType = .bezelBorder
      editor.textContainerInset = CGSize(width: 2, height: 6)
      editor.isRichText = false
      editor.allowsUndo = true
      editor.autoresizingMask = [.width]
      editor.isVerticallyResizable = true
      editor.isHorizontallyResizable = false
      editor.textContainer?.widthTracksTextView = true
      editor.setAccessibilityLabel(title)
      placeholder.setAccessibilityElement(false)
      addSubview(scroll)
    #else
      editor.adjustsFontForContentSizeCategory = true
      editor.accessibilityLabel = title
      editor.backgroundColor = .secondarySystemBackground
      editor.layer.cornerRadius = 8
      placeholder.isAccessibilityElement = false
      addSubview(editor)
    #endif
    addSubview(placeholder)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      scroll.place(in: rect)
      editor.minSize = scroll.contentSize
      editor.maxSize = CGSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      if editor.frame.width != scroll.contentSize.width
        || editor.frame.height < scroll.contentSize.height
      {
        editor.setFrameSize(
          CGSize(
            width: scroll.contentSize.width,
            height: max(editor.frame.height, scroll.contentSize.height)))
      }
    #else
      editor.place(in: rect)
    #endif
    placeholder.frame = CGRect(
      x: 8, y: 8, width: max(0, rect.width - 16), height: placeholder.intrinsicContentSize.height)
  }

  private func update() {
    placeholder.isHidden = !text.isEmpty
    changed?(text)
  }
}

#if os(macOS)
  extension BrowserTextEditor: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) { update() }
  }
#else
  extension BrowserTextEditor: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { update() }
  }
#endif
