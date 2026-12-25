internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

final class BrowserOmniboxField: NativeLayoutView {
  fileprivate let model: BrowserTabModel
  private let environment: BrowserEnvironment
  fileprivate let field = OmniboxTextField("Search or enter address", id: "browser.omnibox")
  fileprivate let capsule = NativeView()
  fileprivate let icon = NativeIcon()
  fileprivate let platform = OmniboxPlatformState()
  private let suggestions = BrowserOmniboxSuggestionList()
  private weak var overlayHost: NativeView?
  private let address = NativeObservation()
  private let requests = NativeObservation()
  private var requested: Int
  fileprivate var hasFocus = false
  private var changed = false
  var editingChanged: ((Bool) -> Void)?
  var commandsActive = true {
    didSet { if !commandsActive && hasFocus { resign() } }
  }
  init(model: BrowserTabModel, environment: BrowserEnvironment) {
    self.model = model
    self.environment = environment
    requested = model.omniboxFocusRequest
    super.init(frame: .zero)
    addSubviews([capsule, icon, field])
    installPlatformChrome()
    field.edit = { [weak self] in self?.editing($0) }
    field.submit = { [weak self] in self?.submit() }
    field.cancel = { [weak self] in self?.revert() }
    field.focusChanged = { [weak self] in self?.changeFocus($0) }
    field.moveSelection = { [weak self] in self?.suggestions.move($0) }
    suggestions.choose = { [weak self] in self?.choose($0) }
    attachmentDidChange = { [weak self] in self?.attach($0) }
    address.bind {
      model.url
    } update: { [weak self] _ in
      self?.revert()
    }
    requests.bind {
      model.omniboxFocusRequest
    } update: { [weak self] request in
      guard let self, requested != request else { return }
      requested = request
      focus()
    }
  }
  func installSuggestions(in host: NativeView) {
    overlayHost = host
    host.addSubview(suggestions)
  }
  private func attach(_ attached: Bool) {
    guard attached else {
      suggestions.isHidden = true
      dismissPlatformPopover()
      return
    }
    // AppKit can give the first field the keyboard while ordering a new window.
    Task { [weak self, requested] in
      guard let self, isAttachedToWindow, self.requested == requested, !changed else { return }
      if requested > 0 && model.showsEmptyPage { focus() }
      relinquishUnwantedMacFocus()
    }
  }
  private func focus() {
    guard commandsActive, canAcceptPlatformFocus else { return }
    field.focusKeyboard()
    field.selectAllInput()
  }
  private func changeFocus(_ value: Bool) {
    guard value != hasFocus else { return }
    hasFocus = value
    if value {
      field.disableAutocorrect()
      // Pointer click places the caret after focus moves, so select on the next turn.
      Task { [weak self] in
        guard let self, hasFocus, !changed else { return }
        field.selectAllInput()
      }
    } else {
      revert()
    }
    editingChanged?(value)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    arrangePlatformChrome(in: rect)
    positionSuggestions()
  }
  fileprivate func editing(_ text: String) {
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
  fileprivate func resign() {
    field.resignInput()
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
    } catch { showPlatformError(error.localizedDescription) }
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
  func positionSuggestions() {
    guard let overlayHost, !suggestions.isHidden else { return }
    let anchor = convert(capsule.frame, to: overlayHost)
    let available = max(1, overlayHost.bounds.width - 8)
    let width = min(
      available, browserValue(mac: min(640, max(420, anchor.width)), touch: anchor.width))
    let xOrigin = isLayoutRightToLeft ? anchor.maxX - width : anchor.minX
    let left = min(max(4, xOrigin), overlayHost.bounds.width - width - 4)
    let top = anchor.maxY + 4
    let bottom = overlayHost.keyboardAdjustedBounds(in: overlayHost.bounds).maxY
    let size = suggestions.contentSizeThatFits(width: width, height: max(0, bottom - top))
    suggestions.place(in: CGRect(origin: CGPoint(x: left, y: top), size: size))
  }
}

private final class OmniboxTextField: BrowserTextFieldBase {
  var edit: ((String) -> Void)?
  var submit: (() -> Void)?
  var focusChanged: ((Bool) -> Void)?
  var moveSelection: ((Int) -> Void)?
  var cancel: (() -> Void)?
  init(_ placeholder: String, id: String) {
    super.init(frame: .zero)
    configurePlatformField(placeholder: placeholder, id: id)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

final class BrowserOmniboxSuggestionList: NativeBlurSurface {
  private let contentStack = NativeStack(insets: ContentInsets(4))
  private lazy var scroll = NativeScrollPane(content: contentStack)
  private var entries: [BrowserOmniboxSuggestion] = []
  private var rows: [NativeButton] = []
  var choose: ((BrowserOmniboxSuggestion) -> Void)?
  private(set) var selected = 0
  private let rowHeight: CGFloat = browserValue(mac: 26, touch: 44)
  init() {
    super.init(style: .popover, cornerRadius: 10)
    content = scroll
    identify("browser.omnibox.suggestions")
    applyPopoverShadow()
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
      row.configureAccessibility(label: "\(entry.title), \(entry.subtitle)")
      styleSuggestion(row, entry: entry, symbol: Self.icon(entry.kind))
      row.onPress = { [weak self] in self?.choose?(entry) }
    }
    highlight()
    scroll.move(to: 0)
    requestLayout()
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

final class BrowserFindBar: NativeLayoutView {
  private let model: BrowserTabModel
  private let field = NativeTextField("Find in page", id: "browser.find.field")
  private let count = NativeLabel.browser(secondary: true)
  private let match = NativeButton.plain("Match Case", symbol: "textformat")
  private let done = NativeButton.plain("Done", id: "browser.find.done")
  private let row = NativeStack(
    .horizontal, spacing: 4, insets: ContentInsets(horizontal: 10, vertical: 0))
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
    let slot: CGFloat = browserValue(mac: 28, touch: 44)
    match.setToggleStyle()
    field.setReturnKey(search: true)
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
    done.setEscapeKey(commandsActive)
    match.setSelected(caseSensitive)
    match.setTint(caseSensitive ? .controlAccent : .primaryLabel)
    requestLayout()
    let needsFocus = focusRequest != find.focusRequest
    let select = find.selectAllRequest > 0 && selectAllRequest != find.selectAllRequest
    guard commandsActive, isAttachedToWindow else { return }
    focusRequest = find.focusRequest
    selectAllRequest = find.selectAllRequest
    if needsFocus { field.focusIfVisible() }
    if select { field.selectAllText() }
  }
  static func matchText(query: String, result: BrowserFindResult?) -> String {
    guard !query.isEmpty, let result else { return "" }
    guard result.matchFound else { return "No matches" }
    return result.matchCount.map { "\(result.activeMatch ?? 1) of \($0)" } ?? "Found"
  }
}

#if os(macOS)
  private final class OmniboxPlatformState {
    let star = NativeButton.plain("", symbol: "star", id: "browser.bookmarkStar")
    let errorPopover = NativePopover()
    let controls = NativeObservation()
  }

  extension BrowserOmniboxField {
    fileprivate var canAcceptPlatformFocus: Bool { window != nil }
    fileprivate func dismissPlatformPopover() { platform.errorPopover.close(animated: false) }
    fileprivate func relinquishUnwantedMacFocus() {
      guard let window, !model.showsEmptyPage, field.currentEditor() != nil else { return }
      let page = model.tab?.keyboardView
      window.makeFirstResponder(commandsActive && page?.window === window ? page : nil)
    }
    fileprivate func installPlatformChrome() {
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.lineBreakMode = .byTruncatingMiddle
      addSubview(platform.star)
      platform.star.onPress = { [model] in model.toggleBookmark() }
      platform.controls.observe { [weak self] in self?.updateMacControls() }
      onAppearanceChange { [weak self] in self?.requestLayout() }
    }
    private func updateMacControls() {
      if let image = model.favicon?.image {
        icon.image = image
        icon.contentTintColor = nil
      } else {
        let secure = model.url?.scheme == "https"
        icon.show(symbol: secure ? "lock.fill" : "globe", tintColor: .secondaryLabel)
        icon.configureAccessibility(label: secure ? "Secure" : "Page")
      }
      platform.star.isHidden = model.url.map(BrowserHistoryStore.isRecordable) != true
      let saved = model.isBookmarked
      platform.star.update(
        title: saved ? "Remove Bookmark" : "Bookmark This Page",
        symbol: saved ? "star.fill" : "star")
      platform.star.setTint(saved ? .controlAccent : .secondaryLabel)
      requestLayout()
    }
    fileprivate func showPlatformError(_ text: String) {
      let label = NativeLabel.browser(text, lines: 0)
      let width: CGFloat = 240
      platform.errorPopover.present(
        NativeStack(insets: .init(14), views: [label]),
        size: CGSize(width: width + 28, height: label.height(for: width) + 28), from: field)
    }
    fileprivate func arrangePlatformChrome(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let height = min(30, rect.height)
      capsule.place(x: 0, y: 0, width: rect.width, height: height)
      capsule.setSurface(
        background: NativeColor.primaryLabel.withAlphaComponent(hasFocus ? 0.11 : 0.07),
        border: NativeColor.controlAccent.withAlphaComponent(0.6), borderWidth: hasFocus ? 1.5 : 0,
        cornerRadius: height / 2)
      icon.place(x: rtl ? rect.width - 26 : 10, y: height / 2 - 8, width: 16, height: 16)
      let trailing: CGFloat = platform.star.isHidden ? 10 : 34
      platform.star.place(x: rtl ? 4 : rect.width - 30, y: 0, width: 26, height: height)
      let textHeight = ceil(field.intrinsicContentSize.height)
      field.place(
        x: rtl ? trailing : 32, y: floor((height - textHeight) / 2),
        width: max(1, rect.width - 32 - trailing), height: textHeight)
    }
  }

  extension OmniboxTextField: NSTextFieldDelegate {
    fileprivate func configurePlatformField(placeholder: String, id: String) {
      placeholderString = placeholder
      bezelStyle = .roundedBezel
      delegate = self
      identify(id, label: placeholder)
    }
    fileprivate var value: String {
      get { stringValue }
      set { if newValue != stringValue { stringValue = newValue } }
    }
    fileprivate func selectAllInput() { selectText(nil) }
    fileprivate func resignInput() { if currentEditor() != nil { window?.makeFirstResponder(nil) } }
    fileprivate func disableAutocorrect() {
      if let editor = currentEditor() as? NSTextView {
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
      }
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

  extension BrowserOmniboxSuggestionList {
    fileprivate func styleSuggestion(
      _ button: NativeButton, entry: BrowserOmniboxSuggestion, symbol: String
    ) {
      button.refusesFirstResponder = true
      button.alignment = .natural
      button.imagePosition = .imageLeading
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.lineBreakMode = .byTruncatingTail
      let text = NSMutableAttributedString(
        string: "  \(entry.title)", attributes: [.foregroundColor: NativeColor.primaryLabel])
      text.append(
        .styled(
          "   \(entry.subtitle)", font: .preferredFont(forTextStyle: .caption1),
          color: .secondaryLabel))
      button.attributedTitle = text
    }
  }
#else
  private final class OmniboxPlatformState {
    let display = UIButton()
    var reload: BrowserNavigationButton?
    let clear = NativeButton.plain(
      "Clear", symbol: "xmark.circle.fill", id: "browser.omnibox.clear")
    let cancel = NativeButton.plain("Cancel", id: "browser.omnibox.cancel")
    let progress = BrowserLoadingProgress(identifier: "browser.progress")
    let controls = NativeObservation()
    let loading = NativeObservation()
  }

  extension BrowserOmniboxField {
    fileprivate var canAcceptPlatformFocus: Bool { window?.isHidden == false }
    fileprivate func dismissPlatformPopover() {}
    fileprivate func relinquishUnwantedMacFocus() {}
    fileprivate func showPlatformError(_ text: String) {
      NativeViewContext(view: self).acknowledge("", message: text)
    }
    fileprivate func installPlatformChrome() {
      let reload = BrowserNavigationButton(model: model, action: .reload)
      platform.reload = reload
      field.borderStyle = .none
      field.clearButtonMode = .never
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
      field.keyboardType = .webSearch
      field.returnKeyType = .go
      field.configureAccessibility(label: "Search or enter address")
      icon.show(symbol: "magnifyingglass", tintColor: .secondaryLabel)
      icon.contentMode = .center
      platform.display.isUserInteractionEnabled = false
      platform.display.isAccessibilityElement = false
      capsule.backgroundColor = .tertiarySystemFill
      capsule.cornerConfiguration = .capsule()
      platform.clear.setTint(.secondaryLabel)
      platform.clear.onPress = { [weak self] in
        self?.field.value = ""
        self?.editing("")
      }
      platform.cancel.onPress = { [weak self] in self?.resign() }
      addSubviews([platform.display, reload, platform.clear, platform.cancel, platform.progress])
      platform.controls.bind { [model] in
        model.url
      } update: { [weak self] url in
        self?.platform.display.configuration = BrowserAddressDisplay(url: url).buttonConfiguration()
      }
      platform.loading.observe { [weak self] in
        guard let self else { return }
        platform.progress.update(loading: model.isLoading, progress: model.estimatedProgress)
      }
    }
    fileprivate func arrangePlatformChrome(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let focused = hasFocus
      let extra = focused ? ceil(platform.cancel.intrinsicContentSize.width) + 8 : 0
      let width = max(1, rect.width - extra)
      capsule.place(x: rtl ? extra : 0, y: 0, width: width, height: 44)
      platform.cancel.isHidden = !focused
      platform.cancel.place(x: rtl ? 0 : width + 8, y: 0, width: max(0, extra - 8), height: 44)
      icon.isHidden = !focused
      icon.place(x: rtl ? capsule.frame.maxX - 40 : capsule.frame.minX, y: 0, width: 40, height: 44)
      platform.display.isHidden = focused
      field.place(x: capsule.frame.minX + 40, y: 0, width: max(1, width - 80), height: 44)
      field.textColor = focused ? .primaryLabel : .clear
      field.placeholder = focused ? "Search or enter address" : nil
      platform.display.place(in: field.frame)
      let trailing = CGRect(
        x: rtl ? capsule.frame.minX : capsule.frame.maxX - 40, y: 0, width: 40, height: 44)
      platform.reload?.place(in: trailing)
      platform.reload?.isHidden = focused
      platform.clear.place(in: trailing)
      platform.clear.isHidden = !focused || field.value.isEmpty
      platform.progress.place(
        x: capsule.frame.minX + 20, y: 41.5, width: max(0, width - 40), height: 2.5)
    }
  }

  extension OmniboxTextField: UITextFieldDelegate {
    fileprivate func configurePlatformField(placeholder: String, id: String) {
      self.placeholder = placeholder
      font = .preferredFont(forTextStyle: .body)
      adjustsFontForContentSizeCategory = true
      borderStyle = .roundedRect
      delegate = self
      addTarget(self, action: #selector(valueChanged), for: .editingChanged)
      identify(id, label: placeholder)
    }
    fileprivate var value: String {
      get { text ?? "" }
      set { if newValue != text { text = newValue } }
    }
    fileprivate func selectAllInput() { selectAll(nil) }
    fileprivate func resignInput() { resignFirstResponder() }
    fileprivate func disableAutocorrect() {}
    override var keyCommands: [UIKeyCommand] {
      [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputEscape].map {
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
    @objc private func valueChanged() { edit?(value) }
    func textFieldDidBeginEditing(_ textField: UITextField) { focusChanged?(true) }
    func textFieldDidEndEditing(_ textField: UITextField) { focusChanged?(false) }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if let submit { submit() } else { resignFirstResponder() }
      return false
    }
  }

  extension BrowserOmniboxSuggestionList {
    fileprivate func styleSuggestion(
      _ button: NativeButton, entry: BrowserOmniboxSuggestion, symbol: String
    ) {
      button.contentHorizontalAlignment = .leading
      button.configuration?.image = UIImage(systemName: symbol)
      button.configuration?.imagePadding = 8
      button.configuration?.title = entry.title
      button.configuration?.subtitle = entry.subtitle
      button.configuration?.titleLineBreakMode = .byTruncatingTail
      button.configuration?.subtitleLineBreakMode = .byTruncatingTail
      button.setTint(.primaryLabel)
    }
  }
#endif
