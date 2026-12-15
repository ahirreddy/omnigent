#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// "Set up Omnigent locally": what running on this Mac gives you, then Start (or Open, when the
/// server already runs; Install, when the CLI is missing).
struct LocalIntroView: AuthContent {
  let state: LocalSetupState
  let back: () -> Void
  let proceed: () -> Void

  func render(in view: AuthView) {
    view.heading(
      "Set up Omnigent locally", icon: "laptopcomputer",
      subtitle:
        "Use Claude Code, Codex, Cursor and other local harnesses from one app. Keep history and context across harnesses, and import your existing chats."
    )
    view.buttons([
      .back(back),
      AuthButton(
        title: actionTitle, kind: .primary, identifier: "auth.start-local", action: proceed),
    ])
  }

  private var actionTitle: String {
    if state.isRunning { return "Open Omnigent" }
    if state.needsCLI { return "Install Omnigent" }
    return "Start Omnigent"
  }
}

/// The local server starting: its status, its latest output and, on failure, Try Again.
struct LocalProgressView: AuthContent {
  let state: LocalSetupState
  let actions: LocalSetupActions
  let back: () -> Void
  let retry: () -> Void

  func render(in view: AuthView) {
    view.heading(
      title, icon: "exclamationmark.triangle", subtitle: subtitle, progress: failure == nil)
    if let failure { AuthBannerView(.notice(failure)).render(in: view) }
    view.logTail(state.log)
    if let showLogs = actions.showLogs {
      view.buttons(
        [
          AuthButton(
            title: "Show Server Logs", icon: "doc.text.magnifyingglass",
            identifier: "auth.show-server-logs", action: showLogs)
        ], key: "show-logs")
    }
    var buttons = [AuthButton.back(back)]
    if failure != nil {
      buttons.append(
        AuthButton(
          title: "Try Again", kind: .primary, identifier: "auth.retry-local", action: retry))
    }
    view.buttons(buttons)
  }

  private var failure: String? {
    switch state.server {
    case .failed(let message): ServerText.escaped(message, limit: 400)
    case .stopped, .busy, .running: nil
    }
  }

  private var title: String {
    if failure != nil { return "Omnigent didn\u{2019}t start" }
    return state.isRunning ? "Opening Omnigent" : "Starting Omnigent"
  }

  private var subtitle: String {
    switch state.server {
    case .running(let url): "Connecting to the local server at \(url)\u{2026}"
    case .busy(let summary): summary
    case .stopped: "Starting the local server\u{2026}"
    case .failed: "The local server stopped before it was ready."
    }
  }
}

extension AuthButton {
  fileprivate static func back(_ action: @escaping () -> Void, enabled: Bool = true) -> Self {
    Self(title: "Back", kind: .cancel, enabled: enabled, identifier: "auth.back", action: action)
  }
}

/// Wait until the host has finished updating. Dropping the step also drops its pending transition.
private final class CLITransition {
  var checked = false
  private var found = false
  private var completion: (() -> Void)?

  func update(found: Bool, perform: @escaping () -> Void) {
    completion = found ? perform : nil
    defer { self.found = found }
    guard found, !self.found else { return }
    Task { @MainActor [weak self] in
      self?.completion?()
    }
  }
}

/// "Install the Omnigent CLI": the install guide, then Check Again.
struct InstallCLIView: AuthContent {
  let state: LocalSetupState
  let actions: LocalSetupActions
  let back: () -> Void
  let start: () -> Void

  func render(in view: AuthView) {
    let transition = view.state(CLITransition())
    view.heading(
      "Install the Omnigent CLI", icon: "terminal", subtitle: subtitle, progress: isInstalling)
    if let url = LocalSetupActions.installGuideURL {
      let open = view.options.openURL
      view.buttons(
        [
          AuthButton(
            title: "Installation Instructions", icon: "safari",
            identifier: "auth.install-guide"
          ) { open(url) }
        ], key: "guide")
    }
    if case .failed(let reason) = state.install {
      AuthBannerView(.notice(ServerText.escaped(reason, limit: 400))).render(in: view)
    } else if transition.checked, !isInstalling, case .missing(let reason) = state.cli {
      AuthBannerView(.notice(ServerText.escaped(reason, limit: 400))).render(in: view)
    }
    if state.install != .idle { view.logTail(state.log) }
    let checking = state.cli == .checking
    var buttons: [AuthButton] = [
      .back(back, enabled: !isInstalling),
      AuthButton(
        title: checking ? "Checking\u{2026}" : "Check Again",
        kind: actions.installCLI == nil ? .primary : .secondary,
        isBusy: checking, enabled: !checking && !isInstalling, identifier: "auth.recheck-cli"
      ) { [weak view] in
        transition.checked = true
        actions.recheckCLI()
        view?.refresh()
      },
    ]
    if let install = actions.installCLI {
      buttons.append(
        AuthButton(
          title: isInstalling ? "Installing\u{2026}" : "Install",
          kind: .primary, isBusy: isInstalling, enabled: !isInstalling,
          identifier: "auth.install-cli"
        ) { [weak view] in
          transition.checked = true
          install()
          view?.refresh()
        })
    }
    view.buttons(buttons)
    transition.update(found: state.cli == .found) { [checked = transition.checked] in
      if checked { start() }
    }
  }

