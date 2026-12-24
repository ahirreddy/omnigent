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
  private let field = BrowserTextField("Search or enter address", identifier: "browser.omnibox")
  private let capsule = BrowserPlatformView()
  private let icon = BrowserImageView()
  private let suggestions = BrowserOmniboxSuggestionList()
  private weak var overlayHost: BrowserPlatformView?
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
    private let star = BrowserButton("", identifier: "browser.bookmarkStar", style: .plain)
    private var error: NSPopover?
  #else
    private let display = UIButton()
    private let reload: BrowserNavigationButton
    private let clear = BrowserButton(
      "Clear", icon: "xmark.circle.fill", identifier: "browser.omnibox.clear", style: .plain)
    private let cancel = BrowserButton(
      "Cancel", identifier: "browser.omnibox.cancel", style: .plain)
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
    for child in [capsule, icon, field] as [BrowserPlatformView] { addSubview(child) }
    configureControls()
    field.edit = { [weak self] text in self?.editing(text) }
    field.submit = { [weak self] in self?.submit() }
    field.cancel = { [weak self] in self?.revert() }
    field.focusChanged = { [weak self] in self?.changeFocus($0) }
    field.moveSelection = { [weak self] in self?.suggestions.move($0) }
    suggestions.choose = { [weak self] in self?.choose($0) }
    attachmentDidChange = { [weak self] attached in self?.attach(attached) }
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// The suggestion list belongs to the tab, even when the field is in a toolbar.
  func installSuggestions(in host: BrowserPlatformView) {
    overlayHost = host
    host.addSubview(suggestions)
  }

  private func attach(_ attached: Bool) {
    guard attached else {
      suggestions.isHidden = true
      #if os(macOS)
        error?.close()
      #endif
      return
    }
    // AppKit can give the first field the keyboard while ordering a new window.
    Task { [weak self, requested] in
      guard let self, window != nil, self.requested == requested, !changed else { return }
      if requested > 0 && model.showsEmptyPage {
        focus()
      }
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
      capsule.wantsLayer = true
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.lineBreakMode = .byTruncatingMiddle
      icon.imageScaling = .scaleProportionallyUpOrDown
      addSubview(star)
      star.pressed = { [model] in model.toggleBookmark() }
      controls.observe { [weak self] in self?.updateControls() }
    }

    private func updateControls() {
      if let image = model.favicon?.image {
        icon.image = image
        icon.contentTintColor = nil
      } else {
        let secure = model.url?.scheme == "https"
        icon.image = NSImage(
          systemSymbolName: secure ? "lock.fill" : "globe",
          accessibilityDescription: secure ? "Secure" : "Page")
        icon.contentTintColor = .secondaryLabelColor
      }
      star.isHidden = model.url.map(BrowserHistoryStore.isRecordable) != true
      let saved = model.isBookmarked
      star.setLabel(
        saved ? "Remove Bookmark" : "Bookmark This Page", icon: saved ? "star.fill" : "star")
      star.contentTintColor = saved ? .controlAccentColor : .secondaryLabelColor
      requestLayout()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let height = min(30, rect.height)
      capsule.frame = CGRect(x: 0, y: 0, width: rect.width, height: height)
      capsule.layer?.cornerRadius = height / 2
      capsule.layer?.backgroundColor =
        NSColor.labelColor.withAlphaComponent(hasFocus ? 0.11 : 0.07).cgColor
      capsule.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
      capsule.layer?.borderWidth = hasFocus ? 1.5 : 0
      icon.frame = CGRect(x: rtl ? rect.width - 26 : 10, y: height / 2 - 8, width: 16, height: 16)
      let trailing: CGFloat = star.isHidden ? 10 : 34
      star.frame = CGRect(x: rtl ? 4 : rect.width - 30, y: 0, width: 26, height: height)
      let textHeight = ceil(field.intrinsicContentSize.height)
      field.frame = CGRect(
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
      field.accessibilityLabel = "Search or enter address"
      icon.image = UIImage(systemName: "magnifyingglass")
      icon.tintColor = .secondaryLabel
      icon.contentMode = .center
      icon.isAccessibilityElement = false
      display.isUserInteractionEnabled = false
      display.isAccessibilityElement = false
      capsule.backgroundColor = .tertiarySystemFill
      capsule.cornerConfiguration = .capsule()
      clear.configuration?.baseForegroundColor = .secondaryLabel
      clear.pressed = { [weak self] in
        self?.field.value = ""
        self?.editing("")
      }
      cancel.pressed = { [weak self] in self?.resign() }
      for view in [display, reload, clear, cancel, progress] as [UIView] { addSubview(view) }
      controls.bind { [model] in
        model.url
      } update: { [weak self] url in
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
      capsule.frame = CGRect(x: rtl ? extra : 0, y: 0, width: width, height: 44)
      cancel.isHidden = !hasFocus
      cancel.frame = CGRect(x: rtl ? 0 : width + 8, y: 0, width: max(0, extra - 8), height: 44)
      icon.isHidden = !hasFocus
      icon.frame = CGRect(
        x: rtl ? capsule.frame.maxX - 40 : capsule.frame.minX, y: 0, width: 40, height: 44)
      display.isHidden = hasFocus
      field.frame = CGRect(x: capsule.frame.minX + 40, y: 0, width: max(1, width - 80), height: 44)
      field.textColor = hasFocus ? .label : .clear
      field.placeholder = hasFocus ? "Search or enter address" : nil
      display.frame = field.frame
      let trailing = CGRect(
        x: rtl ? capsule.frame.minX : capsule.frame.maxX - 40, y: 0, width: 40, height: 44)
      reload.frame = trailing
      reload.isHidden = hasFocus
      clear.frame = trailing
      clear.isHidden = !hasFocus || field.value.isEmpty
      progress.frame = CGRect(
        x: capsule.frame.minX + 20, y: 41.5, width: max(0, width - 40), height: 2.5)
      positionSuggestions()
    }
  #endif
}

extension BrowserOmniboxField {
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
      let label = NSTextField(wrappingLabelWithString: text)
      let width: CGFloat = 240
      let size = CGSize(width: width, height: label.contentSizeThatFits(width: width).height)
      let controller = NSViewController()
      controller.view = NSView(
        frame: CGRect(x: 0, y: 0, width: width + 28, height: size.height + 28))
      label.frame = CGRect(origin: CGPoint(x: 14, y: 14), size: size)
      controller.view.addSubview(label)
      let panel = NSPopover()
      panel.contentViewController = controller
      panel.behavior = .transient
      error = panel
      panel.show(relativeTo: field.bounds, of: field, preferredEdge: .maxY)
    #else
      let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "OK", style: .default))
      BrowserSheets.presenter(of: self)?.present(alert, animated: true)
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

/// The suggestion panel lives in the tab's overlay space so rows below the toolbar receive clicks.
final class BrowserOmniboxSuggestionList: NativeLayoutView {
  private let content = NativeStack(insets: ContentInsets(4))
  private lazy var scroll = NativeScrollPane(content: content)
  private var entries: [BrowserOmniboxSuggestion] = []
  private var rows: [BrowserButton] = []
  var choose: ((BrowserOmniboxSuggestion) -> Void)?
  private(set) var selected = 0
  #if os(macOS)
    private let material = NSVisualEffectView()
    private let rowHeight: CGFloat = 26
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
    private let rowHeight: CGFloat = 44
  #endif

  init() {
    super.init(frame: .zero)
    identify("browser.omnibox.suggestions")
    #if os(macOS)
      wantsLayer = true
      material.blendingMode = .withinWindow
      material.material = .popover
      material.wantsLayer = true
      material.layer?.cornerRadius = 10
      material.layer?.masksToBounds = true
      layer?.shadowOpacity = 0.22
      layer?.shadowRadius = 8
      layer?.shadowOffset = CGSize(width: 0, height: -4)
    #else
      material.layer.cornerRadius = 10
      material.clipsToBounds = true
      layer.shadowOpacity = 0.22
      layer.shadowRadius = 8
      layer.shadowOffset = CGSize(width: 0, height: 4)
    #endif
    addSubview(material)
    addSubview(scroll)
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  var highlighted: BrowserOmniboxSuggestion? {
    guard selected > 0, entries.indices.contains(selected) else { return nil }
    return entries[selected]
  }

  func move(_ delta: Int) {
    selected = min(max(0, selected + delta), max(0, entries.count - 1))
    highlight()
    guard rows.indices.contains(selected) else { return }
    let row = rows[selected]
    #if os(macOS)
      row.scrollToVisible(row.bounds)
    #else
      scroll.scrollView.scrollRectToVisible(row.frame, animated: false)
    #endif
  }

  func show(_ suggestions: [BrowserOmniboxSuggestion]) {
    entries = suggestions
    selected = 0
    isHidden = suggestions.isEmpty
    let resize = rows.count != suggestions.count
    if resize { content.reset() }
    while rows.count > suggestions.count { rows.removeLast() }
    for (index, entry) in suggestions.enumerated() {
      if index == rows.count {
        let button = BrowserButton(
          "", identifier: "browser.omnibox.suggestion.\(index)", style: .plain)
        rows.append(button)
      }
      let row = rows[index]
      if resize { content.append(row, fixed: rowHeight) }
      configure(row, entry: entry)
      row.pressed = { [weak self] in self?.choose?(entry) }
    }
    highlight()
    #if os(macOS)
      scroll.scrollView.contentView.scroll(to: .zero)
    #else
      scroll.scrollView.contentOffset = .zero
    #endif
    requestLayout()
  }

  private func configure(_ button: BrowserButton, entry: BrowserOmniboxSuggestion) {
    let image = Self.icon(entry.kind)
    let title = entry.title
    let subtitle = entry.subtitle
    #if os(macOS)
      button.refusesFirstResponder = true
      button.wantsLayer = true
      button.layer?.cornerRadius = 6
      button.alignment = .natural
      button.imagePosition = .imageLeading
      button.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
      button.lineBreakMode = .byTruncatingTail
      let text = NSMutableAttributedString(
        string: "  \(title)", attributes: [.foregroundColor: NSColor.labelColor])
      text.append(
        NSAttributedString(
          string: "   \(subtitle)",
          attributes: [
            .foregroundColor: NSColor.secondaryLabelColor,
            .font: NSFont.preferredFont(forTextStyle: .caption1),
          ]))
      button.attributedTitle = text
      button.setAccessibilityLabel("\(title), \(subtitle)")
    #else
      button.contentHorizontalAlignment = .leading
      button.configuration?.image = UIImage(systemName: image)
      button.configuration?.imagePadding = 8
      button.configuration?.title = title
      button.configuration?.subtitle = subtitle
      button.configuration?.titleLineBreakMode = .byTruncatingTail
      button.configuration?.subtitleLineBreakMode = .byTruncatingTail
      button.configuration?.baseForegroundColor = .label
      button.accessibilityLabel = "\(title), \(subtitle)"
    #endif
  }

  private func highlight() {
    for (index, button) in rows.enumerated() {
      let active = index == selected
      #if os(macOS)
        button.layer?.backgroundColor =
          active ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
        button.setAccessibilityValue(active)
      #else
        button.configuration?.background.backgroundColor =
          active ? tintColor.withAlphaComponent(0.18) : .clear
        if active {
          button.accessibilityTraits.insert(.selected)
        } else {
          button.accessibilityTraits.remove(.selected)
        }
      #endif
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 420, height: CGFloat(rows.count) * rowHeight + 8)
  }

  override func arrange(in rect: CGRect) {
    material.place(in: rect)
    scroll.place(in: rect)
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
  private let field = BrowserTextField("Find in page", identifier: "browser.find.field")
  private let count = BrowserLabel.browserLabel("", secondary: true)
  private let previous = BrowserButton("Previous", icon: "chevron.up", style: .plain)
  private let nextMatch = BrowserButton("Next", icon: "chevron.down", style: .plain)
  private let match = BrowserButton("Match Case", icon: "textformat", style: .plain)
  private let done = BrowserButton("Done", identifier: "browser.find.done", style: .plain)
  private let observation = NativeObservation()
  private var focusRequest: Int?
  private var selectAllRequest: Int?
  private var query: String
  private var caseSensitive: Bool
  var commandsActive: Bool {
    didSet {
      if commandsActive != oldValue { update() }
    }
  }

  init(model: BrowserTabModel, commandsActive: Bool = true) {
    self.model = model
    self.commandsActive = commandsActive
    query = model.find.query
    caseSensitive = model.find.caseSensitive
    super.init(frame: .zero)
    identify("browser.find")
    count.identify("browser.find.count")
    count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    #if os(macOS)
      match.setButtonType(.pushOnPushOff)
    #else
      field.autocorrectionType = .no
      field.autocapitalizationType = .none
      field.returnKeyType = .search
    #endif
    for child in [field, count, previous, nextMatch, match, done] as [BrowserPlatformView] {
      addSubview(child)
    }
    field.edit = { model.find.query = $0 }
    field.submit = { Task { await model.findNext() } }
    field.focusChanged = { model.find.isFieldFocused = $0 }
    field.cancel = { [weak self] in if self?.commandsActive == true { model.hideFindBar() } }
    previous.pressed = { Task { await model.findNext(forward: false) } }
    nextMatch.pressed = field.submit
    match.pressed = { model.find.caseSensitive.toggle() }
    done.pressed = { model.hideFindBar() }
    attachmentDidChange = { [weak self] mounted in
      if mounted { self?.update() } else { model.find.isFieldFocused = false }
    }
    observation.observe { [weak self] in self?.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func update() {
    let find = model.find
    let needsSearch = query != find.query || caseSensitive != find.caseSensitive
    query = find.query
    caseSensitive = find.caseSensitive
    isHidden = !find.isVisible
    guard find.isVisible else {
      if find.isFieldFocused {
        #if os(macOS)
          if field.currentEditor() != nil { window?.makeFirstResponder(nil) }
        #else
          field.resignFirstResponder()
        #endif
        find.isFieldFocused = false
      }
      return
    }
    field.value = query
    if needsSearch { Task { [model] in await model.findNext() } }
    count.browserText = Self.matchText(query: query, result: find.result)
    #if os(macOS)
      done.keyEquivalent = commandsActive ? "\u{1b}" : ""
      match.state = caseSensitive ? .on : .off
      match.contentTintColor = caseSensitive ? .controlAccentColor : .labelColor
    #else
      match.isSelected = caseSensitive
      match.configuration?.baseForegroundColor = caseSensitive ? .tintColor : .label
    #endif
    requestLayout()
    updateFocus(find)
  }

  private func updateFocus(_ find: BrowserFindModel) {
    let needsFocus = focusRequest != find.focusRequest
    let select = find.selectAllRequest > 0 && selectAllRequest != find.selectAllRequest
    guard commandsActive, let window else { return }
    focusRequest = find.focusRequest
    selectAllRequest = find.selectAllRequest
    #if os(macOS)
      if needsFocus { window.makeFirstResponder(field) }
      if select { field.selectText(nil) }
    #else
      if needsFocus && !window.isHidden { field.becomeFirstResponder() }
      if select { field.selectAll(nil) }
    #endif
  }

  static func matchText(query: String, result: BrowserFindResult?) -> String {
    guard !query.isEmpty, let result else { return "" }
    guard result.matchFound else { return "No matches" }
    if let count = result.matchCount { return "\(result.activeMatch ?? 1) of \(count)" }
    return "Found"
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    #if os(macOS)
      let cap: CGFloat = 28
    #else
      let cap: CGFloat = 44
    #endif
    let slot = min(cap, floor(rect.width / 8))
    let doneWidth = min(rect.width / 5, max(slot, ceil(done.intrinsicContentSize.width)))
    let counter = min(ceil(count.intrinsicContentSize.width), max(0, rect.width * 0.2))
    let input = max(1, min(280, rect.width - 3 * slot - counter - doneWidth - 40))
    let views: [BrowserPlatformView] = [field, count, previous, nextMatch, match, done]
    let widths = [input, counter, slot, slot, slot, doneWidth]
    var offset: CGFloat = 10
    for (view, width) in zip(views, widths) {
      if view === done { offset = rect.width - doneWidth - 10 }
      let height = view === count ? count.intrinsicContentSize.height : cap
      view.frame = CGRect(
        x: rtl ? rect.width - width - offset : offset,
        y: floor(rect.midY - height / 2), width: width, height: height)
      offset += width + 4
    }
  }
}
