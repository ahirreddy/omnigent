import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The terminals a session's agent declares, as the new-tab page offers them.
nonisolated public enum NewTabTerminals: Hashable, Sendable {
  /// Not known yet: Terminal starts the default shell.
  case unknown
  /// The declared names; empty when the agent declares none.
  case declared([String])
}

/// Why a streamed browser cannot be opened immediately.
nonisolated public enum RemoteBrowserLaunchIssue: Hashable, Sendable {
  case unconfirmed, serverDisabled, sandboxUnavailable, offline, missingConnector

  var menuTitle: String {
    switch self {
    case .unconfirmed: "Remote Browser (check availability)"
    case .serverDisabled: "Remote Browser (unavailable on this server)"
    case .sandboxUnavailable: "Remote Chrome (requires a running sandbox)"
    case .offline: "Remote Browser (reconnect)"
    case .missingConnector: "Remote Browser (unavailable in this build)"
    }
  }

  /// The explanation shown on the New Tab page.
  public var detail: String {
    switch self {
    case .unconfirmed: "Check this server and open a live browser on the session’s host."
    case .serverDisabled: "Enable remote browser streaming on the server, then try again."
    case .sandboxUnavailable: "Open one of your own running sandbox sessions to use Remote Chrome."
    case .offline: "Reconnect to this server to open a live browser."
    case .missingConnector: "This build cannot stream a remote browser."
    }
  }
}

/// What the new-tab page offers. Everything opens in the page's session.
nonisolated public struct NewTabPageState: Hashable, Sendable {
  /// The session the page's tabs open in.
  public var sessionTitle: String?
  /// Whether this build can open a browser tab.
  public var canOpenBrowser: Bool
  /// The terminals the session's agent declares.
  public var terminals: NewTabTerminals
  /// The remote browser profiles on the agent's machine; empty offers the default profile.
  public var remoteBrowserProfiles: [String]
  /// The host shares its session Chrome instead of creating a tab in a profile.
  public var usesRemoteChrome: Bool
  /// The reason the remote entry offers recovery or instructions.
  public var remoteBrowserIssue: RemoteBrowserLaunchIssue?
  /// The server explicitly declined remote browser support.
  public var remoteBrowserUnavailable: Bool {
    get { remoteBrowserIssue == .serverDisabled }
    set { remoteBrowserIssue = newValue ? .serverDisabled : nil }
  }

  /// Creates the state.
  /// - Parameters:
  ///   - sessionTitle: The page's session.
  ///   - canOpenBrowser: Browser tabs are available.
  ///   - terminals: The session's declared terminals.
  ///   - remoteBrowserProfiles: Remote browser profiles.
  ///   - usesRemoteChrome: Offer the session's Chrome stream.
  ///   - remoteBrowserUnavailable: The server does not offer streamed browsing.
  ///   - remoteBrowserIssue: The availability or recovery message for the streamed browser.
  public init(
    sessionTitle: String? = nil, canOpenBrowser: Bool = false,
    terminals: NewTabTerminals = .unknown, remoteBrowserProfiles: [String] = [],
    usesRemoteChrome: Bool = false,
    remoteBrowserUnavailable: Bool = false, remoteBrowserIssue: RemoteBrowserLaunchIssue? = nil
  ) {
    self.sessionTitle = sessionTitle
    self.canOpenBrowser = canOpenBrowser
    self.terminals = terminals
    self.remoteBrowserProfiles = remoteBrowserProfiles
    self.usesRemoteChrome = usesRemoteChrome
    self.remoteBrowserIssue =
      remoteBrowserIssue ?? (remoteBrowserUnavailable ? .serverDisabled : nil)
  }
}

/// What the new-tab page does. Each action replaces the new tab with what it opens in the
/// page's session.
public struct NewTabPageActions {
  /// Opens the current session’s linked pull request list.
  public var openPullRequests: (@MainActor () -> Void)?
  /// Start a side chat of the session; `nil` hides it.
  public var newSideChat: (@MainActor () -> Void)?
  /// Open a new terminal: a declared terminal name, or `nil` while the declared names are not
  /// known, for the host to pick (``PreferredTerminal``) once it reads them.
  public var newTerminal: (@MainActor (String?) -> Void)?
  /// Open a browser tab.
  public var openBrowser: (@MainActor () -> Void)?
  /// Open a remote browser tab in a profile; `nil` hides it.
  public var openRemoteBrowser: (@MainActor (String) -> Void)?
  /// Checks availability and launches, or reconnects an offline window.
  public var recoverRemoteBrowser: (@MainActor () -> Void)?