  private var isInstalling: Bool { state.install == .installing }

  private var subtitle: String {
    if isInstalling {
      return "Installing uv and the Omnigent CLI. This can take a few minutes."
    }
    return actions.installCLI == nil
      ? "Omnigent runs on this Mac through its command-line tool. Install it, check that omnigent --version works in a new Terminal window, then check again."
      : "Omnigent runs on this Mac through its command-line tool. Install it here, or follow the instructions and check again."
  }
}

/// "Where do you work today?": whether this Mac runs agents for the server being joined. Without
/// the CLI, where the app can install it, "How do you want to join?": Just join, or Install CLI
/// first, as the web's runner step.
struct RunnerChoiceView: AuthContent {
  let serverUrl: String
  let directory: ServerDirectory
  let localSetup: LocalSetupState?
  /// The app can install the CLI here.
  var canInstall = false
  let back: () -> Void
  let proceed: (RunnerChoice) -> Void

  private final class Selection {
    var hostHere = true
    var installs = false
  }

  func render(in view: AuthView) {
    let selection = view.state(Selection())
    let offersInstall = canInstall && localSetup?.needsCLI == true
    view.heading(
      offersInstall ? "How do you want to join?" : "Where do you work today?",
      icon: "desktopcomputer", subtitle: "Join \(serverName) and choose where its agents run.")
    if offersInstall {
      showInstallChoice(in: view, selection: selection)
    } else {
      showHostChoice(in: view, selection: selection)
    }
  }

  private func showInstallChoice(in view: AuthView, selection: Selection) {
    view.choice(
      "join-only", title: "Just join", detail: "Open the server without installing anything.",
      icon: "arrow.right.circle", selected: !selection.installs
    ) { [weak view] in
      selection.installs = false
      view?.refresh()
    }
    view.choice(
      "install-first", title: "Install CLI first",
      detail: "The server will be able to run agents on this Mac.",
      icon: "laptopcomputer", selected: selection.installs
    ) { [weak view] in
      selection.installs = true
      view?.refresh()
    }
    view.buttons([
      .back(back),
      AuthButton(
        title: selection.installs ? "Install Omnigent" : "Open Omnigent",
        kind: .primary, identifier: "auth.join"
      ) { proceed(selection.installs ? .installFirst : .join) },
    ])
  }

  private func showHostChoice(in view: AuthView, selection: Selection) {
    view.choice(
      "auth.host-this-mac", title: "This Mac",
      detail: "The server will be able to run agents on this Mac, with your permissions.",
      selected: selection.hostHere, enabled: canHost
    ) { [weak view] in
      selection.hostHere.toggle()
      view?.refresh()
    }
    if !canHost {
      view.label(
        "cli-needed",
        "Install the Omnigent CLI to run agents on this Mac. You can start hosting later from the Server menu.",
        style: .caption1, secondary: true)
    }
    view.label(
      "share",
      "Share sessions with your teammates, use Omnigent from any device, and keep sessions running while you\u{2019}re away.",
      secondary: true)
    view.buttons([
      .back(back),
      AuthButton(title: "Join", kind: .primary, identifier: "auth.join") {
        proceed(selection.hostHere && canHost ? .host : .join)
      },
    ])
  }

  private var canHost: Bool {
    localSetup.map { !$0.needsCLI } ?? false
  }

  private var serverName: String {
    directory.managed.first { $0.url == serverUrl }.map {
      ServerText.escaped($0.displayName, limit: 80)
    } ?? ServerIdentity.hostLabel(serverUrl)
  }
}

/// "Install CLI first": installing the CLI before joining, with Cancel while it runs (the
/// installer keeps going, but the join doesn't wait for it), and on failure Back, Continue
/// Anyway (join without hosting) and Retry, as the web's setup step.
struct RunnerInstallView: AuthContent {
  let state: LocalSetupState
  let back: () -> Void
  let retry: () -> Void
  let join: () -> Void
  let installed: () -> Void

  func render(in view: AuthView) {
    view.heading(
      failure == nil ? "Installing the Omnigent CLI" : "Couldn\u{2019}t set up Omnigent",
      icon: failure == nil ? "terminal" : "exclamationmark.triangle",
      subtitle: failure == nil
        ? "Installing uv and the Omnigent CLI. This can take a few minutes."
        : "The CLI didn\u{2019}t install, so this Mac can\u{2019}t run agents yet.",
      progress: failure == nil)
    if let failure {
      AuthBannerView(.notice(ServerText.escaped(failure, limit: 400))).render(in: view)
    }
    view.logTail(state.log)
    if failure == nil {
      view.buttons([
        AuthButton(title: "Cancel", kind: .cancel, identifier: "auth.cancel-install", action: back)
      ])
    } else {
      view.buttons([
        .back(back),
        AuthButton(title: "Continue Anyway", identifier: "auth.continue-anyway", action: join),
        AuthButton(title: "Retry", kind: .primary, identifier: "auth.retry-install", action: retry),
      ])
    }
    view.state(CLITransition()).update(found: state.cli == .found, perform: installed)
  }

  private var failure: String? {
    if case .failed(let reason) = state.install { return reason }
    return nil
  }
}
