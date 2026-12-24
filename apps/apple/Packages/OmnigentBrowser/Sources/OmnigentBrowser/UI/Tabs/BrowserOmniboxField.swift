internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

/// A single native editor owns focus and marked text across page, bookmark and icon updates.
final class BrowserOmniboxField: NativeLayoutView {
  private let model: BrowserTabModel
  private let environment: BrowserEnvironment
  private let field = OmniboxTextField("Search or enter address", id: "browser.omnibox")
  private let capsule = NativeView()
  private let icon = NativeIcon()
  private let suggestions = BrowserOmniboxSuggestionList()
  private weak var overlayHost: NativeView?
  private let address = NativeObservation()
  private let controls = NativeObservation()
  private let requests = NativeObservation()
  private var requested: Int
  private var hasFocus = false
  private var changed = false
  var editingChanged: ((Bool) -> Void)?
  var commandsActive = true {
    didSet { if !commandsActive && hasFocus { resign() } }
  }
  #if os(macOS)
    private let star = NativeButton.plain("", symbol: "star", id: "browser.bookmarkStar")
    private let errorPopover = NativePopover()
  #else
    private let display = UIButton()
    private let reload: BrowserNavigationButton
    private let clear = NativeButton.plain(
      "Clear", symbol: "xmark.circle.fill", id: "browser.omnibox.clear")
    private let cancel = NativeButton.plain("Cancel", id: "browser.omnibox.cancel")
    private let progress = BrowserLoadingProgress(identifier: "browser.progress")
    private let loading = NativeObservation()
  #endif

  init(model: BrowserTabModel, environment: BrowserEnvironment) {
    self.model = model
    self.environment = environment
    requested = model.omniboxFocusRequest
    #if os(iOS)
      reload = BrowserNavigationButton(model: model, action: .reload)
    #endif
    super.init(frame: .zero)
    for child in [capsule, icon, field] as [NativeView] { addSubview(child) }
    configureControls()
    field.edit = { [weak self] text in self?.editing(text) }
    field.submit = { [weak self] in self?.submit() }
    field.cancel = { [weak self] in self?.revert() }
    field.focusChanged = { [weak self] in self?.changeFocus($0) }
    field.moveSelection = { [weak self] in self?.suggestions.move($0) }
    suggestions.choose = { [weak self] in self?.choose($0) }
    attachmentDidChange = { [weak self] attached in self?.attach(attached) }
    address.bind { model.url } update: { [weak self] _ in self?.revert() }
    requests.bind {
      model.omniboxFocusRequest
    } update: { [weak self] request in
      guard let self, requested != request else { return }
      requested = request
      focus()
    }
  }

  /// The suggestion list belongs to the tab, even when the field is in a toolbar.
  func installSuggestions(in host: NativeView) {
    overlayHost = host
    host.addSubview(suggestions)
  }

  private func attach(_ attached: Bool) {
    guard attached else {
      suggestions.isHidden = true
      #if os(macOS)
        errorPopover.close(animated: false)
      #endif
      return
    }
    // AppKit can give the first field the keyboard while ordering a new window.
    Task { [weak self, requested] in
      guard let self, isAttachedToWindow, self.requested == requested, !changed else { return }
      if requested > 0 && model.showsEmptyPage { focus() }
      #if os(macOS)
        if let window, !model.showsEmptyPage && field.currentEditor() != nil {
          let page = model.tab?.keyboardView
          window.makeFirstResponder(commandsActive && page?.window === window ? page : nil)
        }
      #endif
    }
  }

  private func focus() {
    guard commandsActive, let window else { return }
    #if os(macOS)
      window.makeFirstResponder(field)
      field.selectText(nil)
    #else
      if !window.isHidden { field.becomeFirstResponder() }
      field.selectAll(nil)
    #endif
  }

  private func changeFocus(_ value: Bool) {
    guard value != hasFocus else { return }
    hasFocus = value
    if value {
      #if os(macOS)
        if let editor = field.currentEditor() as? NSTextView {
          editor.isAutomaticTextReplacementEnabled = false
          editor.isAutomaticSpellingCorrectionEnabled = false
        }
      #endif
      // A pointer click places the caret after focus moves, so select on the next turn.
      Task { [weak self] in
        guard let self, hasFocus, !changed else { return }
        #if os(macOS)
          field.selectText(nil)
        #else
          field.selectAll(nil)
        #endif
      }
    } else {
      revert()
    }
    editingChanged?(value)
    requestLayout()
  }

  #if os(macOS)
    private func configureControls() {
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.lineBreakMode = .byTruncatingMiddle
      addSubview(star)
      star.onPress = { [model] in model.toggleBookmark() }
      controls.observe { [weak self] in self?.updateControls() }
    }

