import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// First-run onboarding flow covering landing, local setup, CLI install, and server picking.
public struct OnboardingFlowView: AuthContent {
  private static let footerLinks: [(id: String, title: String, symbol: String, url: String)] = [
    ("ios", "iOS App", "apple.logo", "https://apps.apple.com/us/app/omnigent/id6783102694"),
    (
      "android", "Android App", "candybarphone",
      "https://omnigent.ai/docs/interact/mobile#android-app"
    ),
    (
      "github", "GitHub", "chevron.left.forwardslash.chevron.right",
      "https://github.com/omnigent-ai/omnigent"
    ),
    ("discord", "Join Discord", "bubble.left.and.bubble.right", "https://discord.gg/omnigent"),
  ]
  private static let installSubtitle =
    "Installing uv and the Omnigent CLI. This can take a few minutes."
  private let directory: ServerDirectory
  private let prefill: String
  private let banner: AuthBanner?
  private let localSetup: LocalSetupState?
  private let validator: ServerURLValidator
  private let actions: AuthActions
  private var initialStep: OnboardingStep
  private var setup: LocalSetupActions? { localSetup == nil ? nil : actions.localSetup }
  private var offersLanding: Bool { setup != nil || !directory.managed.isEmpty }
  private var backFromLocal: OnboardingStep { offersLanding ? .localIntro : .servers }
  /// Creates the onboarding flow.
  public init(
    directory: ServerDirectory, prefill: String, banner: AuthBanner?,
    localSetup: LocalSetupState?, validator: ServerURLValidator, actions: AuthActions
  ) {
    (self.directory, self.prefill, self.banner, self.localSetup) = (
      directory, prefill, banner, localSetup
    )
    (self.validator, self.actions) = (validator, actions)
    initialStep = OnboardingStep.initial(
      directory: directory, banner: banner,
      offersLocalSetup: localSetup != nil && actions.localSetup != nil)
  }
  init(
    step: OnboardingStep, directory: ServerDirectory, localSetup: LocalSetupState?,
    actions: AuthActions
  ) {
    self.init(
      directory: directory, prefill: "", banner: nil, localSetup: localSetup, validator: .preview,
      actions: actions)
    initialStep = step
  }
  /// Renders the active onboarding step.
  public func render(in view: AuthView) {
    let session = view.state(OnboardingSession(step: initialStep))
    let advance: @MainActor (OnboardingStep) -> Void = { [weak view, weak session] next in
      session?.step = next
      view?.refresh()
    }
    let join: @MainActor (String) -> Void = { server in
      if OnboardingStep.asksForRunner(joining: server, directory: directory, localSetup: localSetup)
      {
        advance(.runner(serverUrl: server))
      } else {
        actions.connect(server)
      }
    }
    let start: @MainActor () -> Void = {
      advance(.localProgress)
      setup?.start()
    }
    switch session.step {
    case .landing: renderLanding(in: view, advance: advance, join: join)
    case .localIntro, .localProgress, .installCLI:
      if let state = localSetup, let setup {
        renderLocalStep(
          session.step, state: state, setup: setup, in: view, advance: advance, start: start)
      }
    case .servers:
      ServerPickerView(
        directory: directory, prefill: prefill, banner: banner, validator: validator,
        actions: actions, localSetup: localSetup,
        back: offersLanding ? { @MainActor in advance(.landing) } : nil,
        join: join, startLocal: setup == nil ? nil : start
      ).render(in: view)
    case .runner(let serverUrl):
      renderRunnerChoice(in: view, serverUrl: serverUrl, advance: advance)
    case .runnerInstall(let serverUrl):
      if let setup, let state = localSetup {
        renderRunnerInstall(
          in: view, serverUrl: serverUrl, state: state, setup: setup, advance: advance)
      }
    }
    view.identify("auth.onboarding")
  }
  private func renderLocalStep(
    _ step: OnboardingStep, state: LocalSetupState, setup: LocalSetupActions, in view: AuthView,
    advance: @escaping @MainActor (OnboardingStep) -> Void, start: @escaping @MainActor () -> Void
  ) {
    switch step {
    case .installCLI:
      renderInstallCLI(in: view, state: state, setup: setup, advance: advance, start: start)
    case .localProgress: renderLocalProgress(in: view, state: state, setup: setup, advance: advance)
    default:
      view.heading(
        "Set up Omnigent locally", icon: "laptopcomputer",
        subtitle: "Use Claude Code, Codex, Cursor and other local harnesses from one app."
          + " Keep history and context across harnesses, and import your existing chats.")
      let title =
        state.isRunning
        ? "Open Omnigent" : (state.needsCLI ? "Install Omnigent" : "Start Omnigent")
      view.confirm(
        cancel: .back { advance(.landing) }, primary: title, id: "auth.start-local"
      ) { state.needsCLI ? advance(.installCLI) : start() }
    }
  }
  private func renderLanding(
    in view: AuthView, advance: @escaping @MainActor (OnboardingStep) -> Void,
    join: @escaping @MainActor (String) -> Void
  ) {
    view.heading(
      "Meet Omnigent", icon: "sparkles", subtitle: "One interface for all your coding agents.")
    let hasManaged = !directory.managed.isEmpty
    if let preset = directory.managed.first {
      view.row("preset") { OrganizationServerMenu() }.show(
        preset, servers: directory.managed, join: join, host: view)
    }
    if setup != nil {
      view.action(
        AuthButton(
          "Get started locally", role: hasManaged ? .standard : .primary, icon: "laptopcomputer",
          id: "auth.get-started-locally"
        ) { advance(.localIntro) }, gap: hasManaged ? 10 : AuthMetrics.sectionSpacing)
    }
    view.action(
      AuthButton(
        hasManaged ? "Other server\u{2026}" : "Join your team", icon: "person.2",
        id: "auth.join-team"
      ) { advance(.servers) }, gap: 10)
    let open = view.options.openURL
    let links = Self.footerLinks.compactMap { item in
      URL(string: item.url).map { url in
        AuthButton(item.title, role: .link, icon: item.symbol, id: "auth.landing-link.\(item.id)") {
          open(url)
        }
      }
    }
    view.buttons(links, key: "links", gap: 26, centered: true)?.identify("auth.landing-footer")
    view.label(
      "maintainers", "Maintained by Databricks and the Omnigent community",
      style: .caption1, secondary: true, gap: 4
    ).align(.center)
  }
  private func renderLocalProgress(
    in view: AuthView, state: LocalSetupState, setup: LocalSetupActions,
    advance: @escaping @MainActor (OnboardingStep) -> Void
  ) {
    let failure: String? = if case .failed(let message) = state.server { message } else { nil }
    let title =
      failure != nil
      ? "Omnigent didn\u{2019}t start"
      : (state.isRunning ? "Opening Omnigent" : "Starting Omnigent")
    let subtitle =
      switch state.server {
      case .running(let url): "Connecting to the local server at \(url)\u{2026}"
      case .busy(let summary): summary
      case .stopped: "Starting the local server\u{2026}"
      case .failed: "The local server stopped before it was ready."
      }
    view.heading(
      title, icon: "exclamationmark.triangle", subtitle: subtitle, progress: failure == nil)
    view.notice(failure)
    view.logTail(state.log)
    if let showLogs = setup.showLogs {
      view.buttons(
        [
          AuthButton(
            "Show Server Logs", icon: "doc.text.magnifyingglass", id: "auth.show-server-logs",
            action: showLogs)
        ], key: "show-logs")
    }
    var buttons: [AuthButton] = [.back { advance(backFromLocal) }]
    if failure != nil {
      buttons.append(
        AuthButton("Try Again", role: .primary, id: "auth.retry-local", action: setup.start))
    }
    view.buttons(buttons)
  }
  private func renderInstallCLI(
    in view: AuthView, state: LocalSetupState, setup: LocalSetupActions,
    advance: @escaping @MainActor (OnboardingStep) -> Void, start: @escaping @MainActor () -> Void
  ) {
    let transition = view.state(CLITransition())
    let isInstalling = state.install == .installing
    let manualSubtitle =
      "Omnigent runs on this Mac through its command-line tool. Install it, check that"
      + " omnigent --version works in a new Terminal window, then check again."
    let guidedSubtitle =
      "Omnigent runs on this Mac through its command-line tool. Install it here, or follow the"
      + " instructions and check again."
    let subtitle =
      isInstalling
      ? Self.installSubtitle
      : (setup.installCLI == nil ? manualSubtitle : guidedSubtitle)
    view.heading(
      "Install the Omnigent CLI", icon: "terminal", subtitle: subtitle, progress: isInstalling)
    if let url = LocalSetupActions.installGuideURL {
      let open = view.options.openURL
      view.buttons(
        [
          AuthButton("Installation Instructions", icon: "safari", id: "auth.install-guide") {
            open(url)
          }
        ], key: "guide")
    }
    let failure: String? =
      if case .failed(let reason) = state.install {
        reason
      } else if transition.checked, !isInstalling, case .missing(let reason) = state.cli {
        reason
      } else { nil }
    view.notice(failure)
    if state.install != .idle { view.logTail(state.log) }
    func trigger(_ run: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
      view.refreshing {
        transition.checked = true
        run()
      }
    }
    let checking = state.cli == .checking
    var buttons: [AuthButton] = [
      .back({ advance(backFromLocal) }, enabled: !isInstalling),
      AuthButton(
        checking ? "Checking\u{2026}" : "Check Again",
        role: setup.installCLI == nil ? .primary : .standard, busy: checking,
        enabled: !checking && !isInstalling, id: "auth.recheck-cli",
        action: trigger(setup.recheckCLI)),
    ]
    if let install = setup.installCLI {
      buttons.append(
        AuthButton(
          isInstalling ? "Installing\u{2026}" : "Install", role: .primary, busy: isInstalling,
          enabled: !isInstalling, id: "auth.install-cli", action: trigger(install)))
    }
    view.buttons(buttons)
    transition.update(found: state.cli == .found) { [checked = transition.checked] in
      if checked { start() }
    }
  }
  private func renderRunnerChoice(
    in view: AuthView, serverUrl: String, advance: @escaping @MainActor (OnboardingStep) -> Void
  ) {
    let selection = view.state(RunnerSelection())
    let offersInstall = setup?.installCLI != nil && localSetup?.needsCLI == true
    let serverName =
      directory.managed.first { $0.url == serverUrl }.map {
        ServerText.escaped($0.displayName, limit: 80)
      } ?? ServerIdentity.hostLabel(serverUrl)
    view.heading(
      offersInstall ? "How do you want to join?" : "Where do you work today?",
      icon: "desktopcomputer", subtitle: "Join \(serverName) and choose where its agents run.")
    let back: @MainActor () -> Void = { advance(offersLanding ? .landing : .servers) }
    if offersInstall {
      view.choice(
        "join-only", "Just join", "Open the server without installing anything.",
        icon: "arrow.right.circle", selected: !selection.installs
      ) { selection.installs = false }
      view.choice(
        "install-first", "Install CLI first", "The server will be able to run agents on this Mac.",
        icon: "laptopcomputer", selected: selection.installs
      ) { selection.installs = true }
      view.confirm(
        cancel: .back(back),
        primary: selection.installs ? "Install Omnigent" : "Open Omnigent", id: "auth.join"
      ) {
        if selection.installs {
          advance(.runnerInstall(serverUrl: serverUrl))
          setup?.installCLI?()
        } else {
          actions.connect(serverUrl)
        }
      }
    } else {
      let canHost = localSetup.map { !$0.needsCLI } ?? false
      view.choice(
        "auth.host-this-mac", "This Mac",
        "The server will be able to run agents on this Mac, with your permissions.",
        selected: selection.hostHere, enabled: canHost
      ) { selection.hostHere.toggle() }
      if !canHost {
        view.label(
          "cli-needed",
          "Install the Omnigent CLI to run agents on this Mac. You can start hosting later from"
            + " the Server menu.", style: .caption1, secondary: true)
      }
      view.label(
        "share",
        "Share sessions with your teammates, use Omnigent from any device, and keep sessions"
          + " running while you\u{2019}re away.", secondary: true)
      view.confirm(cancel: .back(back), primary: "Join", id: "auth.join") {
        if selection.hostHere && canHost { setup?.hostAfterSignIn(serverUrl) }
        actions.connect(serverUrl)
      }
    }
  }
  private func renderRunnerInstall(
    in view: AuthView, serverUrl: String, state: LocalSetupState, setup: LocalSetupActions,
    advance: @escaping @MainActor (OnboardingStep) -> Void
  ) {
    let failure: String? = if case .failed(let reason) = state.install { reason } else { nil }
    view.heading(
      failure == nil ? "Installing the Omnigent CLI" : "Couldn\u{2019}t set up Omnigent",
      icon: failure == nil ? "terminal" : "exclamationmark.triangle",
      subtitle: failure == nil
        ? Self.installSubtitle
        : "The CLI didn\u{2019}t install, so this Mac can\u{2019}t run agents yet.",
      progress: failure == nil)
    view.notice(failure)
    view.logTail(state.log)
    let back: @MainActor () -> Void = { advance(.runner(serverUrl: serverUrl)) }
    if failure == nil {
      view.buttons([.cancel(id: "auth.cancel-install", action: back)])
    } else {
      view.buttons([
        .back(back),
        AuthButton("Continue Anyway", id: "auth.continue-anyway") { actions.connect(serverUrl) },
        AuthButton("Retry", role: .primary, id: "auth.retry-install") { setup.installCLI?() },
      ])
    }
    view.state(CLITransition()).update(found: state.cli == .found) {
      setup.hostAfterSignIn(serverUrl)
      actions.connect(serverUrl)
    }
  }
}