  /// Creates the actions.
  /// - Parameters:
  ///   - newSideChat: Side chat; `nil` hides it.
  ///   - newTerminal: New terminal; `nil` hides Terminal.
  ///   - openBrowser: Browser; `nil` hides it.
  ///   - openRemoteBrowser: Remote browser; `nil` hides it.
  public init(
    newSideChat: (@MainActor () -> Void)? = nil,
    newTerminal: (@MainActor (String?) -> Void)? = nil,
    openBrowser: (@MainActor () -> Void)? = nil,
    openRemoteBrowser: (@MainActor (String) -> Void)? = nil
  ) {
    self.newSideChat = newSideChat
    self.newTerminal = newTerminal
    self.openBrowser = openBrowser
    self.openRemoteBrowser = openRemoteBrowser
  }

  /// Browser, when this build can open one.
  func browser(in state: NewTabPageState) -> (@MainActor () -> Void)? {
    state.canOpenBrowser ? openBrowser : nil
  }

  /// Whether anything opens in the session.
  func offersLaunchers(in state: NewTabPageState) -> Bool {
    openPullRequests != nil || newSideChat != nil || newTerminal != nil || browser(in: state) != nil
      || openRemoteBrowser != nil || state.remoteBrowserIssue != nil
  }
}

extension NewTabPageState {
  /// The primary launch always uses the default profile when the host offers it.
  public var remoteBrowserProfile: String {
    remoteBrowserProfiles.contains("default") ? "default" : remoteBrowserProfiles.first ?? "default"
  }

  var otherRemoteBrowserProfiles: [String] {
    remoteBrowserProfiles.filter { $0 != remoteBrowserProfile }
  }
}

/// What a session opens in a new tab, as both the New Tab page and the + button's menu offer it.
public struct NewTabOptions {
  /// What the session offers.
  public var state: NewTabPageState
  /// What opens each of them in a new tab.
  public var actions: NewTabPageActions

  /// Creates the options.
  /// - Parameters:
  ///   - state: What the session offers.
  ///   - actions: What opens it.
  public init(state: NewTabPageState, actions: NewTabPageActions) {
    self.state = state
    self.actions = actions
  }
}

/// The new-tab page (Command-T): a side chat, terminal, browser or remote browser in the
/// session.
public struct NewTabPage {
  private let state: NewTabPageState
  private let actions: NewTabPageActions
  /// Creates the page.
  /// - Parameters:
  ///   - state: The session and what is available.
  ///   - actions: What it opens.
  public init(state: NewTabPageState, actions: NewTabPageActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the launcher grid for the current session.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = NewTabSurface()
    update(page, in: context)
    return page
  }

  /// Updates available destinations and the preferred terminal.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? NewTabSurface)?.show(NewTabOptions(state: state, actions: actions), in: context)
  }
}

private final class NewTabSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let launchers = NativeSlot()
  private let observation = NativeObservation()
  private var selection: StoredPreference<String>?
  private var store: UserDefaults?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("newtab-page")
    addSubview(canvas)
    addSubview(launchers)
  }

  func show(_ options: NewTabOptions, in context: NativeViewContext) {
    canvas.configure(.canvas, in: context)
    if store !== context.settingsDefaults {
      store = context.settingsDefaults
      selection = StoredPreference(
        PreferredTerminal.key, default: "", store: context.settingsDefaults)
    }
    guard let selection else { return }
    observation.bind {
      selection.value
    } update: { [weak self] name in
      let page = NativeNewTabPage(
        title: options.state.sessionTitle,
        launchers: options.launchers(preferred: name.isEmpty ? nil : name),
        actions: options.actions, compact: context.layoutWidth == .compact,
        chooseTerminal: { selection.value = $0 })
      self?.launchers.mount(page, in: context)
    }
  }
}

// MARK: - NewTabLauncher

/// A launcher and its optional secondary menu, in the same order on the page and in the tab menu.
enum NewTabLauncher: Equatable, Identifiable {
  case sideChat
  case terminal(NewTabTerminals, selected: String?)
  case pullRequests
  case browser
  case remote(profile: String, others: [String], chrome: Bool = false)
  case recovery(RemoteBrowserLaunchIssue, enabled: Bool)

  var id: String {
    switch self {
    case .sideChat: "side-chat"
    case .terminal: "terminal"
    case .pullRequests: "pull-requests"
    case .browser: "browser"
    case .remote, .recovery: "remote-browser"
    }
  }

  var title: String {
    switch self {
    case .sideChat: "Side Chat"
    case .terminal: "Terminal"
    case .pullRequests: "Pull Requests"
    case .browser: "Browser"
    case .remote(_, _, true): "Remote Chrome"
    case .remote, .recovery: "Remote Browser"
    }
  }