    private func updateControls() {
      if let image = model.favicon?.image {
        icon.image = image
        icon.contentTintColor = nil
      } else {
        let secure = model.url?.scheme == "https"
        icon.show(symbol: secure ? "lock.fill" : "globe", tintColor: .secondaryLabel)
        icon.configureAccessibility(label: secure ? "Secure" : "Page")
      }
      star.isHidden = model.url.map(BrowserHistoryStore.isRecordable) != true
      let saved = model.isBookmarked
      star.update(
        title: saved ? "Remove Bookmark" : "Bookmark This Page",
        symbol: saved ? "star.fill" : "star")
      star.setTint(saved ? .controlAccent : .secondaryLabel)
      requestLayout()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let height = min(30, rect.height)
      capsule.place(x: 0, y: 0, width: rect.width, height: height)
      capsule.setSurface(
        background: NativeColor.primaryLabel.withAlphaComponent(hasFocus ? 0.11 : 0.07),
        border: NativeColor.controlAccent.withAlphaComponent(0.6),
        borderWidth: hasFocus ? 1.5 : 0, cornerRadius: height / 2)
      icon.place(x: rtl ? rect.width - 26 : 10, y: height / 2 - 8, width: 16, height: 16)
      let trailing: CGFloat = star.isHidden ? 10 : 34
      star.place(x: rtl ? 4 : rect.width - 30, y: 0, width: 26, height: height)
      let textHeight = ceil(field.intrinsicContentSize.height)
      field.place(
        x: rtl ? trailing : 32, y: floor((height - textHeight) / 2),
        width: max(1, rect.width - 32 - trailing), height: textHeight)
      positionSuggestions()
    }
  #else
    private func configureControls() {
      field.borderStyle = .none
      field.clearButtonMode = .never
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
      field.keyboardType = .webSearch
      field.returnKeyType = .go
      field.configureAccessibility(label: "Search or enter address")
      icon.show(symbol: "magnifyingglass", tintColor: .secondaryLabel)
      icon.contentMode = .center
      display.isUserInteractionEnabled = false
      display.isAccessibilityElement = false
      capsule.backgroundColor = .tertiarySystemFill
      capsule.cornerConfiguration = .capsule()
      clear.setTint(.secondaryLabel)
      clear.onPress = { [weak self] in
        self?.field.value = ""
        self?.editing("")
      }
      cancel.onPress = { [weak self] in self?.resign() }
      for view in [display, reload, clear, cancel, progress] as [UIView] { addSubview(view) }
      controls.bind { [model] in model.url } update: { [weak self] url in
        self?.display.configuration = BrowserAddressDisplay(url: url).buttonConfiguration()
      }
      loading.observe { [weak self] in
        guard let self else { return }
        progress.update(loading: model.isLoading, progress: model.estimatedProgress)
      }
    }

    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let extra = hasFocus ? ceil(cancel.intrinsicContentSize.width) + 8 : 0
      let width = max(1, rect.width - extra)
      capsule.place(x: rtl ? extra : 0, y: 0, width: width, height: 44)
      cancel.isHidden = !hasFocus
      cancel.place(x: rtl ? 0 : width + 8, y: 0, width: max(0, extra - 8), height: 44)
      icon.isHidden = !hasFocus
      icon.place(x: rtl ? capsule.frame.maxX - 40 : capsule.frame.minX, y: 0, width: 40, height: 44)
      display.isHidden = hasFocus
      field.place(x: capsule.frame.minX + 40, y: 0, width: max(1, width - 80), height: 44)
      field.textColor = hasFocus ? .primaryLabel : .clear
      field.placeholder = hasFocus ? "Search or enter address" : nil
      display.place(in: field.frame)
      let trailing = CGRect(
        x: rtl ? capsule.frame.minX : capsule.frame.maxX - 40, y: 0, width: 40, height: 44)
      reload.place(in: trailing)
      reload.isHidden = hasFocus
      clear.place(in: trailing)
      clear.isHidden = !hasFocus || field.value.isEmpty
      progress.place(
        x: capsule.frame.minX + 20, y: 41.5, width: max(0, width - 40), height: 2.5)
      positionSuggestions()
    }
  #endif

  private func editing(_ text: String) {
    changed = true
    suggestions.show(
      BrowserOmnibox.suggestions(
        for: text, searchEngine: environment.settings.searchEngine,
        history: environment.history(for: model.profileID),
        bookmarks: environment.bookmarks(for: model.profileID),
        openTabs: environment.openTabSummaries(excluding: model.id).filter {
          $0.profileID == model.profileID
        }))
    requestLayout()
    positionSuggestions()
  }

  private func revert() {
    changed = false
    suggestions.show([])
    let text = model.url?.absoluteString ?? ""
    field.value = text == "about:blank" ? "" : text
    requestLayout()
  }

  private func resign() {
    #if os(macOS)
      if field.currentEditor() != nil { window?.makeFirstResponder(nil) }
    #else
      field.resignFirstResponder()
    #endif
    changeFocus(false)
    revert()
  }

  private func submit() {
    if let selected = suggestions.highlighted {
      choose(selected)
      return
    }
    do {
      try model.submitOmnibox(field.value)
      resign()
    } catch {
      showError(error.localizedDescription)
    }
  }

  private func choose(_ entry: BrowserOmniboxSuggestion) {
    resign()
    if case .openTab(let id) = entry.kind, let switchTo = environment.onSwitchToTab {
      switchTo(id)
    } else {
      model.load(entry.url, typed: entry.kind == .navigate)
      revert()
    }
  }

  private func showError(_ text: String) {
    #if os(macOS)
      let label = NativeLabel.browser(text, lines: 0)
      let width: CGFloat = 240
      let container = NativeStack(insets: .init(14), views: [label])
      errorPopover.present(
        container, size: CGSize(width: width + 28, height: label.height(for: width) + 28),
        from: field)
    #else
      NativeViewContext(view: self).acknowledge("", message: text)
    #endif
  }

  func positionSuggestions() {
    guard let overlayHost, !suggestions.isHidden else { return }
    let anchor = convert(capsule.frame, to: overlayHost)
    let available = max(1, overlayHost.bounds.width - 8)
    #if os(macOS)
      let width = min(available, min(640, max(420, anchor.width)))
    #else
      let width = min(available, anchor.width)
    #endif
    let xOrigin = isLayoutRightToLeft ? anchor.maxX - width : anchor.minX
    let left = min(max(4, xOrigin), overlayHost.bounds.width - width - 4)
    let top = anchor.maxY + 4
    var bottom = overlayHost.bounds.height
    #if os(iOS)
      let keyboard = overlayHost.keyboardLayoutGuide.layoutFrame
      if keyboard.height > 0 { bottom = min(bottom, keyboard.minY) }
    #endif
    let size = suggestions.contentSizeThatFits(width: width, height: max(0, bottom - top))
    suggestions.place(in: CGRect(origin: CGPoint(x: left, y: top), size: size))
  }
}

