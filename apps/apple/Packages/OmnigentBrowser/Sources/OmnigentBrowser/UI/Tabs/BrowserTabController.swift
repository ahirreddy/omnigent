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
  private let keyboardShortcuts: Bool
  private let showSessions: (@MainActor () -> Void)?
  private let tabsButton: BrowserPlatformView?

  /// Only the active split pane should respond to commands and focus requests.
  public var commandsActive = true {
    didSet {
      guard oldValue != commandsActive, isViewLoaded else { return }
      (view as? BrowserTabSurface)?.setCommandsActive(commandsActive)
    }
  }

  /// Disable local shortcuts when the host provides the Browser menu. On phones a session
  /// action and tab overview button let the address row replace the app navigation bar.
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

  /// Creates the tab controls once, independent of engine replacement.
  public override func loadView() {
    let surface = BrowserTabSurface(
      model: model, environment: environment, showSessions: showSessions, tabsButton: tabsButton,
      sheet: { [weak self] in self?.presentSheet($0) },
      open: { [weak self] in self?.open($0, newTab: $1) })
    surface.setCommandsActive(commandsActive)
    #if os(macOS)
      if keyboardShortcuts {
        surface.shortcut = { [weak self] in self?.dispatch(key: $0, modifiers: $1) ?? false }
      }
    #endif
    view = surface
  }

  private func dispatch(key: String, modifiers: BrowserModifiers) -> Bool {
    guard keyboardShortcuts, commandsActive,
      let command = BrowserKeyCommand.shortcuts.first(where: {
        $0.key == key && $0.modifiers == modifiers
      })
    else { return false }
    command.perform(self)
    return true
  }

  #if os(iOS)
    /// The phone toolbar contains both app controls in compact width.
    public var hidesNavigationBar: Bool {
      traitCollection.horizontalSizeClass == .compact && showSessions != nil && tabsButton != nil
    }

    /// The responder chain exposes the selected tab's commands on a hardware keyboard.
    public override var keyCommands: [UIKeyCommand] {
      guard commandsActive, keyboardShortcuts else { return super.keyCommands ?? [] }
      return BrowserKeyCommand.shortcuts.map { command in
        let shortcut = UIKeyCommand(
          input: command.key, modifierFlags: command.modifiers,
          action: #selector(performShortcut))
        shortcut.title = command.title
        return shortcut
      }
    }

    @objc private func performShortcut(_ sender: UIKeyCommand) {
      if let key = sender.input { _ = dispatch(key: key, modifiers: sender.modifierFlags) }
    }
  #endif

  private func open(_ url: URL, newTab: Bool) {
    if newTab {
      environment.openTab(url: url, profileID: model.profileID, opener: model)
    } else {
      model.load(url)
    }
  }

  /// Opens a sheet for this tab's profile in its own window.
  public func presentSheet(_ sheet: BrowserTabSheet) {
    let content: BrowserPlatformView
    let size: CGSize
    switch sheet {
    case .importTabs:
      content = BrowserTabImportView(environment: environment, opener: model)
      size = CGSize(width: 510, height: 440)
    case .history:
      let history = BrowserHistoryController(
        store: environment.history(for: model.profileID), open: open
      ) { [weak self] in self?.presentSheet(.clearData)
      }
      BrowserSheets.present(history, from: view, size: CGSize(width: 620, height: 510))
      return
    case .bookmarks:
      content = BrowserBookmarksManagerView(
        store: environment.bookmarks(for: model.profileID), open: open)
      size = CGSize(width: 560, height: 470)
    case .clearData:
      content = BrowserClearDataView(environment: environment, profileID: model.profileID)
      size = CGSize(width: 480, height: 420)
    case .profiles:
      content = BrowserProfileManagerView(environment: environment)
      size = CGSize(width: 510, height: 460)
    case .siteSettings:
      content = BrowserSiteSettingsView(
        store: environment.presenter.permissionStore, profile: model.browserProfile)
      size = CGSize(width: 510, height: 430)
    case .downloads:
      content = BrowserDownloadsSheet(
        presenter: environment.presenter, profile: model.browserProfile)
      size = CGSize(width: 420, height: 360)
    }
    BrowserSheets.present(content, from: view, width: size.width, height: size.height)
  }
}

/// Sheets a browser tab shows.
public enum BrowserTabSheet: String, Identifiable, Sendable {
  case history, bookmarks, importTabs, clearData, profiles, siteSettings, downloads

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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) { downloads.place(in: placeSheet(in: rect)) }
}

/// The omnibox's suggestions float over all rows below the toolbar.
final class BrowserTabSurface: NativeLayoutView {
  #if os(macOS)
    var shortcut: ((String, BrowserModifiers) -> Bool)?
    private let toolbar: BrowserTabToolbar
    private let progress = NSProgressIndicator()
    private let loading = NativeObservation()
  #else
    private let toolbar: BrowserTouchTopBar
    private let bottom: BrowserTouchBottomBar
  #endif
  private let bookmarks: BrowserBookmarksBar
  private let divider = BrowserPlatformView()
  private let agent: BrowserAgentStrip
  private let find: BrowserFindBar
  private let page: BrowserPageArea
  private let engine = NativeObservation()
  private let chrome = NativeObservation()