private final class OnboardingSession {
  var step: OnboardingStep
  init(step: OnboardingStep) { self.step = step }
}

private final class RunnerSelection {
  var hostHere = true
  var installs = false
}

/// Defers transition until host refresh finishes; dropping the step cancels pending completion.
private final class CLITransition {
  var checked = false
  private var found = false
  private var completion: (() -> Void)?
  func update(found: Bool, perform: @escaping () -> Void) {
    completion = found ? perform : nil
    defer { self.found = found }
    guard found, !self.found else { return }
    Task { @MainActor [weak self] in self?.completion?() }
  }
}

/// First organization server as primary button with a trailing menu when multiple exist.
private final class OrganizationServerMenu: NativeLayoutView {
  private let preset = NativeButton("")
  private let chooser = NativeMenuButton()
  private var servers: [ManagedServerEntry] = []
  private var join: (@MainActor (String) -> Void)?
  private var rtl = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(preset)
    chooser.items = { [weak self] in
      guard let self else { return [] }
      return servers.map { server in
        NativeMenuItem(title: ServerText.escaped(server.displayName, limit: 80)) { [weak self] in
          if let self, chooser.isEnabled, servers.contains(where: { $0.url == server.url }) {
            join?(server.url)
          }
        }
      }
    }
  }
  func show(
    _ first: ManagedServerEntry, servers: [ManagedServerEntry],
    join: @escaping @MainActor (String) -> Void, host: AuthView
  ) {
    (self.servers, self.join, rtl) = (servers, join, host.context.rtl)
    preset.configureAuth(
      AuthButton(
        "Join your team (\(ServerText.escaped(first.displayName, limit: 40)))", role: .primary,
        icon: "person.2.fill", id: "auth.join-preset"
      ) { join(first.url) }, context: host.context)
    host.registerPrimaryKey { join(first.url) }
    let hasChooser = servers.count > 1
    display(chooser, when: hasChooser)
    if hasChooser {
      chooser.show(
        "Choose organization server", symbol: "chevron.down", iconOnly: true,
        help: "Choose another organization server")
      chooser.identify("auth.choose-preset", label: "Choose organization server")
      chooser.isEnabled = host.context.isEnabled
      chooser.applyDirection(rtl)
      #if os(macOS)
        (chooser.isBordered, chooser.controlSize, chooser.bezelColor) = (
          true, .large, host.context.accent
        )
        (chooser.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      #else
        chooser.configuration = .authGray(symbol: "chevron.down")
      #endif
    }
    invalidateMeasurement()
  }
  private var extraWidth: CGFloat { servers.count > 1 ? 50 : 0 }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? AuthMetrics.cardWidth
    return CGSize(width: width, height: preset.authSize(at: max(0, width - extraWidth)).height)
  }
  override func arrange(in rect: CGRect) {
    preset.placeLeading(
      in: rect, inset: 0, width: max(0, rect.width - extraWidth), height: rect.height, top: 0,
      rtl: rtl)
    if servers.count > 1 {
      chooser.placeTrailing(in: rect, inset: 0, width: 44, height: rect.height, top: 0, rtl: rtl)
    }
  }
}

