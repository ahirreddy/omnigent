internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

extension NativeView {
  func pinToBrowserBounds(of parent: NativeView) {
    frame = parent.bounds
    #if os(macOS)
      autoresizingMask = [.width, .height]
    #else
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
    #endif
    parent.addSubview(self)
  }
}

extension NativeLabel {
  static func browser(
    _ text: String = "", secondary: Bool = false, lines: Int = 1,
    style: NativeFont.TextStyle = .body
  ) -> NativeLabel {
    NativeLabel(text, font: .preferredFont(forTextStyle: style), secondary: secondary, lines: lines)
  }
}

extension NativeStack {
  static func centered(_ views: [NativeView], spacing: CGFloat = 8) -> NativeStack {
    let stack = NativeStack(.vertical, spacing: spacing, alignment: .center)
    stack.appendSpace()
    for view in views { stack.append(view) }
    stack.appendSpace()
    return stack
  }
}

extension NativeButton {
  static func plain(
    _ title: String, symbol: String? = nil, id: String? = nil,
    pressed: (@MainActor () -> Void)? = nil
  ) -> NativeButton {
    let button = NativeButton(
      title, symbol: symbol, role: .standard, id: id, iconOnly: symbol != nil, pressed: pressed)
    #if os(macOS)
      button.isBordered = false
    #else
      if symbol != nil { button.configuration?.contentInsets = .zero }
    #endif
    return button
  }

  static func bordered(
    _ title: String, symbol: String? = nil, role: NativeButtonRole = .standard, id: String? = nil,
    pressed: (@MainActor () -> Void)? = nil
  ) -> NativeButton {
    let button = NativeButton(title, symbol: symbol, role: role, id: id, pressed: pressed)
    #if os(iOS)
      if role == .standard {
        var config = UIButton.Configuration.bordered()
        config.title = title
        config.image = symbol.flatMap { UIImage(systemName: $0) }
        config.imagePadding = 4
        button.configuration = config
      }
    #endif
    return button
  }

  func update(title: String, symbol: String? = nil) {
    setTitle(title)
    setSymbol(symbol)
    setHelp(symbol != nil ? title : nil)
  }

  func setTint(_ color: NativeColor?) {
    #if os(macOS)
      contentTintColor = color
    #else
      configuration?.baseForegroundColor = color
    #endif
  }
}

extension NativeTextField {
  func selectAllText() {
    #if os(macOS)
      textField.selectText(nil)
    #else
      textField.selectAll(nil)
    #endif
  }

  func resignFocus() {
    #if os(macOS)
      if textField.currentEditor() != nil { window?.makeFirstResponder(nil) }
    #else
      textField.resignFirstResponder()
    #endif
  }
}

extension NativeMenuItem {
  static func grouped(_ groups: [[NativeMenuItem]]) -> [NativeMenuItem] {
    var result: [NativeMenuItem] = []
    for group in groups where !group.isEmpty {
      var entries = group
      if !result.isEmpty { entries[0].separatorBefore = true }
      result.append(contentsOf: entries)
    }
    return result
  }
}

/// Selectable details remain reachable even in a short split pane.
final class BrowserMessagePanel: NativeLayoutView {
  private let content = NativeStack(.vertical, spacing: 14)

  static func unavailable(
    requested: BrowserEngineKind, error: BrowserError, controller: BrowserController
  ) -> BrowserMessagePanel {
    var buttons: [NativeButton] = []
    if requested != .system {
      buttons.append(
        .bordered("Use \(BrowserEngineKind.system.displayName)", role: .primary) {
          controller.switchEngine(to: .system)
        })
    }
    buttons.append(.bordered("Retry") { controller.retry() })
    let panel = BrowserMessagePanel(
      title: "\(requested.displayName) is unavailable",
      message: error.localizedDescription, actions: buttons)
    panel.identify("browser.engineUnavailable")
    return panel
  }

