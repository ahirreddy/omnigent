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
    private let history: [BrowserNavigationButton]
    private let design: BrowserDesignToolButtons
    private let extensions: BrowserExtensionButtons
    private let mute = NativeButton.plain("", symbol: "speaker.wave.2.fill", id: "browser.mute")
    private let zoom = NativeButton.plain("", id: "browser.zoom")
    private let downloads: BrowserDownloadsButton
    private let profiles: BrowserProfileMenu
    private let pageMenu: BrowserPageMenu
    private let observation = NativeObservation()
    init(
      model: BrowserTabModel, environment: BrowserEnvironment,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      history = [.back, .forward, .reload].map { BrowserNavigationButton(model: model, action: $0) }
      omnibox = BrowserOmniboxField(model: model, environment: environment)
      design = BrowserDesignToolButtons(tools: model.designTools)
      extensions = BrowserExtensionButtons(model: model, environment: environment)
      downloads = BrowserDownloadsButton(
        presenter: environment.presenter, profileIdentifier: model.browserProfile.identifier)
      profiles = BrowserProfileMenu(model: model, environment: environment, sheet: sheet)
      pageMenu = BrowserPageMenu(model: model, environment: environment, sheet: sheet)
      super.init(frame: .zero)
      zoom.setToolTip("Reset zoom")
      zoom.font = .monospacedDigit(size: 11)
      zoom.onPress = model.resetZoom
      mute.onPress = model.toggleMute
      addSubviews(
        (history as [NSView])
          + [omnibox, design, extensions, mute, zoom, downloads, profiles, pageMenu])
      observation.observe { [weak self] in
        guard let self else { return }
        design.isHidden = !model.offersDesignTools
        mute.isHidden = !model.isAudible && !model.isMuted
        mute.update(
          title: model.isMuted ? "Unmute Tab" : "Mute Tab",
          symbol: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        let factor = model.zoomFactor
        zoom.isHidden = !factor.isFinite || abs(factor - 1) <= 0.001
        if !zoom.isHidden {
          zoom.setTitle(factor.formatted(.percent.precision(.fractionLength(0))))
        }
        requestLayout()
      }
    }
    override func arrange(in rect: CGRect) {
      let width = max(0, rect.width - 16)
      let button = min(28, max(14, floor(width / 16)))
      let profile = min(profiles.intrinsicContentSize.width, max(22, width * 0.15))
      var trailing: [(NSView, CGFloat)] = []
      if !design.isHidden { trailing.append((design, button * 2)) }
      if !extensions.isHidden {
        trailing.append((extensions, extensions.intrinsicContentSize.width))
      }
      if !mute.isHidden { trailing.append((mute, button)) }
      if !zoom.isHidden { trailing.append((zoom, max(36, ceil(zoom.intrinsicContentSize.width)))) }
      trailing += [(downloads, button), (profiles, profile), (pageMenu, button)]
      var left: CGFloat = 8
      let rtl = isLayoutRightToLeft
      func position(_ view: NSView, _ span: CGFloat) {
        view.place(x: rtl ? rect.width - left - span : left, y: 5, width: span, height: 30)
        left += span
      }
      for view in history { position(view, button) }
      position(omnibox, max(0, width - button * 3 - trailing.reduce(0) { $0 + $1.1 }))
      for (item, span) in trailing { position(item, span) }
      omnibox.positionSuggestions()
    }
  }
