import Foundation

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