  init(
    model: BrowserTabModel, environment: BrowserEnvironment,
    showSessions: (@MainActor () -> Void)?, tabsButton: BrowserPlatformView?,
    sheet: @escaping (BrowserTabSheet) -> Void, open: @escaping (URL, Bool) -> Void
  ) {
    #if os(macOS)
      toolbar = BrowserTabToolbar(model: model, environment: environment, sheet: sheet)
    #else
      toolbar = BrowserTouchTopBar(
        model: model, environment: environment,
        showSessions: showSessions, tabsButton: tabsButton, sheet: sheet)
      bottom = BrowserTouchBottomBar(model: model, environment: environment, sheet: sheet)
    #endif
    let store = environment.bookmarks(for: model.profileID)
    bookmarks = BrowserBookmarksBar(store: store, open: open, report: { model.lastError = $0 })
    agent = BrowserAgentStrip(model: model)
    find = BrowserFindBar(model: model)
    page = BrowserPageArea(model: model)
    super.init(frame: .zero)
    identify("browser.tab")
    configure(model)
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configure(_ model: BrowserTabModel) {
    for child in [toolbar, bookmarks, divider, agent, find, page] as [BrowserPlatformView] {
      addSubview(child)
    }
    #if os(macOS)
      divider.wantsLayer = true
      divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
      progress.style = .bar
      progress.isIndeterminate = false
      progress.maxValue = 1
      progress.browserID("browser.progress")
      addSubview(progress)
      loading.observe { [weak self] in
        guard let self else { return }
        progress.isHidden = !model.isLoading
        progress.doubleValue = model.isLoading ? max(0.05, model.estimatedProgress) : 0
      }
    #else
      divider.backgroundColor = .separator
      backgroundColor = .systemBackground
      addSubview(bottom)
      let traits = [UITraitHorizontalSizeClass.self]
      registerForTraitChanges(traits) { (surface: Self, _: UITraitCollection) in
        surface.requestLayout()
        surface.toolbar.requestLayout()
      }
    #endif
    toolbar.omnibox.installSuggestions(in: self)
  }

  func setCommandsActive(_ active: Bool) {
    toolbar.omnibox.commandsActive = active
    find.commandsActive = active
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if let shortcut, let key = event.charactersIgnoringModifiers?.lowercased() {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if key == "+" && modifiers == [.command, .shift] { return shortcut("+", .command) }
        if shortcut(key, modifiers) { return true }
      }
      return super.performKeyEquivalent(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
    }
  #endif

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let body = rect
      let findHeight: CGFloat = 38
    #else
      var body = rect.inset(by: safeAreaInsets)
      let keyboard = keyboardLayoutGuide.layoutFrame
      if keyboard.height > 0 {
        body.size.height = max(0, min(body.height, keyboard.minY - body.minY))
      }
      bottom.isHidden = traitCollection.horizontalSizeClass != .compact
      if !bottom.isHidden {
        let width = min(370, max(0, body.width - 24))
        bottom.place(
          in: CGRect(x: body.midX - width / 2, y: body.maxY - 54, width: width, height: 50))
        body.size.height = max(0, body.height - 60)
      }
      let findHeight: CGFloat = 54
    #endif
    var offset = body.minY
    func row(_ child: BrowserPlatformView, _ height: CGFloat) {
      child.place(in: CGRect(x: body.minX, y: offset, width: body.width, height: height))
      offset += height
    }
    #if os(macOS)
      row(toolbar, 40)
      row(progress, 2)
    #else
      row(toolbar, 56)
    #endif
    if !bookmarks.isHidden {
      row(bookmarks, bookmarks.contentSizeThatFits(width: body.width).height)
    }
    row(divider, 1)
    row(agent, agent.contentSizeThatFits(width: body.width).height)
    if !find.isHidden { row(find, findHeight) }
    row(page, max(0, body.maxY - offset))
    toolbar.omnibox.positionSuggestions()
  }
}

/// Only the error banner changes when a command fails. The engine and overlays stay mounted.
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
    for view in [page, design, border] as [BrowserPlatformView] { addSubview(view) }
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    page.place(in: rect)
    design.place(in: rect)
    border.place(in: rect)
    if let banner {
      let size = banner.contentSizeThatFits(width: max(0, rect.width - 32))
      banner.place(
        in: CGRect(
          x: floor(rect.midX - size.width / 2), y: max(0, rect.maxY - 16 - size.height),
          width: size.width, height: size.height))
    }
  }
}

#if os(macOS)
  typealias BrowserModifiers = NSEvent.ModifierFlags
#else
  typealias BrowserModifiers = UIKeyModifierFlags
#endif

