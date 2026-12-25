internal import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A tab's engine surface, navigation, library and page controls.
public final class BrowserTabController: NativeViewController {
  /// The model retained by the enclosing workspace.
  public let model: BrowserTabModel
  private let environment: BrowserEnvironment
  fileprivate let keyboardShortcuts: Bool
  fileprivate let showSessions: (@MainActor () -> Void)?
  fileprivate let tabsButton: BrowserPlatformView?
  /// Only the active split pane should respond to commands and focus requests.
  public var commandsActive = true {
    didSet {
      guard oldValue != commandsActive, isViewLoaded else { return }
      (view as? BrowserTabSurface)?.setCommandsActive(commandsActive)
    }
  }
  /// Disable local shortcuts when the host provides the Browser menu.
  public init(
    model: BrowserTabModel, environment: BrowserEnvironment, keyboardShortcuts: Bool = true,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: BrowserPlatformView? = nil
  ) {
    self.model = model
    self.environment = environment
    self.keyboardShortcuts = keyboardShortcuts
    self.showSessions = showSessions
    self.tabsButton = tabsButton
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  public override func loadView() {
    let surface = BrowserTabSurface(
      model: model, environment: environment, showSessions: showSessions, tabsButton: tabsButton,
      sheet: { [weak self] in self?.presentSheet($0) },
      open: { [weak self] in self?.open($0, newTab: $1) })
    surface.setCommandsActive(commandsActive)
    installMacShortcuts(on: surface)
    view = surface
  }
  fileprivate func dispatch(key: String, modifiers: BrowserModifiers) -> Bool {
    guard keyboardShortcuts, commandsActive,
      let command = BrowserKeyCommand.shortcuts.first(where: {
        $0.key == key && $0.modifiers == modifiers
      })
    else { return false }
    command.perform(self)
    return true
  }
  private func open(_ url: URL, newTab: Bool) {
    if newTab {
      environment.openTab(url: url, profileID: model.profileID, opener: model)
    } else {
      model.load(url)
    }
  }
  /// Opens a sheet for this tab's profile in its own window.
  public func presentSheet(_ sheet: BrowserTabSheet) {
    let (content, size): (NativeView, CGSize) =
      switch sheet {
      case .importTabs:
        (
          BrowserTabImportView(environment: environment, opener: model),
          CGSize(width: 510, height: 440)
        )
      case .history:
        (
          BrowserHistoryPanel(store: environment.history(for: model.profileID), open: open) {
            [weak self] in self?.presentSheet(.clearData)
          }, CGSize(width: 620, height: 510)
        )
      case .bookmarks:
        (
          BrowserBookmarksManagerView(
            store: environment.bookmarks(for: model.profileID), open: open),
          CGSize(width: 560, height: 470)
        )
      case .clearData:
        (
          BrowserClearDataView(environment: environment, profileID: model.profileID),
          CGSize(width: 480, height: 420)
        )
      case .profiles:
        (BrowserProfileManagerView(environment: environment), CGSize(width: 510, height: 460))
      case .siteSettings:
        (
          BrowserSiteSettingsView(
            store: environment.presenter.permissionStore, profile: model.browserProfile),
          CGSize(width: 510, height: 430)
        )
      case .downloads:
        (
          BrowserDownloadsSheet(presenter: environment.presenter, profile: model.browserProfile),
          CGSize(width: 420, height: 360)
        )
      }
    BrowserSheets.present(content, from: view, width: size.width, height: size.height)
  }
}

/// Sheets a browser tab shows.
public enum BrowserTabSheet: String, Identifiable, Sendable {
  case history
  case bookmarks
  case importTabs
  case clearData
  case profiles
  case siteSettings
  case downloads
  /// Identity.
  public var id: String { rawValue }
}

private final class BrowserDownloadsSheet: BrowserSheetPanel {
  private let downloads: BrowserDownloadsView
  init(presenter: BrowserPromptPresenter, profile: BrowserProfile) {
    downloads = BrowserDownloadsView(
      center: presenter.downloadCenter, settings: presenter.downloadSettings,
      profileIdentifier: profile.identifier)
    super.init(title: "Downloads")
    addSubview(downloads)
  }
  override func arrange(in rect: CGRect) { downloads.place(in: placeSheet(in: rect)) }
}

final class BrowserTabSurface: NativeLayoutView {
  fileprivate let toolbar: NativeView
  private let omnibox: BrowserOmniboxField
  private let bookmarks: BrowserBookmarksBar
  private let divider = NativeRule(.horizontal)
  private let agent: BrowserAgentStrip
  private let find: BrowserFindBar
  private let page: BrowserPageArea
  fileprivate let platform = TabSurfacePlatformState()
  private let engine = NativeObservation()
  private let chrome = NativeObservation()
  init(
    model: BrowserTabModel, environment: BrowserEnvironment,
    showSessions: (@MainActor () -> Void)?, tabsButton: BrowserPlatformView?,
    sheet: @escaping (BrowserTabSheet) -> Void, open: @escaping (URL, Bool) -> Void
  ) {
    let top = Self.makePlatformToolbar(
      model: model, environment: environment, showSessions: showSessions, tabsButton: tabsButton,
      sheet: sheet)
    toolbar = top.view
    omnibox = top.omnibox
    let store = environment.bookmarks(for: model.profileID)
    bookmarks = BrowserBookmarksBar(store: store, open: open, report: { model.lastError = $0 })
    agent = BrowserAgentStrip(model: model)
    find = BrowserFindBar(model: model)
    page = BrowserPageArea(model: model)
    super.init(frame: .zero)
    identify("browser.tab")
    addSubviews([toolbar, bookmarks, divider, agent, find, page])
    installPlatformChrome(model: model, environment: environment, sheet: sheet)
    omnibox.installSuggestions(in: self)
    chrome.observe { [weak self] in
      guard let self else { return }
      bookmarks.isHidden =
        !environment.settings.showsBookmarksBar || (store.bar.children ?? []).isEmpty
      find.isHidden = !model.find.isVisible
      requestLayout()
    }
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted {
        engine.bind {
          environment.preferences.engine
        } update: { _ in
          model.activate()
        }
      } else {
        engine.cancel()
      }
    }
  }
  func setCommandsActive(_ active: Bool) {
    omnibox.commandsActive = active
    find.commandsActive = active
  }
  override func arrange(in rect: CGRect) {
    let body = arrangePlatformChrome(in: keyboardAdjustedBounds(in: rect))
    let findHeight: CGFloat = browserValue(mac: 38, touch: 54)
    var offset = body.minY
    func row(_ child: NativeView, _ height: CGFloat) {
      child.place(x: body.minX, y: offset, width: body.width, height: height)
      offset += height
    }
    row(toolbar, browserValue(mac: 40, touch: 56))
    offset = placePlatformAccessory(in: body, at: offset)
    if !bookmarks.isHidden {
      row(bookmarks, bookmarks.contentSizeThatFits(width: body.width).height)
    }
    row(divider, 1)
    row(agent, agent.contentSizeThatFits(width: body.width).height)
    if !find.isHidden { row(find, findHeight) }
    row(page, max(0, body.maxY - offset))
    omnibox.positionSuggestions()
  }
}

