internal import CoreGraphics
internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

#if os(macOS)
  nonisolated func browserValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value
  ) -> Value { mac() }

  func currentCGContext() -> CGContext? { NSGraphicsContext.current?.cgContext }

  extension NativeView {
    var isCompactWidth: Bool { false }
    func keyboardAdjustedBounds(in rect: CGRect) -> CGRect { rect }
    func applySystemBackground() {}
    func applyTouchSurfaceFill() {}
    func applyGroupedBackground() {}
    func hideAccessibilityElements() {}
    func configureCanvasRedraw() { layerContentsRedrawPolicy = .duringViewResize }
    func setMobileCustomActions(_ actions: [(String, @MainActor () -> Bool)]) {}
    func applyPopoverShadow() {
      wantsLayer = true
      layer?.shadowOpacity = 0.22
      layer?.shadowRadius = 8
      layer?.shadowOffset = CGSize(width: 0, height: -4)
    }
    func pinToBrowserBounds(of parent: NativeView) {
      frame = parent.bounds
      autoresizingMask = [.width, .height]
      parent.addSubview(self)
    }
  }

  extension NativeSelectableText {
    func setAttributed(_ value: NSAttributedString) { textField.attributedStringValue = value }
  }

  extension NativeScrollPane {
    func hideHorizontalIndicator() { scrollView.hasHorizontalScroller = false }
    func dismissKeyboardOnDrag() {}
  }

  extension NativeSearchField {
    func dismissKeyboard() {}
  }

  extension NativeSegmentsBase {
    var chosenSegment: Int {
      get { selectedSegment }
      set { selectedSegment = newValue }
    }
    func configureSymbolSegments(
      _ items: [(symbol: String, title: String)], target: AnyObject, action: Selector
    ) {
      segmentCount = items.count
      self.target = target
      self.action = action
      for (index, item) in items.enumerated() {
        setImage(
          NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title),
          forSegment: index)
        setToolTip(item.title, forSegment: index)
      }
    }
  }

  extension NativeMenuButton {
    func styleBookmarkFolder() {
      isBordered = false
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      font = .preferredFont(forTextStyle: .callout)
    }
    func setTouchPrimaryTint() {}
  }

  extension NativeButton {
    static func plain(
      _ title: String, symbol: String? = nil, id: String? = nil,
      pressed: (@MainActor () -> Void)? = nil
    ) -> NativeButton {
      let button = NativeButton(
        title, symbol: symbol, role: .standard, id: id, iconOnly: symbol != nil, pressed: pressed)
      button.isBordered = false
      return button
    }
    static func bordered(
      _ title: String, symbol: String? = nil, role: NativeButtonRole = .standard,
      id: String? = nil, pressed: (@MainActor () -> Void)? = nil
    ) -> NativeButton { NativeButton(title, symbol: symbol, role: role, id: id, pressed: pressed) }
    func setTint(_ color: NativeColor?) { contentTintColor = color }
    func setTouchPrimaryTint() {}
    func setCompactSize() { controlSize = .small }
    func setToggleStyle() { setButtonType(.pushOnPushOff) }
    func setEscapeKey(_ enabled: Bool) { keyEquivalent = enabled ? "\u{1b}" : "" }
    func styleLeadingMenuRow(image: NativeImage?) {
      self.image = image
      imagePosition = .imageLeading
      alignment = .natural
    }
    func styleBookmarkLink() {
      font = .preferredFont(forTextStyle: .callout)
      cell?.lineBreakMode = .byTruncatingTail
    }
    func styleCompactTouchButton() {}
    func styleNavigationIcon(isHistory: Bool, tooltip: String) { setToolTip(tooltip) }
  }

  extension NativeTextField {
    func selectAllText() { textField.selectText(nil) }
    func resignFocus() {
      if textField.currentEditor() != nil { window?.makeFirstResponder(nil) }
    }
    func focusIfVisible() { focus() }
    func setReturnKey(search: Bool = false, go: Bool = false) {}
  }
