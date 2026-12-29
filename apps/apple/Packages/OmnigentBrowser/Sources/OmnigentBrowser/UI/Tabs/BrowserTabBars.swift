internal import OmnigentPlatform
#if os(macOS)
  internal import AppKit
#else
  internal import LinkPresentation
  public import UIKit
#endif
#if os(macOS)
  final class BrowserTabToolbar: NativeLayoutView {
    let omnibox: BrowserOmniboxField
    private let history: [BrowserNavigationButton], design: BrowserDesignToolButtons, extensions: BrowserExtensionButtons, downloads: BrowserDownloadsButton, profiles: BrowserProfileMenu, pageMenu: BrowserPageMenu
    private let mute = NativeButton.plain("", symbol: "speaker.wave.2.fill", id: "browser.mute"), zoom = NativeButton.plain("", id: "browser.zoom"), observation = NativeObservation()
    init(model: BrowserTabModel, environment: BrowserEnvironment, sheet: @escaping (BrowserTabSheet) -> Void) {
        (history, omnibox, design, extensions, downloads, profiles, pageMenu) = (
        [.back, .forward, .reload].map { BrowserNavigationButton(model: model, action: $0) }, BrowserOmniboxField(model: model, environment: environment),
        BrowserDesignToolButtons(tools: model.designTools), BrowserExtensionButtons(model: model, environment: environment),
        BrowserDownloadsButton(presenter: environment.presenter, profileIdentifier: model.browserProfile.identifier),
        BrowserProfileMenu(model: model, environment: environment, sheet: sheet), BrowserPageMenu(model: model, environment: environment, sheet: sheet))
      super.init(frame: .zero)
      zoom.setToolTip("Reset zoom")
      zoom.font = .monospacedDigit(size: 11)
      zoom.onPress = { model.resetZoom() }
      mute.onPress = { model.toggleMute() }
      addSubviews((history as [NSView]) + [omnibox, design, extensions, mute, zoom, downloads, profiles, pageMenu])
      observation.observe { [weak self] in
        guard let self else { return }
        (design.isHidden, mute.isHidden) = (!model.offersDesignTools, !model.isAudible && !model.isMuted)
        mute.update(title: model.isMuted ? "Unmute Tab" : "Mute Tab", symbol: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        zoom.isHidden = !model.zoomFactor.isFinite || abs(model.zoomFactor - 1) <= 0.001
        if !zoom.isHidden { zoom.setTitle(model.zoomFactor.formatted(.percent.precision(.fractionLength(0)))) }
        requestLayout()
      }
    }
    override func arrange(in rect: CGRect) {
      let width = max(0, rect.width - 16)
      let (button, profile) = (min(28, max(14, floor(width / 16))), min(profiles.intrinsicContentSize.width, max(22, width * 0.15)))
      let trailing: [(NSView, CGFloat)] = [(design, button * 2), (extensions, extensions.intrinsicContentSize.width), (mute, button), (zoom, max(36, ceil(zoom.intrinsicContentSize.width)))].filter { !$0.0.isHidden } + [(downloads, button), (profiles, profile), (pageMenu, button)]
      var left: CGFloat = 8
      func position(_ view: NSView, _ span: CGFloat) {
        view.place(x: leadingX(in: rect, offset: left, width: span), y: 5, width: span, height: 30)
        left += span
      }
      history.forEach { position($0, button) }
      position(omnibox, max(0, width - button * 3 - trailing.reduce(0) { $0 + $1.1 }))
      trailing.forEach(position)
      omnibox.positionSuggestions()
    }
  }
#else
  final class BrowserTouchTopBar: NativeLayoutView {
    let omnibox: BrowserOmniboxField
    private let session = NativeButton.plain("Sessions", symbol: "chevron.backward", id: "browser.sessions"), overview: UIView?, history: [BrowserNavigationButton], design: BrowserDesignToolButtons, share: BrowserShareButton, profiles: BrowserProfileMenu, menu: BrowserPageMenu, model: BrowserTabModel
    private var editing = false
    init(model: BrowserTabModel, environment: BrowserEnvironment, showSessions: (@MainActor () -> Void)? = nil, tabsButton: UIView? = nil, sheet: @escaping (BrowserTabSheet) -> Void) {
      (self.model, history, omnibox, overview, design, share, profiles, menu) = (
        model, [.back, .forward].map { BrowserNavigationButton(model: model, action: $0) },
        BrowserOmniboxField(model: model, environment: environment), tabsButton, BrowserDesignToolButtons(tools: model.designTools),
        BrowserShareButton(model: model), BrowserProfileMenu(model: model, environment: environment, sheet: sheet), BrowserPageMenu(model: model, environment: environment, sheet: sheet))
      super.init(frame: .zero)
      identify("browser.addressBar")
      session.onPress = showSessions
      session.setTint(.primaryLabel)
      addSubviews((history as [UIView]) + [omnibox, design, share, profiles, menu, session] + [overview].compactMap(\.self))
      [session, overview].compactMap(\.self).forEach { ($0.backgroundColor, $0.cornerConfiguration) = (.tertiarySystemFill, .capsule()) }
      omnibox.editingChanged = { [weak self] active in
        guard let self else { return }
        editing = active
        requestLayout()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) { self.layoutIfNeeded() }
      }
    }
    override func arrange(in rect: CGRect) {
      let compact = isCompactWidth
      let (appControls, tablet) = (compact && session.onPress != nil && overview != nil && !editing, !compact && !editing)
      overview?.isHidden = !appControls
      (session.isHidden, design.isHidden) = (!appControls, !tablet || !model.offersDesignTools)
      ((history as [UIView]) + [share, profiles, menu]).forEach { $0.isHidden = !tablet }
      var offset: CGFloat = compact ? 12 : 16
      let (inset, gap): (CGFloat, CGFloat) = (offset, compact ? 8 : 4)
      func placeItem(_ control: UIView, width: CGFloat = 44) {
        control.place(x: leadingX(in: rect, offset: offset, width: width), y: 6, width: width, height: 44)
        offset += width + gap
      }
      if appControls { placeItem(session) }
      if tablet { history.forEach { placeItem($0) } }
      let profileWidth = min(100, profiles.intrinsicContentSize.width)
      let remaining = (appControls ? 44 + gap : 0) + (tablet ? 88 + profileWidth + 3 * gap + (design.isHidden ? 0 : 88 + gap) : 0)
      placeItem(omnibox, width: max(0, rect.width - offset - inset - remaining))
      if appControls, let overview { placeItem(overview) }
      if tablet {
        if !design.isHidden { placeItem(design, width: 88) }
        placeItem(share)
        placeItem(profiles, width: profileWidth)
        placeItem(menu)
      }
      omnibox.positionSuggestions()
    }
  }
  final class BrowserTouchBottomBar: NativeLayoutView {
    private let glass: UIVisualEffectView, row = NativeStack(.horizontal, insets: ContentInsets(horizontal: 6, vertical: 0), alignment: .fill)
    init(model: BrowserTabModel, environment: BrowserEnvironment, sheet: @escaping (BrowserTabSheet) -> Void) {
      let effect = UIGlassEffect(style: .regular)
      effect.isInteractive = true
      glass = UIVisualEffectView(effect: effect)
      let bookmarks = NativeButton.plain("Bookmarks", symbol: "book", id: "browser.bookmarks") { sheet(.bookmarks) }
      bookmarks.setTint(.primaryLabel)
      super.init(frame: .zero)
      identify("browser.bottomBar")
      glass.cornerConfiguration = .capsule()
      glass.contentView.addSubview(row.with([BrowserNavigationButton(model: model, action: .back), BrowserNavigationButton(model: model, action: .forward), BrowserShareButton(model: model), bookmarks, BrowserPageMenu(model: model, environment: environment, sheet: sheet)], share: 1))
      addSubview(glass)
    }
    override func arrange(in rect: CGRect) {
      glass.place(in: rect)
      row.place(in: glass.contentView.bounds)
    }
  }
  final class BrowserShareButton: NativeLayoutView {
    private let action = NativeButton.plain("Share", symbol: "square.and.arrow.up", id: "browser.share"), observation = NativeObservation()
    init(model: BrowserTabModel) {
      super.init(frame: .zero)
      action.setTint(.primaryLabel)
      addSubview(action)
      observation.bind { model.url } update: { [weak self] in self?.action.isEnabled = $0.map(BrowserHistoryStore.isRecordable) == true }
      action.onPress = { [weak self] in
        guard let self, let url = model.url, BrowserHistoryStore.isRecordable(url),
          var presenter = containingController ?? window?.rootViewController
        else { return }
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
          presenter = presented
        }
        guard presenter.presentedViewController == nil, !presenter.isBeingDismissed,
          !presenter.isBeingPresented
        else { return }
        let sheet = UIActivityViewController(activityItems: [BrowserShareSource(url: url, title: model.title, preview: model.displayTitle)], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
          if action.isDescendant(of: presenter.view) {
            (popover.sourceView, popover.sourceRect) = (action, action.bounds)
          } else {
            (popover.sourceView, popover.sourceRect) = (presenter.view, CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1))
          }
        }
        presenter.present(sheet, animated: true)
      }
    }
  }
  private final class BrowserShareSource: NSObject, UIActivityItemSource {
    let url: URL, title: String, preview: String
    init(url: URL, title: String, preview: String) { (self.url, self.title, self.preview) = (url, title, preview) }
    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }
    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { url }
    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?) -> String { title }
    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
      let metadata = LPLinkMetadata()
      (metadata.originalURL, metadata.url, metadata.title) = (url, url, preview)
      return metadata
    }
  }
  extension BrowserAddressDisplay {
    /// The compact address shared by local and remote tabs while the field isn't being edited.
    @MainActor public func buttonConfiguration(collapsed: Bool = false) -> UIButton.Configuration {
      var config = UIButton.Configuration.plain()
      (config.title, config.baseForegroundColor, config.contentInsets, config.titleLineBreakMode, config.imagePadding) = (isEmpty ? "Search or enter website" : domain, isEmpty ? .secondaryLabel : .label, .zero, .byTruncatingMiddle, 4)
      config.titleTextAttributesTransformer = .init {
        var result = $0
        result.font = .preferredFont(forTextStyle: collapsed ? .footnote : .headline)
        return result
      }
      if isEmpty { config.image = UIImage(systemName: "magnifyingglass") }
      else if isSecure { config.image = UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal) }
      return config
    }
  }
  /// A slim loading indicator along the bottom of the address field.
  public final class BrowserLoadingProgress: UIProgressView {
    /// The identifier distinguishes the local and remote toolbars.
    public init(identifier: String) {
      super.init(frame: .zero)
      configureAccessibility(id: identifier, label: "Loading")
      (trackTintColor, isUserInteractionEnabled, isHidden) = (.clear, false, true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    /// Shows at least a sliver, even before the engine has estimated progress.
    public func update(loading: Bool, progress: Double) {
      let fraction = progress.isFinite ? min(1, max(0, progress)) : 0
      setProgress(loading ? Float(max(0.05, fraction)) : 0, animated: loading && !isHidden && !UIAccessibility.isReduceMotionEnabled)
      (isHidden, accessibilityValue) = (!loading, fraction.formatted(.percent.precision(.fractionLength(0))))
    }
  }
#endif
final class BrowserNavigationButton: NativeLayoutView {
  enum Action: String {
    case back, forward, reload, stop
    var meta: (label: String, symbol: String) {
      switch self {
      case .back: (String(localized: "Back"), "chevron.backward")
      case .forward: (String(localized: "Forward"), "chevron.forward")
      case .reload: (String(localized: "Reload"), "arrow.clockwise")
      case .stop: (String(localized: "Stop"), "xmark")
      }
    }
    func isEnabled(in model: BrowserTabModel) -> Bool { self == .back ? model.canGoBack : self == .forward ? model.canGoForward : self == .reload ? model.tab != nil : true }
    func run(in model: BrowserTabModel) {
      switch self {
      case .back: model.goBack()
      case .forward: model.goForward()
      case .reload: model.reload()
      case .stop: model.stopLoading()
      }
    }
  }
  private let button: NativeButton, observation = NativeObservation()
  init(model: BrowserTabModel, action: Action) {
    button = .plain(action.meta.label, symbol: action.meta.symbol, id: "browser.\(action.rawValue)")
    super.init(frame: .zero)
    addSubview(button)
    button.setTint(.primaryLabel)
    observation.bind {
      let displayed: Action = action == .reload && model.isLoading ? .stop : action
      return "\(displayed.rawValue):\(displayed.isEnabled(in: model))"
    } update: { [weak self] _ in
      let displayed: Action = action == .reload && model.isLoading ? .stop : action
      self?.apply(displayed, enabled: displayed.isEnabled(in: model), model: model)
    }
  }
  private func apply(_ action: Action, enabled: Bool, model: BrowserTabModel) {
    let info = action.meta
    button.update(title: info.label, symbol: info.symbol)
    button.identify("browser.\(action.rawValue)")
    button.isEnabled = enabled
    button.setToolTip(action == .reload ? String(localized: "Reload (⇧⌘R reloads without the cache)") : info.label)
    button.setSymbolTextStyle(action == .back || action == .forward ? .title3 : .body)
    button.onPress = { if action.isEnabled(in: model) { action.run(in: model) } }
  }
}
final class BrowserBookmarksBar: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: 2, insets: ContentInsets(horizontal: 8, vertical: 0)), observation = NativeObservation(), open: (URL, Bool) -> Void, store: BrowserBookmarkStore, report: (BrowserError) -> Void
  private lazy var scroll = NativeScrollPane(content: row, axis: .horizontal)
  init(store: BrowserBookmarkStore, open: @escaping (URL, Bool) -> Void, report: @escaping (BrowserError) -> Void) {
    (self.open, self.store, self.report) = (open, store, report)
    super.init(frame: .zero)
    identify("browser.bookmarksBar")
    #if os(macOS)
      scroll.scrollView.hasHorizontalScroller = false
    #else
      scroll.scrollView.showsHorizontalScrollIndicator = false
    #endif
    addSubview(scroll)
    observation.bind { store.bar.children ?? [] } update: { [weak self] in self?.render($0) }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { CGSize(width: limit.width ?? row.intrinsicContentSize.width, height: browserValue(mac: 26, touch: 44)) }
  private func render(_ items: [BrowserBookmark]) {
    row.reset()
    for item in items {
      if let children = item.children {
        let folder = NativeMenuButton()
        folder.show(item.title, symbol: "folder")
        folder.items = { [weak self] in self?.menuItems(children) ?? [] }
        #if os(macOS)
          (folder.isBordered, folder.font) = (false, .preferredFont(forTextStyle: .callout))
          (folder.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        #else
          folder.configuration?.baseForegroundColor = .label
          folder.configuration?.titleLineBreakMode = .byTruncatingTail
        #endif
        row.append(folder, fixed: min(180, ceil(folder.intrinsicContentSize.width) + 8))
      } else if let url = item.url {
        let button = NativeButton.plain(item.title) { [open] in open(url, false) }
        button.attachContextMenu { [open, store, report] in
          [NativeMenuItem(title: "Open in New Tab") { open(url, true) },
            NativeMenuItem(title: "Delete", isDestructive: true) { do throws(BrowserError) { try store.remove(id: item.id) } catch { report(error) } }]
        }
        button.setHelp(url.absoluteString)
        button.styleBookmarkLink()
        row.append(button, fixed: min(168, ceil(button.intrinsicContentSize.width) + 8))
      }
    }
  }
  private func menuItems(_ items: [BrowserBookmark]) -> [NativeMenuItem] {
    items.compactMap { item in
      if let children = item.children { return NativeMenuItem(title: item.title, children: menuItems(children)) }
      return item.url.map { url in NativeMenuItem(title: item.title) { [open] in open(url, false) } }
    }
  }
}
final class BrowserPageMenu: NativeLayoutView {
  private let model: BrowserTabModel, environment: BrowserEnvironment, sheet: (BrowserTabSheet) -> Void, popup = NativeMenuButton()
  init(model: BrowserTabModel, environment: BrowserEnvironment, sheet: @escaping (BrowserTabSheet) -> Void) {
    (self.model, self.environment, self.sheet) = (model, environment, sheet)
    super.init(frame: .zero)
    popup.show("More", symbol: "ellipsis.circle", iconOnly: true)
    popup.identify("browser.tabMenu")
    #if !os(macOS)
      popup.configuration?.baseForegroundColor = .label
    #endif
    popup.items = { [weak self] in self?.menuItems() ?? [] }
    addSubview(popup)
  }
  private func menuItems() -> [NativeMenuItem] {
    let (isMac, settings, controller) = (browserValue(mac: true, touch: false), environment.settings, model.controller)
    let entry: (String, @escaping @MainActor () -> Void) -> NativeMenuItem = { NativeMenuItem(title: $0, perform: $1) }
    let open: (String, BrowserTabSheet) -> NativeMenuItem = { [sheet] title, target in NativeMenuItem(title: title) { sheet(target) } }
    let library = [open("History", .history), open("Bookmarks", .bookmarks)] + (environment.onOpenTab != nil ? [open("Import Tabs…", .importTabs)] : []) + [entry(model.isBookmarked ? "Remove Bookmark" : "Bookmark This Page", model.toggleBookmark), NativeMenuItem(title: "Show Bookmarks Bar", isSelected: settings.showsBookmarksBar) { settings.showsBookmarksBar.toggle() }]
    let pageActions = [entry("Find…", model.findSeedingSelection), NativeMenuItem(title: "Zoom", children: [entry("Zoom In", model.zoomIn), entry("Zoom Out", model.zoomOut), entry("Actual Size", model.resetZoom)]), entry(model.isMuted ? "Unmute Tab" : "Mute Tab", model.toggleMute), entry("Reload Ignoring Cache", model.reloadIgnoringCache)]
    let tools = [entry("Print…", model.printPage), entry("View Source", model.viewSource)] + (isMac ? [entry("Developer Tools", model.showDevTools)] : [])
    let engineMenu: [NativeMenuItem] = controller.offeredEngines.count > 1 ? [NativeMenuItem(title: "Browser Engine", children: controller.offeredEngines.map { kind in NativeMenuItem(title: kind.displayName, isSelected: controller.activeEngine == kind) { controller.switchEngine(to: kind) } })] : []
    let prefs = [open("Downloads", .downloads), open("Site Permissions…", .siteSettings), open("Clear Browsing Data…", .clearData), open("Profiles…", .profiles)] + engineMenu
    let designGroup: [[NativeMenuItem]] = !isMac && model.offersDesignTools ? [BrowserDesignTool.allCases.map { tool in NativeMenuItem(title: tool.title, symbol: tool.systemImage, identifier: "browser.menu.design.\(tool.rawValue)", isSelected: model.designTools.tool == tool) { [model] in model.designTools.toggle(tool) } }] : []
    let closeGroup: [[NativeMenuItem]] = isMac ? [] : [[NativeMenuItem(title: "Close Tab", identifier: "browser.closeTab") { [environment, model] in environment.pageClosed(model) }]]
    return NativeMenuItem.grouped([library] + designGroup + [pageActions, tools, prefs] + closeGroup)
  }
}
final class BrowserAgentStrip: NativeLayoutView {
  private let icon = NativeIcon(), message = NativeLabel.browser(secondary: true, style: .callout), take = NativeButton.bordered("Take Over", id: "browser.agent.takeOver"), handBack = NativeButton.bordered("Hand Back to Agent", id: "browser.agent.handBack"), stop = NativeButton.bordered("Stop", id: "browser.agent.stop"), row = NativeStack(.horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 4)), observation = NativeObservation()
  init(model: BrowserTabModel) {
    super.init(frame: .zero)
    identify("browser.agent.control")
    stop.setHelp("Take over and stop the agent's turn; the tab stays open")
    let buttons = [take, handBack, stop]
    buttons.forEach { $0.applyCompactChrome() }
    applyTouchBackground(.surface)
    addSubview(row.with(icon, fixed: 18).with(message, share: 1).with(buttons))
    take.onPress = { model.performAgentControl(.takeOver) }
    stop.onPress = { model.performAgentControl(.stop) }
    handBack.onPress = { model.performAgentControl(.handBack) }
    observation.bind { model.agentControl } update: { [weak self] in self?.show($0) }
  }
  private func show(_ control: BrowserAgentControl?) {
    isHidden = control == nil
    invalidateMeasurement()
    guard let control else { return }
    icon.show(symbol: control == .user ? "person.fill" : "cursorarrow.rays", tintColor: control == .active ? .controlAccent : .secondaryLabel)
    (message.value, take.isHidden, stop.isHidden, handBack.isHidden) = (control == .user ? "You're in control · the agent is waiting" : "Agent is controlling this tab", control == .user, control == .user, control != .user)
    row.requestLayout()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { CGSize(width: limit.width ?? 420, height: isHidden ? 0 : browserValue(mac: 32, touch: 52)) }
}
final class BrowserAgentActivityBorder: NativeLayoutView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .ignoreAll
    applyBorder()
    onAppearanceChange { [weak self] in self?.applyBorder() }
  }
  #if !os(macOS)
    override func tintColorDidChange() {
      super.tintColorDidChange()
      applyBorder()
    }
  #endif
  private func applyBorder() { setSurface(border: .controlAccent, borderWidth: 2, continuous: false) }
}