private final class BrowserPageArea: NativeLayoutView {
  private let page: BrowserPageView
  private let design: BrowserDesignOverlay
  private let border = BrowserAgentActivityBorder(frame: .zero)
  private var banner: BrowserBanner?
  private let errors = NativeObservation()
  private let activity = NativeObservation()
  init(model: BrowserTabModel) {
    page = BrowserPageView(controller: model.controller)
    design = BrowserDesignOverlay(model: model)
    super.init(frame: .zero)
    addSubviews([page, design, border])
    activity.bind {
      model.agentControl
    } update: { [weak self] in
      self?.border.isHidden = $0 != .active
    }
    errors.bind {
      model.lastError
    } update: { [weak self] error in
      guard let self else { return }
      banner?.removeFromSuperview()
      banner = error.map { BrowserBanner(error: $0, dismiss: model.dismissError) }
      if let banner { addSubview(banner) }
      requestLayout()
    }
  }
  override func arrange(in rect: CGRect) {
    for view in [page, design, border] as [NativeView] { view.place(in: rect) }
    if let banner {
      let size = banner.contentSizeThatFits(width: max(0, rect.width - 32))
      banner.place(
        x: floor(rect.midX - size.width / 2), y: max(0, rect.maxY - 16 - size.height),
        width: size.width, height: size.height)
    }
  }
}