#else
  final class BrowserTouchTopBar: NativeLayoutView {
    let omnibox: BrowserOmniboxField
    private let session = NativeButton.plain(
      "Sessions", symbol: "chevron.backward", id: "browser.sessions")
    private let overview: UIView?
    private let history: [BrowserNavigationButton]
    private let design: BrowserDesignToolButtons
    private let share: BrowserShareButton
    private let profiles: BrowserProfileMenu
    private let menu: BrowserPageMenu
    private let model: BrowserTabModel
    private var editing = false
    init(
      model: BrowserTabModel, environment: BrowserEnvironment,
      showSessions: (@MainActor () -> Void)? = nil, tabsButton: UIView? = nil,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      self.model = model
      history = [.back, .forward].map { BrowserNavigationButton(model: model, action: $0) }
      omnibox = BrowserOmniboxField(model: model, environment: environment)
      overview = tabsButton
      design = BrowserDesignToolButtons(tools: model.designTools)
      share = BrowserShareButton(model: model)
      profiles = BrowserProfileMenu(model: model, environment: environment, sheet: sheet)
      menu = BrowserPageMenu(model: model, environment: environment, sheet: sheet)
      super.init(frame: .zero)
      identify("browser.addressBar")
      session.onPress = showSessions
      session.setTint(.primaryLabel)
      addSubviews((history as [UIView]) + [omnibox, design, share, profiles, menu, session])
      if let overview { addSubview(overview) }
      for item in [session, overview].compactMap(\.self) {
        item.backgroundColor = .tertiarySystemFill
        item.cornerConfiguration = .capsule()
      }
      omnibox.editingChanged = { [weak self] active in
        guard let self else { return }
        editing = active
        requestLayout()
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) {
          self.layoutIfNeeded()
        }
      }
    }
    override func arrange(in rect: CGRect) {
      let compact = isCompactWidth
      let appControls = compact && session.onPress != nil && overview != nil && !editing
      let tablet = !compact && !editing
      session.isHidden = !appControls
      overview?.isHidden = !appControls
      for item in (history as [UIView]) + [share, profiles, menu] { item.isHidden = !tablet }
      design.isHidden = !tablet || !model.offersDesignTools
      var offset: CGFloat = compact ? 12 : 16
      let inset = offset
      let gap: CGFloat = compact ? 8 : 4
      let rtl = isLayoutRightToLeft
      func item(_ control: UIView, width: CGFloat = 44) {
        control.place(
          x: rtl ? rect.width - offset - width : offset, y: 6, width: width, height: 44)
        offset += width + gap
      }
      if appControls { item(session) }
      if tablet { for button in history { item(button) } }
      let profileWidth = min(100, profiles.intrinsicContentSize.width)
      let remaining =
        (appControls ? 44 + gap : 0)
        + (tablet ? 88 + profileWidth + 3 * gap + (design.isHidden ? 0 : 88 + gap) : 0)
      item(omnibox, width: max(0, rect.width - offset - inset - remaining))
      if appControls, let overview { item(overview) }
      if tablet {
        if !design.isHidden { item(design, width: 88) }
        item(share)
        item(profiles, width: profileWidth)
        item(menu)
      }
      omnibox.positionSuggestions()
    }
  }

  final class BrowserTouchBottomBar: NativeLayoutView {
    private let glass: UIVisualEffectView
    private let row = NativeStack(
      .horizontal, insets: ContentInsets(horizontal: 6, vertical: 0), alignment: .fill)
    init(
      model: BrowserTabModel, environment: BrowserEnvironment,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      let effect = UIGlassEffect(style: .regular)
      effect.isInteractive = true
      glass = UIVisualEffectView(effect: effect)
      let bookmarks = NativeButton.plain("Bookmarks", symbol: "book", id: "browser.bookmarks") {
        sheet(.bookmarks)
      }
      bookmarks.setTint(.primaryLabel)
      super.init(frame: .zero)
      identify("browser.bottomBar")
      glass.cornerConfiguration = .capsule()
      for control in [
        BrowserNavigationButton(model: model, action: .back),
        BrowserNavigationButton(model: model, action: .forward),
        BrowserShareButton(model: model), bookmarks,
        BrowserPageMenu(model: model, environment: environment, sheet: sheet),
      ] as [NativeView] { row.append(control, share: 1) }
      glass.contentView.addSubview(row)
      addSubview(glass)
    }
    override func arrange(in rect: CGRect) {
      glass.place(in: rect)
      row.place(in: glass.contentView.bounds)
    }
  }

  final class BrowserShareButton: NativeLayoutView {
    private let action = NativeButton.plain(
      "Share", symbol: "square.and.arrow.up", id: "browser.share")
    private let observation = NativeObservation()
    init(model: BrowserTabModel) {
      super.init(frame: .zero)
      action.setTint(.primaryLabel)
      addSubview(action)
      observation.bind {
        model.url
      } update: { [weak self] url in
        self?.action.isEnabled = url.map(BrowserHistoryStore.isRecordable) == true
      }
      action.onPress = { [weak self] in
        guard let self, let url = model.url, BrowserHistoryStore.isRecordable(url) else { return }
        let source = BrowserShareSource(url: url, title: model.title, preview: model.displayTitle)
        let sheet = UIActivityViewController(activityItems: [source], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = action
        sheet.popoverPresentationController?.sourceRect = action.bounds
        (containingController ?? window?.rootViewController)?.present(sheet, animated: true)
      }
    }
  }

  private final class BrowserShareSource: NSObject, UIActivityItemSource {
    let url: URL
    let title: String
    let preview: String
    init(url: URL, title: String, preview: String) {
      (self.url, self.title, self.preview) = (url, title, preview)
    }
    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any {
      url
    }
    func activityViewController(
      _ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?
    ) -> Any? { url }
    func activityViewController(
      _ controller: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?
    ) -> String { title }
    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController)
      -> LPLinkMetadata?
    {
      let metadata = LPLinkMetadata()
      metadata.originalURL = url
      metadata.url = url
      metadata.title = preview
      return metadata
    }
  }

  extension BrowserAddressDisplay {
    /// The compact address shared by local and remote tabs while the field isn't being edited.
    @MainActor public func buttonConfiguration(collapsed: Bool = false) -> UIButton.Configuration {
      var config = UIButton.Configuration.plain()
      config.title = isEmpty ? "Search or enter website" : domain
      config.baseForegroundColor = isEmpty ? .secondaryLabel : .label
      config.contentInsets = .zero
      config.titleLineBreakMode = .byTruncatingMiddle
      config.titleTextAttributesTransformer = .init {
        var result = $0
        result.font = .preferredFont(forTextStyle: collapsed ? .footnote : .headline)
        return result
      }
      config.imagePadding = 4
      if isEmpty {
        config.image = UIImage(systemName: "magnifyingglass")
      } else if isSecure {
        config.image = UIImage(
          systemName: "lock.fill",
          withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
        )?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
      }
      return config
    }
  }

  /// A slim loading indicator along the bottom of the address field.
  public final class BrowserLoadingProgress: UIProgressView {
    /// The identifier distinguishes the local and remote toolbars.
    public init(identifier: String) {
      super.init(frame: .zero)
      configureAccessibility(id: identifier, label: "Loading")
      trackTintColor = .clear
      isUserInteractionEnabled = false
      isHidden = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    /// Shows at least a sliver, even before the engine has estimated progress.
    public func update(loading: Bool, progress: Double) {
      let fraction = progress.isFinite ? min(1, max(0, progress)) : 0
      setProgress(
        loading ? Float(max(0.05, fraction)) : 0,
        animated: loading && !isHidden && !UIAccessibility.isReduceMotionEnabled)
      isHidden = !loading
      accessibilityValue = fraction.formatted(.percent.precision(.fractionLength(0)))
    }
  }
#endif

final class BrowserNavigationButton: NativeLayoutView {
  enum Action: String {
    case back
    case forward
    case reload
    case stop
    var meta: (label: String, symbol: String) {
      switch self {
      case .back: (String(localized: "Back"), "chevron.backward")
      case .forward: (String(localized: "Forward"), "chevron.forward")
      case .reload: (String(localized: "Reload"), "arrow.clockwise")
      case .stop: (String(localized: "Stop"), "xmark")
      }
    }
    func isEnabled(in model: BrowserTabModel) -> Bool {
      switch self {
      case .back: model.canGoBack
      case .forward: model.canGoForward
      case .reload: model.tab != nil
      case .stop: true
      }
    }
  }
  private let button: NativeButton
  private let observation = NativeObservation()
  private struct State: Equatable {
    let displayed: Action
    let enabled: Bool
  }
  init(model: BrowserTabModel, action: Action) {
    let info = action.meta
    button = .plain(info.label, symbol: info.symbol, id: "browser.\(action.rawValue)")
    super.init(frame: .zero)
    addSubview(button)
    button.setTint(.primaryLabel)
    observation.bind {
      let displayed: Action = action == .reload && model.isLoading ? .stop : action
      return State(displayed: displayed, enabled: displayed.isEnabled(in: model))
    } update: { [weak self] state in
      self?.apply(state, model: model)
    }
  }
  private func apply(_ state: State, model: BrowserTabModel) {
    let action = state.displayed
    let info = action.meta
    button.update(title: info.label, symbol: info.symbol)
    button.identify("browser.\(action.rawValue)")
    button.isEnabled = state.enabled
    button.setToolTip(
      action == .reload
        ? String(localized: "Reload (⇧⌘R reloads without the cache)") : info.label)
    button.setSymbolTextStyle(action == .back || action == .forward ? .title3 : .body)
    button.onPress = {
      guard action.isEnabled(in: model) else { return }
      switch action {
      case .back: model.goBack()
      case .forward: model.goForward()
      case .reload: model.reload()
      case .stop: model.stopLoading()
      }
    }
  }
}

final class BrowserBookmarksBar: NativeLayoutView {
  private let row = NativeStack(
    .horizontal, spacing: 2, insets: ContentInsets(horizontal: 8, vertical: 0))
  private lazy var scroll = NativeScrollPane(content: row, axis: .horizontal)
  private let observation = NativeObservation()
  private let open: (URL, Bool) -> Void
  private let store: BrowserBookmarkStore
  private let report: (BrowserError) -> Void
  init(
    store: BrowserBookmarkStore, open: @escaping (URL, Bool) -> Void,
    report: @escaping (BrowserError) -> Void
  ) {
    (self.open, self.store, self.report) = (open, store, report)
    super.init(frame: .zero)
    identify("browser.bookmarksBar")
    scroll.hideHorizontalIndicator()
    addSubview(scroll)
    observation.bind {
      store.bar.children ?? []
    } update: { [weak self] in
      self?.render($0)
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? row.intrinsicContentSize.width,
      height: browserValue(mac: 26, touch: 44))
  }
  private func render(_ items: [BrowserBookmark]) {
    row.reset()
    for item in items {
      if let children = item.children {
        let folder = NativeMenuButton()
        folder.show(item.title, symbol: "folder")
        folder.items = { [weak self] in self?.menuItems(children) ?? [] }
        folder.styleBookmarkFolder()
        row.append(folder, fixed: min(180, ceil(folder.intrinsicContentSize.width) + 8))
      } else if let url = item.url {
        let button = link(item, url: url)
        row.append(button, fixed: min(168, ceil(button.intrinsicContentSize.width) + 8))
      }
    }
  }
  private func link(_ item: BrowserBookmark, url: URL) -> NativeButton {
    let button = NativeButton.plain(item.title) { [open] in open(url, false) }
    button.attachContextMenu { [open, store, report] in
      [
        NativeMenuItem(title: "Open in New Tab") { open(url, true) },
        NativeMenuItem(title: "Delete", isDestructive: true) {
          do throws(BrowserError) { try store.remove(id: item.id) } catch { report(error) }
        },
      ]
    }
    button.setHelp(url.absoluteString)
    button.styleBookmarkLink()
    return button
  }
  private func menuItems(_ items: [BrowserBookmark]) -> [NativeMenuItem] {
    items.compactMap { item in
      if let children = item.children {
        return NativeMenuItem(title: item.title, children: menuItems(children))
      }
      return item.url.map { url in NativeMenuItem(title: item.title) { [open] in open(url, false) }
      }
    }
  }
}

final class BrowserPageMenu: NativeLayoutView {
  private let model: BrowserTabModel
  private let environment: BrowserEnvironment
  private let sheet: (BrowserTabSheet) -> Void
  private let popup = NativeMenuButton()
  init(
    model: BrowserTabModel, environment: BrowserEnvironment,
    sheet: @escaping (BrowserTabSheet) -> Void
  ) {
    (self.model, self.environment, self.sheet) = (model, environment, sheet)
    super.init(frame: .zero)
    popup.show("More", symbol: "ellipsis.circle", iconOnly: true)
    popup.identify("browser.tabMenu")
    popup.setTouchPrimaryTint()
    popup.items = { [weak self] in self?.menuItems() ?? [] }
    addSubview(popup)
  }
  private func menuItems() -> [NativeMenuItem] {
    let isMac = browserValue(mac: true, touch: false)
    let (settings, controller) = (environment.settings, model.controller)
    func entry(_ title: String, _ perform: @escaping @MainActor () -> Void) -> NativeMenuItem {
      NativeMenuItem(title: title, perform: perform)
    }
    func open(_ title: String, _ target: BrowserTabSheet) -> NativeMenuItem {
      NativeMenuItem(title: title) { [sheet] in sheet(target) }
    }
    var library = [open("History", .history), open("Bookmarks", .bookmarks)]
    if environment.onOpenTab != nil { library.append(open("Import Tabs…", .importTabs)) }
    library += [
      entry(model.isBookmarked ? "Remove Bookmark" : "Bookmark This Page", model.toggleBookmark),
      NativeMenuItem(title: "Show Bookmarks Bar", isSelected: settings.showsBookmarksBar) {
        settings.showsBookmarksBar.toggle()
      },
    ]
    let pageActions = [
      entry("Find…", model.findSeedingSelection),
      NativeMenuItem(
        title: "Zoom",
        children: [
          entry("Zoom In", model.zoomIn), entry("Zoom Out", model.zoomOut),
          entry("Actual Size", model.resetZoom),
        ]),
      entry(model.isMuted ? "Unmute Tab" : "Mute Tab", model.toggleMute),
      entry("Reload Ignoring Cache", model.reloadIgnoringCache),
    ]
    var tools = [entry("Print…", model.printPage), entry("View Source", model.viewSource)]
    if isMac { tools.append(entry("Developer Tools", model.showDevTools)) }
    var prefs = [
      open("Downloads", .downloads), open("Site Permissions…", .siteSettings),
      open("Clear Browsing Data…", .clearData), open("Profiles…", .profiles),
    ]
    if controller.offeredEngines.count > 1 {
      prefs.append(
        NativeMenuItem(
          title: "Browser Engine",
          children: controller.offeredEngines.map { kind in
            NativeMenuItem(title: kind.displayName, isSelected: controller.activeEngine == kind) {
              controller.switchEngine(to: kind)
            }
          }))
    }
    var groups = [library]
    if !isMac && model.offersDesignTools {
      groups.append(
        BrowserDesignTool.allCases.map { tool in
          NativeMenuItem(
            title: tool.title, symbol: tool.systemImage,
            identifier: "browser.menu.design.\(tool.rawValue)",
            isSelected: model.designTools.tool == tool
          ) { [model] in model.designTools.toggle(tool) }
        })
    }
    groups += [pageActions, tools, prefs]
    if !isMac {
      groups.append([
        NativeMenuItem(title: "Close Tab", identifier: "browser.closeTab") { [environment, model] in
          environment.pageClosed(model)
        }
      ])
    }
    return NativeMenuItem.grouped(groups)
  }
}

final class BrowserAgentStrip: NativeLayoutView {
  private let icon = NativeIcon()
  private let message = NativeLabel.browser(secondary: true, style: .callout)
  private let take = NativeButton.bordered("Take Over", id: "browser.agent.takeOver")
  private let handBack = NativeButton.bordered("Hand Back to Agent", id: "browser.agent.handBack")
  private let stop = NativeButton.bordered("Stop", id: "browser.agent.stop")
  private let row = NativeStack(
    .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 4))
  private let observation = NativeObservation()
  init(model: BrowserTabModel) {
    super.init(frame: .zero)
    identify("browser.agent.control")
    stop.setHelp("Take over and stop the agent's turn; the tab stays open")
    for button in [take, handBack, stop] { button.applyCompactChrome() }
    applyTouchBackground(.surface)
    row.append(icon, fixed: 18)
    row.append(message, share: 1)
    for button in [take, handBack, stop] { row.append(button) }
    addSubview(row)
    take.onPress = { model.performAgentControl(.takeOver) }
    stop.onPress = { model.performAgentControl(.stop) }
    handBack.onPress = { model.performAgentControl(.handBack) }
    observation.bind {
      model.agentControl
    } update: { [weak self] in
      self?.show($0)
    }
  }
  private func show(_ control: BrowserAgentControl?) {
    isHidden = control == nil
    invalidateMeasurement()
    guard let control else { return }
    icon.show(
      symbol: control == .user ? "person.fill" : "cursorarrow.rays",
      tintColor: control == .active ? .controlAccent : .secondaryLabel)
    message.value =
      control == .user
      ? "You're in control · the agent is waiting" : "Agent is controlling this tab"
    for button in [take, stop] { button.isHidden = control == .user }
    handBack.isHidden = control != .user
    row.requestLayout()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 420, height: isHidden ? 0 : browserValue(mac: 32, touch: 52))
  }
}

final class BrowserAgentActivityBorder: BrowserTintAwareView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .ignoreAll
    applyBorder()
    onAppearanceChange { [weak self] in self?.applyBorder() }
    onTintChange = { [weak self] in self?.applyBorder() }
  }
  private func applyBorder() {
    setSurface(border: .controlAccent, borderWidth: 2, continuous: false)
  }
}