extension AuthView {
  fileprivate func notice(_ message: String?) {
    banner(message.map { .notice(ServerText.escaped($0, limit: 400)) })
  }
  fileprivate func logTail(_ lines: [String]) {
    row("log-tail", height: { _, _ in 150 }) { LogTail(frame: .zero) }.update(
      lines, font: authFont(.caption1))
  }
  fileprivate func choice(
    _ key: String, _ title: String, _ detail: String, icon: String? = nil,
    selected: Bool, enabled: Bool = true, action: @escaping @MainActor () -> Void
  ) {
    let button = row(key, height: { $0.height(at: $1) }, make: { SetupChoice(frame: .zero) })
    button.identify(icon == nil ? key : "auth.join-choice")
    button.configure(title, detail: detail, icon: icon, selected: selected, host: self)
    (button.isEnabled, button.press) = (options.isEnabled && enabled, refreshing(action))
  }
}

private final class SetupChoice: NativeButtonBase {
  var press: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (target, action) = (self, #selector(choose))
      cell?.wraps = true
    #else
      addTarget(self, action: #selector(choose), for: .primaryActionTriggered)
    #endif
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  @objc private func choose() { press?() }
  func configure(_ name: String, detail: String, icon: String?, selected: Bool, host: AuthView) {
    applyDirection(host.context.rtl)
    #if os(macOS)
      setButtonType(icon == nil ? .switch : .radio)
      state = selected ? .on : .off
      let title = NSMutableAttributedString(
        string: name,
        attributes: [.font: host.authFont(.body), .foregroundColor: NSColor.labelColor])
      title.append(
        NSAttributedString(
          string: "\n" + detail,
          attributes: [
            .font: host.authFont(.caption1), .foregroundColor: NSColor.secondaryLabelColor,
          ]))
      attributedTitle = title
      setAccessibilityLabel(name + ". " + detail)
    #else
      var config = UIButton.Configuration.plain()
      (config.title, config.subtitle, config.titleAlignment) = (name, detail, .leading)
      (config.titleLineBreakMode, config.subtitleLineBreakMode) = (.byWordWrapping, .byWordWrapping)
      config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : (icon ?? "circle"))
      config.imagePadding = 8
      (configuration, contentHorizontalAlignment, isSelected) = (config, .leading, selected)
    #endif
  }
  func height(at width: CGFloat) -> CGFloat {
    #if os(macOS)
      let text = attributedTitle.boundingRect(
        with: CGSize(width: max(1, width - 32), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      return max(32, ceil(text.height) + 4)
    #else
      max(44, sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    #endif
  }
}

private final class LogTail: NativeCardView {
  #if os(macOS)
    private let scroll = NSScrollView()
    private let text = NSTextView()
  #else
    private let text = UITextView()
  #endif
  private var follow = false
  private var previous: [String]?
  init(frame: CGRect) {
    super.init()
    (text.isEditable, text.isSelectable, text.backgroundColor) = (false, true, .surfaceFill)
    text.identify("auth.local-log", label: "Server output")
    #if os(macOS)
      layer?.masksToBounds = true
      (text.textContainerInset, text.autoresizingMask, text.isVerticallyResizable) = (
        CGSize(width: 6, height: 10), [.width], true
      )
      unsafe text.textContainer?.widthTracksTextView = true
      (scroll.hasVerticalScroller, scroll.autohidesScrollers, scroll.documentView) = (
        true, true, text
      )
      content = scroll
    #else
      clipsToBounds = true
      text.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
      content = text
    #endif
  }
  func update(_ lines: [String], font: NativeFont) {
    text.font = .monospaced(size: font.pointSize)
    guard previous != lines else { return }
    (previous, follow) = (lines, !lines.isEmpty)
    let message = lines.isEmpty ? "Waiting for output\u{2026}" : lines.joined(separator: "\n")
    text.textColor = lines.isEmpty ? .secondaryLabel : .primaryLabel
    #if os(macOS)
      text.string = message
    #else
      text.text = message
    #endif
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    #if os(macOS)
      text.setFrameSize(CGSize(width: scroll.contentSize.width, height: max(1, text.frame.height)))
    #endif
    guard follow else { return }
    follow = false
    #if os(macOS)
      text.scrollToEndOfDocument(nil)
    #else
      text.scrollRangeToVisible(NSRange(location: text.text.utf16.count, length: 0))
    #endif
  }
}
