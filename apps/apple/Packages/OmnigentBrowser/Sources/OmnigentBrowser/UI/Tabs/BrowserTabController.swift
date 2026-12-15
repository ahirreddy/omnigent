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