/// The same command table backs the menu bar and the tab-local shortcuts.
struct BrowserKeyCommand {
  let title: String
  let key: String
  let modifiers: BrowserModifiers
  let perform: (BrowserTabController) -> Void

  init(
    _ title: String, _ key: String, _ modifiers: BrowserModifiers = .command,
    perform: @escaping (BrowserTabController) -> Void
  ) {
    self.title = title
    self.key = key
    self.modifiers = modifiers
    self.perform = perform
  }

  #if os(macOS)
    static let alternate: BrowserModifiers = [.command, .option]
  #else
    static let alternate: BrowserModifiers = [.command, .alternate]
  #endif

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
    Self("View Source", "u", alternate) { $0.model.viewSource() },
    Self("Developer Tools", "i", alternate) { $0.model.showDevTools() },
  ]
  static let shortcuts: [Self] =
    navigation + find + zoom + library + page + [
      Self("Zoom In", "=") { $0.model.zoomIn() },
      Self("Reset Text Size", "0", .control) { $0.model.resetZoom() },
    ]
}

#if os(macOS)
  nonisolated final class BrowserMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    @MainActor init(
      title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
      action: @escaping @MainActor () -> Void
    ) {
      run = action
      super.init(title: title, action: #selector(invoke), keyEquivalent: key)
      keyEquivalentModifierMask = modifiers
      target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor @objc private func invoke() { if isEnabled { run() } }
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

    /// AppKit can route a shortcut before opening the menu in the newly selected tab.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let prepare = prepareForShortcut
      let active = MainActor.assumeIsolated { prepare() }
      return active && super.performKeyEquivalent(with: event)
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
      add(model?.isMuted == true ? "Unmute Tab" : "Mute Tab") { $0.model.toggleMute() }
      add(BrowserKeyCommand.library)
      add("Show Bookmarks") { $0.presentSheet(.bookmarks) }
      add("Clear Browsing Data…") { $0.presentSheet(.clearData) }
      addItem(.separator())
      add(BrowserKeyCommand.page)
      for item in items where !item.isSeparatorItem { item.isEnabled = current != nil }
    }

    @MainActor private func add(_ commands: [BrowserKeyCommand]) {
      for command in commands {
        let item = BrowserMenuItem(
          title: command.title, key: command.key, modifiers: command.modifiers
        ) { [weak self] in
          if let tab = self?.tab { command.perform(tab) }
        }
        addItem(item)
      }
    }

    @MainActor private func add(_ title: String, action: @escaping (BrowserTabController) -> Void) {
      addItem(
        BrowserMenuItem(title: title) { [weak self] in
          if let tab = self?.tab { action(tab) }
        })
    }

    @MainActor private func addTools(for model: BrowserTabModel) {
      if model.offersDesignTools {
        addItem(.separator())
        for tool in BrowserDesignTool.allCases {
          add(tool.title) { $0.model.designTools.toggle(tool) }
          items.last?.state = model.designTools.tool == tool ? .on : .off
        }
      }
      let entries = model.extensionCommands
      extensionIDs = entries.map(\.id)
      if !entries.isEmpty { addItem(.separator()) }
      for entry in entries {
        let command = entry.command
        let title = command.opensPopup ? "Open" : command.summary
        let label = "\(entry.item.name): \(title.isEmpty ? command.name : title)"
        let shortcut = command.shortcut
        let key = shortcut.flatMap(BrowserExtensionCommandItems.key) ?? ""
        let modifiers = shortcut.map(BrowserExtensionCommandItems.modifiers) ?? []
        addItem(
          BrowserMenuItem(title: label, key: key, modifiers: modifiers) { [weak self] in
            self?.tab?.model.runExtensionCommand(command, of: entry.item)
          })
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
      if let named = namedKeys[shortcut.key] { return named }
      return shortcut.key.count == 1 ? shortcut.key : nil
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
#endif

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

  #if os(macOS)
    /// Engine choice and any unavailability reason.
    public static func engine(preferences: BrowserPreferences, provider: any BrowserEngineProvider)
      -> NativeSettingsContent
    {
      NativeSettingsContent(
        reuseID: "settings.browserEngine", makeView: { MacBrowserEngineControl() },
        update: { view, context in view.apply(preferences, provider: provider, in: context) },
        height: { view, width in view.height(at: width) })
    }

    /// Search, bookmarks, agent access and profile management.
    public static func browsing(environment: BrowserEnvironment) -> NativeSettingsContent {
      NativeSettingsContent(
        reuseID: MacBrowsingForm.engineID, makeView: { MacBrowsingForm() },
        update: { view, context in view.configure(environment, context: context) },
        height: { view, width in view.height(at: width) })
    }

    /// Download folder and confirmation switch.
    public static func downloads(settings: BrowserDownloadSettings) -> NativeSettingsContent {
      NativeSettingsContent(
        reuseID: "browser.downloads.ask", makeView: { DownloadSettingsControls(inForm: true) },
        update: { view, context in view.show(settings, in: context) },
        height: { view, width in view.height(at: width) })
    }
  #endif
}