#else
  nonisolated func browserValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value
  ) -> Value { touch() }

  func currentCGContext() -> CGContext? { UIGraphicsGetCurrentContext() }

  extension NativeView {
    var isCompactWidth: Bool { traitCollection.horizontalSizeClass == .compact }
    func keyboardAdjustedBounds(in rect: CGRect) -> CGRect {
      var area = rect.inset(by: safeAreaInsets)
      let keyboard = keyboardLayoutGuide.layoutFrame
      if keyboard.height > 0 {
        area.size.height = max(0, min(area.height, keyboard.minY - area.minY))
      }
      return area
    }
    func applySystemBackground() { backgroundColor = .systemBackground }
    func applyTouchSurfaceFill() { setSurface(background: .surfaceFill) }
    func applyGroupedBackground() { backgroundColor = .systemGroupedBackground }
    func hideAccessibilityElements() { accessibilityElementsHidden = true }
    func configureCanvasRedraw() {
      isOpaque = false
      contentMode = .redraw
    }
    func setMobileCustomActions(_ actions: [(String, @MainActor () -> Bool)]) {
      accessibilityCustomActions = actions.map { title, perform in
        UIAccessibilityCustomAction(name: title) { _ in perform() }
      }
    }
    func applyPopoverShadow() {
      layer.shadowOpacity = 0.22
      layer.shadowRadius = 8
      layer.shadowOffset = CGSize(width: 0, height: 4)
    }
    func pinToBrowserBounds(of parent: NativeView) {
      frame = parent.bounds
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
      parent.addSubview(self)
    }
  }

  extension NativeSelectableText {
    func setAttributed(_ value: NSAttributedString) { textView.attributedText = value }
  }

  extension NativeScrollPane {
    func hideHorizontalIndicator() { scrollView.showsHorizontalScrollIndicator = false }
    func dismissKeyboardOnDrag() { scrollView.keyboardDismissMode = .onDrag }
  }

  extension NativeSearchField {
    func dismissKeyboard() { searchField.resignFirstResponder() }
  }

  extension NativeSegmentsBase {
    var chosenSegment: Int {
      get { selectedSegmentIndex }
      set { selectedSegmentIndex = newValue }
    }
    func configureSymbolSegments(
      _ items: [(symbol: String, title: String)], target: AnyObject, action: Selector
    ) {
      addTarget(target, action: action, for: .valueChanged)
      for (index, item) in items.enumerated() {
        let icon = UIImage(systemName: item.symbol)
        icon?.accessibilityLabel = item.title
        insertSegment(with: icon, at: index, animated: false)
      }
    }
  }

  extension NativeMenuButton {
    func styleBookmarkFolder() {
      configuration?.baseForegroundColor = .label
      configuration?.titleLineBreakMode = .byTruncatingTail
    }
    func setTouchPrimaryTint() { configuration?.baseForegroundColor = .label }
  }

  extension NativeButton {
    static func plain(
      _ title: String, symbol: String? = nil, id: String? = nil,
      pressed: (@MainActor () -> Void)? = nil
    ) -> NativeButton {
      let button = NativeButton(
        title, symbol: symbol, role: .standard, id: id, iconOnly: symbol != nil, pressed: pressed)
      if symbol != nil { button.configuration?.contentInsets = .zero }
      return button
    }
    static func bordered(
      _ title: String, symbol: String? = nil, role: NativeButtonRole = .standard,
      id: String? = nil, pressed: (@MainActor () -> Void)? = nil
    ) -> NativeButton {
      let button = NativeButton(title, symbol: symbol, role: role, id: id, pressed: pressed)
      if role == .standard {
        var config = UIButton.Configuration.bordered()
        config.title = title
        config.image = symbol.flatMap { UIImage(systemName: $0) }
        config.imagePadding = 4
        button.configuration = config
      }
      return button
    }
    func setTint(_ color: NativeColor?) { configuration?.baseForegroundColor = color }
    func setTouchPrimaryTint() { setTint(.primaryLabel) }
    func setCompactSize() {}
    func setToggleStyle() {}
    func setEscapeKey(_ enabled: Bool) {}
    func styleLeadingMenuRow(image: NativeImage?) {
      configuration?.image = image
      configuration?.imagePadding = 8
      contentHorizontalAlignment = .leading
    }
    func styleBookmarkLink() { setTint(.primaryLabel) }
    func styleCompactTouchButton() {
      configuration?.contentInsets = .init(top: 4, leading: 6, bottom: 4, trailing: 6)
      configuration?.titleLineBreakMode = .byWordWrapping
    }
    func styleNavigationIcon(isHistory: Bool, tooltip: String) {
      setTint(.primaryLabel)
      configuration?.preferredSymbolConfigurationForImage =
        .init(textStyle: isHistory ? .title3 : .body)
    }
  }

  extension NativeTextField {
    func selectAllText() { textField.selectAll(nil) }
    func resignFocus() { textField.resignFirstResponder() }
    func focusIfVisible() { if window?.isHidden == false { focus() } }
    func setReturnKey(search: Bool = false, go: Bool = false) {
      if search { textField.returnKeyType = .search }
      if go { textField.returnKeyType = .go }
    }
  }