struct BrowserKeyCommand {
  let title: String
  let key: String
  let modifiers: BrowserModifiers
  let perform: (BrowserTabController) -> Void
  init(
    _ title: String, _ key: String, _ modifiers: BrowserModifiers = .command,
    perform: @escaping (BrowserTabController) -> Void
  ) {
    (self.title, self.key, self.modifiers, self.perform) = (title, key, modifiers, perform)
  }
  static let navigation: [Self] = [
    Self("Open Location", "l") { $0.model.focusOmnibox() },
    Self("Reload Page", "r") { $0.model.reload() },
    Self("Reload Ignoring Cache", "r", [.command, .shift]) { $0.model.reloadIgnoringCache() },
  ]
  static let find: [Self] = [
    Self("Find…", "f") { $0.model.findSeedingSelection() },
    Self("Find Next", "g") { tab in Task { await tab.model.findNext(forward: true) } },
    Self("Find Previous", "g", [.command, .shift]) { tab in
      Task { await tab.model.findNext(forward: false) }
    },
  ]
  static let zoom: [Self] = [
    Self("Zoom In", "+") { $0.model.zoomIn() },
    Self("Zoom Out", "-") { $0.model.zoomOut() },
    Self("Actual Size", "0") { $0.model.resetZoom() },
  ]
  static let library: [Self] = [
    Self("Bookmark This Page", "d") { $0.model.toggleBookmark() },
    Self("Show History", "y") { $0.presentSheet(.history) },
  ]
  static let page: [Self] = [
    Self("Print…", "p") { $0.model.printPage() },
    Self("View Source", "u", .alternate) { $0.model.viewSource() },
    Self("Developer Tools", "i", .alternate) { $0.model.showDevTools() },
  ]
  static let shortcuts: [Self] =
    navigation + find + zoom + library + page + [
      Self("Zoom In", "=") { $0.model.zoomIn() },
      Self("Reset Text Size", "0", .control) { $0.model.resetZoom() },
    ]
}

/// Preferences shared by the app's browser panes.
public enum BrowserSettingsSections {
  static let invalidTemplate: String.LocalizationValue =
    "Use an http(s) URL with one %s for the query. Google is used until then."
  static let agentDetail: String.LocalizationValue =
    "Agents in your own sessions can open and drive tabs here, signed in as you. Sessions shared with others never can, and no other app on this Mac can connect to the browser."
  static let advancedHelp: String.LocalizationValue =
    "Allow history, tabs and page input in sessions using the legacy browser relay."
  /// Describes what the default means for already open browser tabs.
  public static func engineFooter(preferences: BrowserPreferences) -> String {
    String(
      localized: "Default: \(preferences.defaultEngine.displayName). Open browser panes switch too."
    )
  }
}