  static func certificate(
    _ prompt: BrowserCertificatePrompt, allowsProceeding: Bool, resolve: @escaping (Bool) -> Void
  ) -> BrowserMessagePanel {
    var actions = [
      NativeButton.bordered("Go Back", role: .primary, id: "browser.certificate.back") {
        resolve(false)
      }
    ]
    let host = prompt.url?.host(percentEncoded: false)
    if prompt.isOverridable && allowsProceeding {
      actions.append(
        .bordered(
          "Proceed to \(host ?? "the site") (unsafe)", id: "browser.certificate.proceed"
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

  private init(title: String, message text: String, detail: String? = nil, actions: [NativeButton])
  {
    super.init(frame: .zero)
    let tint: NativeColor = detail != nil ? .systemRed : .primaryLabel
    let icon = NativeIcon(
      symbol: detail == nil ? "exclamationmark.triangle" : "exclamationmark.shield.fill",
      pointSize: 24, tintColor: tint)
    let heading = NativeLabel.browser(title, lines: 0, style: .title2)
    heading.textColor = tint
    let header = NativeStack(.horizontal, spacing: 10, alignment: .center)
    header.append(icon, fixed: 30)
    header.append(heading, share: 1)

    let body = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: NativeFont.preferredFont(forTextStyle: .body),
        .foregroundColor: NativeColor.primaryLabel,
      ])
    if let detail, !detail.isEmpty {
      body.append(
        NSAttributedString(
          string: "\n\n\(detail)",
          attributes: [
            .font: NativeFont.monospaced(size: 12),
            .foregroundColor: NativeColor.systemGray,
          ]))
    }
    let message = NativeSelectableText()
    #if os(macOS)
      message.textField.attributedStringValue = body
    #else
      message.textView.attributedText = body
    #endif
    let scroll = NativeScrollPane(content: message)
    let buttons = NativeWrapRow(spacing: 8, views: actions)
    content.append(header)
    content.append(scroll, share: 1)
    content.append(buttons)
    addSubview(content)
    applyBackground()
  }

  private func applyBackground() {
    #if os(macOS)
      setSurface(background: .windowBackgroundColor)
    #else
      setSurface(background: .systemBackground)
    #endif
  }

  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyBackground()
    }
  #endif

  override func arrange(in rect: CGRect) {
    let width = max(1, min(rect.width - 48, 520))
    let maxHeight = max(1, rect.height - 48)
    let height = min(maxHeight, content.contentSizeThatFits(width: width).height)
    content.place(
      x: floor((rect.width - width) / 2), y: max(24, floor((rect.height - height) / 2)),
      width: width, height: height)
  }
}

final class BrowserBanner: NativeBlurSurface {
  convenience init(error: BrowserError, dismiss: (@MainActor () -> Void)? = nil) {
    let button = dismiss.map { action in
      NativeButton.plain("Dismiss", symbol: "xmark", pressed: action)
    }
    self.init(
      text: error.localizedDescription, symbol: "exclamationmark.triangle.fill",
      actions: button.map { [$0] } ?? [], lines: 3)
    identify(dismiss == nil ? "browser.errorBanner" : "browser.tab.errorBanner")
  }

  convenience init(
    blocked: BrowserBlockedPopup, open: @escaping @MainActor () -> Void,
    dismiss: @escaping @MainActor () -> Void
  ) {
    var actions: [NativeButton] = []
    if blocked.url != nil { actions.append(.bordered("Open", pressed: open)) }
    actions.append(.plain("Dismiss", symbol: "xmark", pressed: dismiss))
    self.init(
      text: "Popup blocked: \(blocked.url?.absoluteString ?? "a window")",
      symbol: "rectangle.on.rectangle.slash", actions: actions)
    identify("browser.popupBlocked")
  }

  private init(text: String, symbol: String, actions: [NativeButton], lines: Int = 1) {
    let label = NativeLabel.browser(text, lines: lines, style: .callout)
    label.setToolTip(text)
    let row = NativeStack(
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 10, vertical: 8),
      alignment: .center)
    row.append(NativeIcon(symbol: symbol, tintColor: .primaryLabel), fixed: 20)
    row.append(label, share: 1)
    for button in actions { row.append(button) }
    super.init(style: .popover, cornerRadius: 8, content: row)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? 480, 480)
    let measured = super.preferredSize(in: .init(width: width, height: limit.height))
    return CGSize(width: min(width, max(measured.width, 120)), height: max(34, measured.height))
  }
}

/// Virtualizes the browser's library and settings rows. The native table owns scroll position.
final class BrowserRowList: NativeLayoutView {
  private let list: NativeListView<Int, Int>
  private var currentReuseID = "browser.row"
  var emptyView: NativeView? {
    get { list.emptyView }
    set { list.emptyView = newValue }
  }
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

  func show<Item, Row: NativeView>(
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
  private let placeholder = NativeLabel.browser("", secondary: true)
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
    placeholder.value = title
    placeholder.configureAccessibility(isElement: false)
    editor.configureAccessibility(id: identifier, label: title)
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
      addSubview(scroll)
    #else
      editor.adjustsFontForContentSizeCategory = true
      editor.setSurface(background: .surfaceFill, cornerRadius: 8)
      addSubview(editor)
    #endif
    addSubview(placeholder)
  }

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
    placeholder.place(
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