  var symbol: String {
    switch self {
    case .sideChat: TabKind.sideChat.systemImage
    case .terminal: "terminal"
    case .pullRequests: TabKind.pullRequest.systemImage
    case .browser: "globe"
    case .remote, .recovery: TabKind.remoteBrowser.systemImage
    }
  }

  var detail: String {
    switch self {
    case .sideChat: "Ask about this session without interrupting it"
    case .terminal(.unknown, _): "A shell in this session's sandbox"
    case .terminal(.declared(let names), _) where names.isEmpty:
      "This session's agent declares no terminals"
    case .terminal(.declared(let names), _) where names.count == 1: names[0]
    case .terminal: "A terminal in this session"
    case .pullRequests: "Pull requests linked to this session"
    case .browser: "Open this server's web app"
    case .remote: "Stream live video from this session’s host"
    case .recovery(let issue, _): issue.detail
    }
  }

  var enabled: Bool {
    switch self {
    case .terminal(.declared(let names), _): !names.isEmpty
    case .recovery(_, let enabled): enabled
    default: true
    }
  }

  var choices: [String] {
    switch self {
    case .terminal(.declared(let names), _) where names.count > 1: names
    case .remote(_, let others, _): others
    default: []
    }
  }

  var menuTitle: String {
    switch self {
    case .terminal(.declared(let names), let selected?) where names.count > 1:
      "Terminal (\(selected))"
    case .recovery(let issue, _): issue.menuTitle
    default: title
    }
  }

  func open(using actions: NewTabPageActions) {
    guard enabled else { return }
    switch self {
    case .sideChat: actions.newSideChat?()
    case .terminal(_, let selected): actions.newTerminal?(selected)
    case .pullRequests: actions.openPullRequests?()
    case .browser: actions.openBrowser?()
    case .remote(let profile, _, _): actions.openRemoteBrowser?(profile)
    case .recovery: actions.recoverRemoteBrowser?()
    }
  }
}

extension NewTabOptions {
  func launchers(preferred: String?) -> [NewTabLauncher] {
    var result: [NewTabLauncher] = []
    if actions.newSideChat != nil { result.append(.sideChat) }
    if actions.newTerminal != nil {
      switch state.terminals {
      case .unknown: result.append(.terminal(.unknown, selected: nil))
      case .declared(let names):
        result.append(
          .terminal(
            state.terminals, selected: PreferredTerminal.resolve(names, preferred: preferred)))
      }
    }
    if actions.openPullRequests != nil { result.append(.pullRequests) }
    if actions.browser(in: state) != nil { result.append(.browser) }
    if actions.openRemoteBrowser != nil {
      result.append(
        .remote(
          profile: state.remoteBrowserProfile, others: state.otherRemoteBrowserProfiles,
          chrome: state.usesRemoteChrome))
    } else if let issue = state.remoteBrowserIssue {
      result.append(.recovery(issue, enabled: actions.recoverRemoteBrowser != nil))
    }
    return result
  }
}

extension NewTabOptions {
  func menuEntries(preferred: String?, locale: Locale, remember: @escaping (String) -> Void)
    -> [TabMenuEntry]
  {
    launchers(preferred: preferred).flatMap { launcher -> [TabMenuEntry] in
      let help: String?
      switch launcher {
      case .remote, .recovery: help = launcher.detail
      default: help = nil
      }
      let open = TabMenuEntry.action(
        .init(
          title: launcher.menuTitle, symbol: launcher.symbol, identifier: "tab-new-\(launcher.id)",
          help: help, enabled: launcher.enabled
        ) { launcher.open(using: actions) })
      guard !launcher.choices.isEmpty else { return [open] }
      switch launcher {
      case .terminal(_, let selected):
        let choices = launcher.choices.filter { $0 != selected }.map { name in
          TabMenuEntry.action(
            .init(title: name, identifier: "tab-new-terminal-\(name)") {
              remember(name)
              actions.newTerminal?(name)
            })
        }
        return [
          open,
          .submenu(
            String(localized: "Other Terminals", locale: locale), choices,
            symbol: "terminal", identifier: "tab-new-other-terminals"),
        ]
      case .remote:
        let choices = launcher.choices.map { profile in
          TabMenuEntry.action(
            .init(title: profile, identifier: "tab-new-remote-browser-\(profile)") {
              actions.openRemoteBrowser?(profile)
            })
        }
        return [
          open,
          .submenu(
            String(localized: "Other Browser Profiles", locale: locale), choices,
            symbol: "person.2", identifier: "tab-new-remote-browser-profiles"),
        ]
      default: return [open]
      }
    }
  }
}