#if os(macOS)
  typealias BrowserModifiers = NSEvent.ModifierFlags
  extension BrowserModifiers { static let alternate: Self = [.command, .option] }

  extension BrowserTabController {
    fileprivate func installMacShortcuts(on surface: BrowserTabSurface) {
      guard keyboardShortcuts else { return }
      surface.platform.shortcut = { [weak self] in self?.dispatch(key: $0, modifiers: $1) ?? false }
    }
  }

  private final class TabSurfacePlatformState {
    var shortcut: ((String, BrowserModifiers) -> Bool)?
    let progress = BrowserProgressBar(frame: .zero)
    let loading = NativeObservation()
  }

  extension BrowserTabSurface {
    fileprivate static func makePlatformToolbar(
      model: BrowserTabModel, environment: BrowserEnvironment,
      showSessions: (@MainActor () -> Void)?, tabsButton: BrowserPlatformView?,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) -> (view: NativeView, omnibox: BrowserOmniboxField) {
      let bar = BrowserTabToolbar(model: model, environment: environment, sheet: sheet)
      return (bar, bar.omnibox)
    }
    fileprivate func installPlatformChrome(
      model: BrowserTabModel, environment: BrowserEnvironment,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      platform.progress.identify("browser.progress")
      addSubview(platform.progress)
      platform.loading.observe { [weak self] in
        self?.platform.progress.update(
          visible: model.isLoading, value: model.isLoading ? max(0.05, model.estimatedProgress) : 0)
      }
    }
    fileprivate func arrangePlatformChrome(in body: CGRect) -> CGRect { body }
    fileprivate func placePlatformAccessory(in body: CGRect, at offset: CGFloat) -> CGFloat {
      platform.progress.place(x: body.minX, y: offset, width: body.width, height: 2)
      return offset + 2
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if let shortcut = platform.shortcut, let key = event.charactersIgnoringModifiers?.lowercased()
      {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if key == "+" && modifiers == [.command, .shift] { return shortcut("+", .command) }
        if shortcut(key, modifiers) { return true }
      }
      return super.performKeyEquivalent(with: event)
    }
  }

  /// The active browser tab's native menu. Other windows keep their own key equivalents.
  public nonisolated final class BrowserTabMenu: NSMenu, NSMenuDelegate {
    private let activeTab: @MainActor () -> BrowserTabController?
    private let includesFindAndZoom: Bool
    private weak var renderedTab: BrowserTabController?
    private var extensionIDs: [String] = []
    private var prepareForShortcut: @MainActor () -> Bool = { false }
    /// Omit Find and Zoom when the app's Edit and View menus already route them.
    @MainActor public init(
      includesFindAndZoom: Bool = true, activeTab: @escaping @MainActor () -> BrowserTabController?
    ) {
      self.includesFindAndZoom = includesFindAndZoom
      self.activeTab = activeTab
      super.init(title: "Browser")
      delegate = self
      autoenablesItems = false
      prepareForShortcut = { [weak self] in
        guard let self, let tab else { return false }
        if tab !== renderedTab || extensionIDs != tab.model.extensionCommands.map(\.id) {
          rebuild()
        }
        return true
      }
      rebuild()
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @MainActor private var tab: BrowserTabController? {
      guard let current = activeTab(), current.commandsActive else { return nil }
      return current
    }
    /// Refreshes checkmarks, the mute label and the current profile's extension commands.
    @MainActor public func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let prepare = prepareForShortcut
      return MainActor.assumeIsolated { prepare() } && super.performKeyEquivalent(with: event)
    }
    @MainActor private func rebuild() {
      let current = tab
      renderedTab = current
      let model = current?.model
      removeAllItems()
      add(BrowserKeyCommand.navigation)
      if includesFindAndZoom {
        addItem(.separator())
        add(BrowserKeyCommand.find)
        addItem(.separator())
        add(BrowserKeyCommand.zoom)
      }
      if let model { addTools(for: model) }
      addItem(.separator())
      addEntry(model?.isMuted == true ? "Unmute Tab" : "Mute Tab") { $0.model.toggleMute() }
      add(BrowserKeyCommand.library)
      addEntry("Show Bookmarks") { $0.presentSheet(.bookmarks) }
      addEntry("Clear Browsing Data…") { $0.presentSheet(.clearData) }
      addItem(.separator())
      add(BrowserKeyCommand.page)
      for item in items where !item.isSeparatorItem { item.isEnabled = current != nil }
    }
    @MainActor private func addEntry(
      _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [],
      selected: Bool = false, action: @escaping (BrowserTabController) -> Void
    ) {
      let item = NSMenuItem.action(title: title, keyEquivalent: key) { [weak self] in
        if let tab = self?.tab { action(tab) }
      }
      item.keyEquivalentModifierMask = modifiers
      item.state = selected ? .on : .off
      addItem(item)
    }
    @MainActor private func add(_ commands: [BrowserKeyCommand]) {
      for cmd in commands {
        addEntry(cmd.title, key: cmd.key, modifiers: cmd.modifiers, action: cmd.perform)
      }
    }
    @MainActor private func addTools(for model: BrowserTabModel) {
      if model.offersDesignTools {
        addItem(.separator())
        for tool in BrowserDesignTool.allCases {
          addEntry(tool.title, selected: model.designTools.tool == tool) {
            $0.model.designTools.toggle(tool)
          }
        }
      }
      let entries = model.extensionCommands
      extensionIDs = entries.map(\.id)
      if !entries.isEmpty { addItem(.separator()) }
      for entry in entries {
        let command = entry.command
        let title = command.opensPopup ? "Open" : command.summary
        let shortcut = command.shortcut
        addEntry(
          "\(entry.item.name): \(title.isEmpty ? command.name : title)",
          key: shortcut.flatMap(BrowserExtensionCommandItems.key) ?? "",
          modifiers: shortcut.map(BrowserExtensionCommandItems.modifiers) ?? []
        ) { $0.model.runExtensionCommand(command, of: entry.item) }
      }
    }
  }

  enum BrowserExtensionCommandItems {
    static let namedKeys: [String: String] = [
      "up": "\u{f700}", "down": "\u{f701}", "left": "\u{f702}", "right": "\u{f703}",
      "home": "\u{f729}", "end": "\u{f72b}", "pageup": "\u{f72c}", "pagedown": "\u{f72d}",
      "delete": "\u{f728}", "space": " ", "comma": ",", "period": ".",
    ]
    static func key(_ shortcut: BrowserExtensionShortcut) -> String? {
      namedKeys[shortcut.key] ?? (shortcut.key.count == 1 ? shortcut.key : nil)
    }
    static func modifiers(_ shortcut: BrowserExtensionShortcut) -> NSEvent.ModifierFlags {
      var modifiers: NSEvent.ModifierFlags = []
      if shortcut.command { modifiers.insert(.command) }
      if shortcut.control { modifiers.insert(.control) }
      if shortcut.option { modifiers.insert(.option) }
      if shortcut.shift { modifiers.insert(.shift) }
      return modifiers
    }
  }

  extension BrowserSettingsSections {
    /// Engine choice and any unavailability reason.
    public static func engine(preferences: BrowserPreferences, provider: any BrowserEngineProvider)
      -> NativeSettingsContent
    {
      NativeSettingsContent(
        reuseID: "settings.browserEngine", makeView: { MacBrowserEngineControl() },
        update: { $0.apply(preferences, provider: provider, in: $1) }, height: { $0.height(at: $1) }
      )
    }
    /// Search, bookmarks, agent access and profile management.
    public static func browsing(environment: BrowserEnvironment) -> NativeSettingsContent {
      NativeSettingsContent(
        reuseID: MacBrowsingForm.engineID, makeView: { MacBrowsingForm() },
        update: { $0.configure(environment, context: $1) }, height: { $0.height(at: $1) })
    }
    /// Download folder and confirmation switch.
    public static func downloads(settings: BrowserDownloadSettings) -> NativeSettingsContent {
      NativeSettingsContent(
        reuseID: "browser.downloads.ask", makeView: { DownloadSettingsControls(inForm: true) },
        update: { $0.show(settings, in: $1) }, height: { $0.height(at: $1) })
    }
  }