#if os(macOS)
  private final class OmniboxTextField: NSTextField, NSTextFieldDelegate {
    var edit: ((String) -> Void)?
    var submit: (() -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var moveSelection: ((Int) -> Void)?
    var cancel: (() -> Void)?
    var value: String {
      get { stringValue }
      set { if newValue != stringValue { stringValue = newValue } }
    }

    init(_ placeholder: String, id: String) {
      super.init(frame: .zero)
      placeholderString = placeholder
      bezelStyle = .roundedBezel
      delegate = self
      identify(id, label: placeholder)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func becomeFirstResponder() -> Bool {
      let accepted = super.becomeFirstResponder()
      if accepted { focusChanged?(true) }
      return accepted
    }
    override func textDidEndEditing(_ notification: Notification) {
      super.textDidEndEditing(notification)
      focusChanged?(false)
    }
    func controlTextDidBeginEditing(_ notification: Notification) { focusChanged?(true) }
    func controlTextDidChange(_ notification: Notification) { edit?(stringValue) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      guard !textView.hasMarkedText() else { return false }
      switch selector {
      case #selector(NSResponder.moveDown(_:)) where moveSelection != nil: moveSelection?(1)
      case #selector(NSResponder.moveUp(_:)) where moveSelection != nil: moveSelection?(-1)
      case #selector(NSResponder.insertNewline(_:)) where submit != nil: submit?()
      case #selector(NSResponder.cancelOperation(_:)) where cancel != nil: cancel?()
      default: return false
      }
      return true
    }
  }
#else
  private final class OmniboxTextField: UITextField, UITextFieldDelegate {
    var edit: ((String) -> Void)?
    var submit: (() -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var moveSelection: ((Int) -> Void)?
    var cancel: (() -> Void)?
    var value: String {
      get { text ?? "" }
      set { if newValue != text { text = newValue } }
    }

    init(_ placeholder: String, id: String) {
      super.init(frame: .zero)
      self.placeholder = placeholder
      font = .preferredFont(forTextStyle: .body)
      adjustsFontForContentSizeCategory = true
      borderStyle = .roundedRect
      delegate = self
      addTarget(self, action: #selector(valueChanged), for: .editingChanged)
      identify(id, label: placeholder)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var keyCommands: [UIKeyCommand] {
      let inputs = [
        UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputEscape,
      ]
      return inputs.map {
        let cmd = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(handleKey(_:)))
        cmd.wantsPriorityOverSystemBehavior = true
        return cmd
      } + (super.keyCommands ?? [])
    }

    @objc private func handleKey(_ command: UIKeyCommand) {
      if command.input == UIKeyCommand.inputEscape {
        cancel?()
      } else {
        moveSelection?(command.input == UIKeyCommand.inputDownArrow ? 1 : -1)
      }
    }
    func textFieldDidBeginEditing(_ textField: UITextField) { focusChanged?(true) }
    func textFieldDidEndEditing(_ textField: UITextField) { focusChanged?(false) }
    @objc private func valueChanged() { edit?(value) }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if let submit { submit() } else { resignFirstResponder() }
      return false
    }
  }
#endif

/// The suggestion panel lives in the tab's overlay space so rows below the toolbar receive clicks.
final class BrowserOmniboxSuggestionList: NativeBlurSurface {
  private let contentStack = NativeStack(insets: ContentInsets(4))
  private lazy var scroll = NativeScrollPane(content: contentStack)
  private var entries: [BrowserOmniboxSuggestion] = []
  private var rows: [NativeButton] = []
  var choose: ((BrowserOmniboxSuggestion) -> Void)?
  private(set) var selected = 0
  #if os(macOS)
    private let rowHeight: CGFloat = 26
  #else
    private let rowHeight: CGFloat = 44
  #endif

  init() {
    super.init(style: .popover, cornerRadius: 10)
    content = scroll
    identify("browser.omnibox.suggestions")
    #if os(macOS)
      wantsLayer = true
      layer?.shadowOpacity = 0.22
      layer?.shadowRadius = 8
      layer?.shadowOffset = CGSize(width: 0, height: -4)
    #else
      layer.shadowOpacity = 0.22
      layer.shadowRadius = 8
      layer.shadowOffset = CGSize(width: 0, height: 4)
    #endif
    isHidden = true
  }

  var highlighted: BrowserOmniboxSuggestion? {
    selected > 0 && entries.indices.contains(selected) ? entries[selected] : nil
  }

  func move(_ delta: Int) {
    selected = min(max(0, selected + delta), max(0, entries.count - 1))
    highlight()
    if rows.indices.contains(selected) { scroll.reveal(rows[selected]) }
  }

  func show(_ suggestions: [BrowserOmniboxSuggestion]) {
    entries = suggestions
    selected = 0
    isHidden = suggestions.isEmpty
    let resize = rows.count != suggestions.count
    if resize { contentStack.reset() }
    while rows.count > suggestions.count { rows.removeLast() }
    for (index, entry) in suggestions.enumerated() {
      if index == rows.count { rows.append(.plain("", id: "browser.omnibox.suggestion.\(index)")) }
      let row = rows[index]
      if resize { contentStack.append(row, fixed: rowHeight) }
      configure(row, entry: entry)
      row.onPress = { [weak self] in self?.choose?(entry) }
    }
    highlight()
    scroll.move(to: 0)
    requestLayout()
  }

  private func configure(_ button: NativeButton, entry: BrowserOmniboxSuggestion) {
    let image = Self.icon(entry.kind)
    button.configureAccessibility(label: "\(entry.title), \(entry.subtitle)")
    #if os(macOS)
      button.refusesFirstResponder = true
      button.alignment = .natural
      button.imagePosition = .imageLeading
      button.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
      button.lineBreakMode = .byTruncatingTail
      let text = NSMutableAttributedString(
        string: "  \(entry.title)", attributes: [.foregroundColor: NativeColor.primaryLabel])
      text.append(
        NSAttributedString(
          string: "   \(entry.subtitle)",
          attributes: [
            .foregroundColor: NativeColor.secondaryLabel,
            .font: NativeFont.preferredFont(forTextStyle: .caption1),
          ]))
      button.attributedTitle = text
    #else
      button.contentHorizontalAlignment = .leading
      button.configuration?.image = UIImage(systemName: image)
      button.configuration?.imagePadding = 8
      button.configuration?.title = entry.title
      button.configuration?.subtitle = entry.subtitle
      button.configuration?.titleLineBreakMode = .byTruncatingTail
      button.configuration?.subtitleLineBreakMode = .byTruncatingTail
      button.setTint(.primaryLabel)
    #endif
  }

  private func highlight() {
    for (index, button) in rows.enumerated() {
      let active = index == selected
      button.configureAccessibility(selected: active)
      button.setSurface(
        background: active ? NativeColor.controlAccent.withAlphaComponent(0.18) : nil,
        cornerRadius: 6)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 420, height: CGFloat(rows.count) * rowHeight + 8)
  }

  private static func icon(_ kind: BrowserOmniboxSuggestion.Kind) -> String {
    switch kind {
    case .navigate: "globe"
    case .search: "magnifyingglass"
    case .history: "clock"
    case .bookmark: "star"
    case .openTab: "square.on.square"
    }
  }
}

/// Find follows requests from both the page's selection and the window's Edit menu.
final class BrowserFindBar: NativeLayoutView {
  private let model: BrowserTabModel
  private let field = NativeTextField("Find in page", id: "browser.find.field")
  private let count = NativeLabel.browser(secondary: true)
  private let match = NativeButton.plain("Match Case", symbol: "textformat")
  private let done = NativeButton.plain("Done", id: "browser.find.done")
  private let row = NativeStack(
    .horizontal, spacing: 4, insets: ContentInsets(horizontal: 10, vertical: 0), alignment: .center)
  private let observation = NativeObservation()
  private var focusRequest: Int?
  private var selectAllRequest: Int?
  private var query: String
  private var caseSensitive: Bool
  var commandsActive: Bool {
    didSet { if commandsActive != oldValue { update() } }
  }

  init(model: BrowserTabModel, commandsActive: Bool = true) {
    self.model = model
    self.commandsActive = commandsActive
    query = model.find.query
    caseSensitive = model.find.caseSensitive
    super.init(frame: .zero)
    identify("browser.find")
    count.identify("browser.find.count")
    count.font = .monospacedDigit(size: 12)
    let previous = NativeButton.plain("Previous", symbol: "chevron.up") {
      Task { await model.findNext(forward: false) }
    }
    let nextMatch = NativeButton.plain("Next", symbol: "chevron.down") {
      Task { await model.findNext() }
    }
    #if os(macOS)
      let slot: CGFloat = 28
      match.setButtonType(.pushOnPushOff)
    #else
      let slot: CGFloat = 44
      field.textField.returnKeyType = .search
    #endif
    row.append(field, share: 1)
    row.append(count)
    for button in [previous, nextMatch, match] { row.append(button, fixed: slot) }
    row.appendSpace()
    row.append(done)
    addSubview(row)
    field.changed = { model.find.query = $0 }
    field.submitted = { Task { await model.findNext() } }
    field.began = { model.find.isFieldFocused = true }
    field.ended = { model.find.isFieldFocused = false }
    field.escaped = { [weak self] in if self?.commandsActive == true { model.hideFindBar() } }
    match.onPress = { model.find.caseSensitive.toggle() }
    done.onPress = { model.hideFindBar() }
    attachmentDidChange = { [weak self] mounted in
      if mounted { self?.update() } else { model.find.isFieldFocused = false }
    }
    observation.observe { [weak self] in self?.update() }
  }

  private func update() {
    let find = model.find
    let needsSearch = query != find.query || caseSensitive != find.caseSensitive
    query = find.query
    caseSensitive = find.caseSensitive
    isHidden = !find.isVisible
    guard find.isVisible else {
      if find.isFieldFocused {
        field.resignFocus()
        find.isFieldFocused = false
      }
      return
    }
    field.value = query
    if needsSearch { Task { [model] in await model.findNext() } }
    count.value = Self.matchText(query: query, result: find.result)
    #if os(macOS)
      done.keyEquivalent = commandsActive ? "\u{1b}" : ""
    #endif
    match.setSelected(caseSensitive)
    match.setTint(caseSensitive ? .controlAccent : .primaryLabel)
    requestLayout()
    updateFocus(find)
  }

  private func updateFocus(_ find: BrowserFindModel) {
    let needsFocus = focusRequest != find.focusRequest
    let select = find.selectAllRequest > 0 && selectAllRequest != find.selectAllRequest
    guard commandsActive, isAttachedToWindow else { return }
    focusRequest = find.focusRequest
    selectAllRequest = find.selectAllRequest
    if needsFocus {
      #if os(iOS)
        if window?.isHidden == false { field.focus() }
      #else
        field.focus()
      #endif
    }
    if select { field.selectAllText() }
  }

  static func matchText(query: String, result: BrowserFindResult?) -> String {
    guard !query.isEmpty, let result else { return "" }
    guard result.matchFound else { return "No matches" }
    if let count = result.matchCount { return "\(result.activeMatch ?? 1) of \(count)" }
    return "Found"
  }
}
