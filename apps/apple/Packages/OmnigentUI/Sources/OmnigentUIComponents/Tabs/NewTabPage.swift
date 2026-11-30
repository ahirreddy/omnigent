public import SwiftUI

/// The terminals a session's agent declares, as the new-tab page offers them.
nonisolated public enum NewTabTerminals: Hashable, Sendable {
  /// Not known yet: Terminal starts the default shell.
  case unknown
  /// The declared names; empty when the agent declares none.
  case declared([String])
}

/// Why a streamed browser cannot be opened immediately.
nonisolated public enum RemoteBrowserLaunchIssue: Hashable, Sendable {
  case unconfirmed, serverDisabled, offline, missingConnector

  var menuTitle: String {
    switch self {
    case .unconfirmed: "Remote Browser (check availability)"
    case .serverDisabled: "Remote Browser (unavailable on this server)"
    case .offline: "Remote Browser (reconnect)"
    case .missingConnector: "Remote Browser (unavailable in this build)"
    }
  }

  /// The explanation shown on the New Tab page.
  public var detail: String {
    switch self {
    case .unconfirmed: "Check this server and open a live browser on the session’s host."
    case .serverDisabled: "Enable remote browser streaming on the server, then try again."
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
  ///   - remoteBrowserUnavailable: The server does not offer streamed browsing.
  ///   - remoteBrowserIssue: The availability or recovery message for the streamed browser.
  public init(
    sessionTitle: String? = nil, canOpenBrowser: Bool = false,
    terminals: NewTabTerminals = .unknown, remoteBrowserProfiles: [String] = [],
    remoteBrowserUnavailable: Bool = false, remoteBrowserIssue: RemoteBrowserLaunchIssue? = nil
  ) {
    self.sessionTitle = sessionTitle
    self.canOpenBrowser = canOpenBrowser
    self.terminals = terminals
    self.remoteBrowserProfiles = remoteBrowserProfiles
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
public struct NewTabPage: View {
  private let state: NewTabPageState
  private let actions: NewTabPageActions
  @Environment(\.layoutWidth) private var layoutWidth
  @AppStorage(PreferredTerminal.key) private var preferredTerminal: String?

  /// Creates the page.
  /// - Parameters:
  ///   - state: The session and what is available.
  ///   - actions: What it opens.
  public init(state: NewTabPageState, actions: NewTabPageActions) {
    self.state = state
    self.actions = actions
  }

  /// The page.
  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Theme.Spacing.section) {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
          Text("New Tab")
            .font(Theme.Typography.title)
            .accessibilityAddTraits(.isHeader)
          if let sessionTitle = state.sessionTitle {
            Text("Opens in \(sessionTitle)")
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        if hasLaunchers {
          launchers
        } else {
          Text("Nothing in this session opens in a tab.")
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: 640, alignment: .leading)
      .padding(layoutWidth == .compact ? Theme.Spacing.large : Theme.Spacing.section)
      .frame(maxWidth: .infinity)
    }
    .themeCanvas()
    .navigationTitle("New Tab")
    .accessibilityIdentifier("newtab-page")
  }

  private var hasLaunchers: Bool { actions.offersLaunchers(in: state) }

  private var launchers: some View {
    let columns = [GridItem(.adaptive(minimum: 170), spacing: Theme.Spacing.medium)]
    return LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.Spacing.medium) {
      if let newSideChat = actions.newSideChat {
        launcher(
          "Side Chat", detail: "Ask about this session without interrupting it",
          systemImage: TabKind.sideChat.systemImage, identifier: "newtab-side-chat",
          action: newSideChat)
      }
      if let newTerminal = actions.newTerminal {
        terminal(newTerminal)
      }
      if let open = actions.openPullRequests {
        launcher(
          "Pull Requests", detail: "Pull requests linked to this session",
          systemImage: TabKind.pullRequest.systemImage,
          identifier: "newtab-pull-requests", action: open)
      }
      if let openBrowser = actions.browser(in: state) {
        launcher(
          "Browser", detail: "Open this server's web app", systemImage: "globe",
          identifier: "newtab-browser", action: openBrowser)
      }
      if let openRemoteBrowser = actions.openRemoteBrowser {
        remoteBrowser(openRemoteBrowser)
      } else if let issue = state.remoteBrowserIssue {
        launcher(
          "Remote Browser", detail: issue.detail,
          systemImage: TabKind.remoteBrowser.systemImage, identifier: "newtab-remote-browser",
          action: actions.recoverRemoteBrowser ?? {}
        ).disabled(actions.recoverRemoteBrowser == nil)
      }
    }
  }

  /// The session's terminals: the default shell while its declared names are unknown, a
  /// disabled note when it declares none, its one terminal, or the chosen one of several, whose
  /// name chooses another.
  @ViewBuilder
  private func terminal(_ newTerminal: @escaping @MainActor (String?) -> Void) -> some View {
    switch state.terminals {
    case .unknown:
      launcher(
        "Terminal", detail: "A shell in this session's sandbox", systemImage: "terminal",
        identifier: "newtab-terminal", action: { newTerminal(nil) })
    case .declared(let names) where names.isEmpty:
      launcher(
        "Terminal", detail: "This session's agent declares no terminals",
        systemImage: "terminal", identifier: "newtab-terminal", action: {}
      )
      .disabled(true)
    case .declared(let names) where names.count == 1:
      launcher(
        "Terminal", detail: names[0], systemImage: "terminal", identifier: "newtab-terminal",
        action: { newTerminal(names[0]) })
    case .declared(let names):
      let chosen = PreferredTerminal.resolve(names, preferred: preferredTerminal) ?? names[0]
      launcher(
        "Terminal", detail: "A terminal in this session", systemImage: "terminal",
        identifier: "newtab-terminal", action: { newTerminal(chosen) }
      )
      .overlay(alignment: .topTrailing) {
        terminalChoice(names, chosen: chosen)
          .padding(Theme.Spacing.medium)
      }
    }
  }

  /// The name of the terminal Terminal opens, as a menu of the declared ones. The choice is
  /// remembered for every session.
  private func terminalChoice(_ names: [String], chosen: String) -> some View {
    Picker(
      "Terminal to open", selection: Binding(get: { chosen }, set: { preferredTerminal = $0 })
    ) {
      ForEach(names, id: \.self) { name in
        Text(name).tag(name)
      }
    }
    .pickerStyle(.menu)
    .labelsHidden()
    .controlSize(.small)
    .fixedSize()
    .help("Choose the terminal that opens")
    .accessibilityIdentifier("newtab-terminal-choice")
  }

  /// Opens the video stream directly. Other host profiles stay available on the card.
  private func remoteBrowser(_ open: @escaping @MainActor (String) -> Void) -> some View {
    launcher(
      "Remote Browser", detail: "Stream live video from this session’s host",
      systemImage: TabKind.remoteBrowser.systemImage, identifier: "newtab-remote-browser",
      action: { open(state.remoteBrowserProfile) }
    )
    .overlay(alignment: .topTrailing) {
      if !state.otherRemoteBrowserProfiles.isEmpty {
        Menu("Other Profiles", systemImage: "person.2") {
          ForEach(state.otherRemoteBrowserProfiles, id: \.self) { profile in
            Button(profile) { open(profile) }
          }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .padding(Theme.Spacing.medium)
        .accessibilityIdentifier("newtab-remote-browser-profiles")
      }
    }
  }

  private func launcher(
    _ title: String, detail: String, systemImage: String, identifier: String,
    action: @escaping @MainActor () -> Void
  ) -> some View {
    Button(action: action) {
      LauncherLabel(title: title, detail: detail, systemImage: systemImage)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(identifier)
  }

}

private struct LauncherLabel: View {
  let title: String
  let detail: String
  let systemImage: String

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      Image(systemName: systemImage)
        .accessibilityHidden(true)
        .font(.title2)
        .foregroundStyle(.secondary)
      Text(title).font(Theme.Typography.label)
      Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
    }
    .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
    .padding(Theme.Spacing.large)
    .cardSurface(cornerRadius: Theme.Radius.medium)
    .hoverHighlight(cornerRadius: Theme.Radius.medium)
    .contentShape(Rectangle())
  }
}