#else
  typealias BrowserModifiers = UIKeyModifierFlags
  extension BrowserModifiers { static let alternate: Self = [.command, .alternate] }

  extension BrowserTabController {
    fileprivate func installMacShortcuts(on surface: BrowserTabSurface) {}
    /// The phone toolbar contains both app controls in compact width.
    public var hidesNavigationBar: Bool {
      traitCollection.horizontalSizeClass == .compact && showSessions != nil && tabsButton != nil
    }
    public override var keyCommands: [UIKeyCommand] {
      guard commandsActive, keyboardShortcuts else { return super.keyCommands ?? [] }
      return BrowserKeyCommand.shortcuts.map { command in
        let shortcut = UIKeyCommand(
          input: command.key, modifierFlags: command.modifiers, action: #selector(performShortcut))
        shortcut.title = command.title
        return shortcut
      }
    }
    @objc private func performShortcut(_ sender: UIKeyCommand) {
      if let key = sender.input { _ = dispatch(key: key, modifiers: sender.modifierFlags) }
    }
  }

  private final class TabSurfacePlatformState { var bottom: BrowserTouchBottomBar? }

  extension BrowserTabSurface {
    fileprivate static func makePlatformToolbar(
      model: BrowserTabModel, environment: BrowserEnvironment,
      showSessions: (@MainActor () -> Void)?, tabsButton: BrowserPlatformView?,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) -> (view: NativeView, omnibox: BrowserOmniboxField) {
      let bar = BrowserTouchTopBar(
        model: model, environment: environment, showSessions: showSessions, tabsButton: tabsButton,
        sheet: sheet)
      return (bar, bar.omnibox)
    }
    fileprivate func installPlatformChrome(
      model: BrowserTabModel, environment: BrowserEnvironment,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      applyTouchBackground(.system)
      let bar = BrowserTouchBottomBar(model: model, environment: environment, sheet: sheet)
      platform.bottom = bar
      addSubview(bar)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) {
        (target: BrowserTabSurface, _: UITraitCollection) in
        target.requestLayout()
        target.toolbar.requestLayout()
      }
    }
    fileprivate func arrangePlatformChrome(in rect: CGRect) -> CGRect {
      var body = rect
      guard let bottom = platform.bottom else { return body }
      bottom.isHidden = !isCompactWidth
      if !bottom.isHidden {
        let width = min(370, max(0, body.width - 24))
        bottom.place(x: body.midX - width / 2, y: body.maxY - 54, width: width, height: 50)
        body.size.height = max(0, body.height - 60)
      }
      return body
    }
    fileprivate func placePlatformAccessory(in body: CGRect, at offset: CGFloat) -> CGFloat {
      offset
    }
  }
#endif
