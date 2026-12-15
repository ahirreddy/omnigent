import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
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