#endif

final class BrowserProgressBar: NativeLayoutView {
  #if os(macOS)
    private let indicator = NSProgressIndicator()
    override init(frame: CGRect) {
      super.init(frame: frame)
      indicator.style = .bar
      indicator.maxValue = 1
      indicator.isIndeterminate = false
      addSubview(indicator)
    }
    func update(visible: Bool, value: Double, indeterminate: Bool = false) {
      isHidden = !visible
      let fraction = value.isFinite ? min(1, max(0, value)) : 0
      indicator.isIndeterminate = indeterminate
      if indeterminate && visible {
        indicator.startAnimation(nil)
      } else {
        indicator.stopAnimation(nil)
        indicator.doubleValue = fraction
      }
    }
  #else
    private let indicator = UIProgressView(progressViewStyle: .default)
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(indicator)
    }
    func update(visible: Bool, value: Double, indeterminate: Bool = false) {
      isHidden = !visible
      let fraction = value.isFinite ? min(1, max(0, value)) : 0
      indicator.isHidden = indeterminate
      indicator.progress = Float(fraction)
    }
  #endif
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
  func update(title: String, symbol: String? = nil) {
    setTitle(title)
    setSymbol(symbol)
    setHelp(symbol != nil ? title : nil)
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
    message.setAttributed(body)
    let scroll = NativeScrollPane(content: message)
    let buttons = NativeWrapRow(spacing: 8, views: actions)
    content.append(header)
    content.append(scroll, share: 1)
    content.append(buttons)
    addSubview(content)
    setSurface(background: .windowBackground)
    onAppearanceChange { [weak self] in self?.setSurface(background: .windowBackground) }
  }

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

final class BrowserRowList: NativeLayoutView {
  private let list: NativeListView<Int, Int>
  private var currentReuseID = "browser.row"
  var emptyView: NativeView? {
    get { list.emptyView }
    set { list.emptyView = newValue }
  }

  init(rowHeight: CGFloat) {
    list = NativeListView(style: .plain, rowHeight: .fixed(rowHeight))
    super.init(frame: .zero)
    list.usesAlternatingRowBackgrounds = true
    configurePlatform()
    addSubview(list)
  }

  #if os(macOS)
    var selectionChanged: ((Int) -> Void)? {
      didSet { list.selectionMode = selectionChanged == nil ? .none : .single() }
    }
    var selectionTable: NSTableView { list.tableView }
    private func configurePlatform() {
      list.onSelectionChanged = { [weak self] selection in
        self?.selectionChanged?(selection.first ?? -1)
      }
    }
  #else
    private func configurePlatform() {
      list.showsSeparators = true
      list.tableView.separatorInset = .zero
      list.tableView.keyboardDismissMode = .onDrag
    }
  #endif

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

final class BrowserTextEditor: NativeLayoutView {
  private let placeholder = NativeLabel.browser("", secondary: true)
  var changed: ((String) -> Void)?

  init(_ title: String, identifier: String) {
    super.init(frame: .zero)
    placeholder.value = title
    placeholder.configureAccessibility(isElement: false)
    editor.configureAccessibility(id: identifier, label: title)
    editor.font = .preferredFont(forTextStyle: .body)
    configurePlatform()
    addSubview(placeholder)
  }

  private func update() {
    placeholder.isHidden = !text.isEmpty
    changed?(text)
  }

  override func arrange(in rect: CGRect) {
    arrangeEditor(in: rect)
    placeholder.place(
      x: 8, y: 8, width: max(0, rect.width - 16), height: placeholder.intrinsicContentSize.height)
  }

  #if os(macOS)
    let editor = NSTextView()
    private let scroll = NSScrollView()
    var text: String {
      get { editor.string }
      set {
        editor.string = newValue
        placeholder.isHidden = !newValue.isEmpty
      }
    }
    func configureAddressInput() {}
    func dismissKeyboard() {}

    private func configurePlatform() {
      editor.delegate = self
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
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === placeholder ? editor : hit
    }

    private func arrangeEditor(in rect: CGRect) {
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
    func configureAddressInput() {
      editor.autocorrectionType = .no
      editor.autocapitalizationType = .none
    }
    func dismissKeyboard() { editor.resignFirstResponder() }

    private func configurePlatform() {
      editor.delegate = self
      editor.adjustsFontForContentSizeCategory = true
      editor.setSurface(background: .surfaceFill, cornerRadius: 8)
      addSubview(editor)
    }

    private func arrangeEditor(in rect: CGRect) { editor.place(in: rect) }
  #endif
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
