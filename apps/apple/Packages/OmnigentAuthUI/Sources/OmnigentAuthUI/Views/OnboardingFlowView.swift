import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a window shows before it has a server, as the web's first-run selector: the landing
/// ("Get started locally" or "Join your team"), the local setup, and the server list.
///
/// The steps are local to the view. Once a connect starts, the flow leaves for the connecting and
/// sign-in screens; a failed connect comes back on the server list with the failure.
public struct OnboardingFlowView: AuthContent {
  private let directory: ServerDirectory
  private let prefill: String
  private let banner: AuthBanner?
  private let localSetup: LocalSetupState?
  private let validator: ServerURLValidator
  private let actions: AuthActions

  private var initialStep: OnboardingStep

  /// Creates the flow.
  /// - Parameters:
  ///   - directory: The servers to offer.
  ///   - prefill: The URL to start the server list with.
  ///   - banner: A notice or the last connection failure.
  ///   - localSetup: This Mac's local setup, when it has one.
  ///   - validator: Checks typed URLs with the core's normalizer.
  ///   - actions: The store's actions.
  public init(
    directory: ServerDirectory, prefill: String, banner: AuthBanner?,
    localSetup: LocalSetupState?, validator: ServerURLValidator, actions: AuthActions
  ) {
    self.directory = directory
    self.prefill = prefill
    self.banner = banner
    self.localSetup = localSetup
    self.validator = validator
    self.actions = actions
    initialStep = OnboardingStep.initial(
      directory: directory, banner: banner,
      offersLocalSetup: localSetup != nil && actions.localSetup != nil)
  }

  /// Opens on `step`, for previews and snapshots.
  init(
    step: OnboardingStep, directory: ServerDirectory, localSetup: LocalSetupState?,
    actions: AuthActions
  ) {
    self.init(
      directory: directory, prefill: "", banner: nil, localSetup: localSetup, validator: .preview,
      actions: actions)
    initialStep = step
  }

  /// The current step.
  public func render(in view: AuthView) {
    let session = view.state(OnboardingSession(step: initialStep))
    let advance: @MainActor (OnboardingStep) -> Void = { [weak view, weak session] next in
      session?.step = next
      view?.refresh()
    }
    let join: @MainActor (String) -> Void = { server in joinServer(server, advance: advance) }
    let start: @MainActor () -> Void = {
      advance(.localProgress)
      setup?.start()
    }
    switch session.step {
    case .landing:
      LandingView(
        directory: directory, offersLocalSetup: setup != nil,
        getStarted: { advance(.localIntro) }, joinTeam: { advance(.servers) }, join: join
      )
      .render(in: view)
    case .localIntro, .localProgress, .installCLI:
      if let state = localSetup, let setup {
        showSetup(session.step, state: state, setup: setup, advance: advance, start: start).render(
          in: view)
      }
    case .servers:
      let backAction: (@MainActor () -> Void)? =
        offersLanding ? { @MainActor in advance(.landing) } : nil
      let startAction: (@MainActor () -> Void)? = setup == nil ? nil : start
      ServerPickerView(
        directory: directory, prefill: prefill, banner: banner,
        validator: validator, actions: actions, localSetup: localSetup,
        back: backAction, join: join, startLocal: startAction
      ).render(in: view)
    case .runner(let serverUrl):
      runnerChoice(serverUrl, advance: advance).render(in: view)
    case .runnerInstall(let serverUrl):
      if let setup, let state = localSetup {
        RunnerInstallView(
          state: state, back: { advance(.runner(serverUrl: serverUrl)) },
          retry: { setup.installCLI?() }, join: { actions.connect(serverUrl) },
          installed: {
            setup.hostAfterSignIn(serverUrl)
            actions.connect(serverUrl)
          }
        ).render(in: view)
      }
    }
    view.identify("auth.onboarding")
  }

  private func joinServer(_ server: String, advance: @MainActor (OnboardingStep) -> Void) {
    if OnboardingStep.asksForRunner(joining: server, directory: directory, localSetup: localSetup) {
      advance(.runner(serverUrl: server))
    } else {
      actions.connect(server)
    }
  }

  private func showSetup(
    _ step: OnboardingStep, state: LocalSetupState, setup: LocalSetupActions,
    advance: @escaping @MainActor (OnboardingStep) -> Void, start: @escaping @MainActor () -> Void
  ) -> any AuthContent {
    switch step {
    case .installCLI:
      InstallCLIView(state: state, actions: setup, back: { advance(backFromLocal) }, start: start)
    case .localProgress:
      LocalProgressView(
        state: state, actions: setup, back: { advance(backFromLocal) }, retry: setup.start)
    default:
      LocalIntroView(
        state: state, back: { advance(.landing) },
        proceed: { state.needsCLI ? advance(.installCLI) : start() })
    }
  }

  private func runnerChoice(
    _ serverUrl: String, advance: @escaping @MainActor (OnboardingStep) -> Void
  )
    -> RunnerChoiceView
  {
    RunnerChoiceView(
      serverUrl: serverUrl, directory: directory, localSetup: localSetup,
      canInstall: setup?.installCLI != nil,
      back: { advance(offersLanding ? .landing : .servers) },
      proceed: { choice in
        switch choice {
        case .join: actions.connect(serverUrl)
        case .host:
          setup?.hostAfterSignIn(serverUrl)
          actions.connect(serverUrl)
        case .installFirst:
          advance(.runnerInstall(serverUrl: serverUrl))
          setup?.installCLI?()
        }
      })
  }

  private var setup: LocalSetupActions? {
    localSetup == nil ? nil : actions.localSetup
  }

  private var offersLanding: Bool {
    setup != nil || !directory.managed.isEmpty
  }

  private var backFromLocal: OnboardingStep {
    offersLanding ? .localIntro : .servers
  }
}

private final class OnboardingSession {
  var step: OnboardingStep
  init(step: OnboardingStep) { self.step = step }
}

/// "Meet Omnigent": the two first-run paths, or the organization's servers.
private struct LandingView: AuthContent {
  let directory: ServerDirectory
  let offersLocalSetup: Bool
  let getStarted: @MainActor () -> Void
  let joinTeam: @MainActor () -> Void
  let join: @MainActor (String) -> Void

  func render(in view: AuthView) {
    view.heading(
      "Meet Omnigent", icon: "sparkles",
      subtitle: "One interface for all your coding agents.")
    if let preset = directory.managed.first {
      let row = view.row(
        "preset", make: { OrganizationServerMenu() }, height: { $0.height(at: $1) })
      row.show(preset, servers: directory.managed, join: join, host: view)
    }
    if offersLocalSetup {
      view.action(
        AuthButton(
          title: "Get started locally", kind: directory.managed.isEmpty ? .primary : .secondary,
          icon: "laptopcomputer", identifier: "auth.get-started-locally", action: getStarted),
        gap: directory.managed.isEmpty ? AuthMetrics.sectionSpacing : 10)
    }
    view.action(
      AuthButton(
        title: directory.managed.isEmpty ? "Join your team" : "Other server\u{2026}",
        icon: "person.2", identifier: "auth.join-team", action: joinTeam), gap: 10)
    LandingFooter().render(in: view)
  }
}

/// A landing-screen link, as the web's `LandingFooter`.
struct LandingLink: Identifiable, Equatable {
  let id: String
  let title: String
  let systemImage: String
  let url: URL

  /// The apps and community links, in the web's order.
  static let all: [Self] = [
    link("ios", "iOS App", "apple.logo", "https://apps.apple.com/us/app/omnigent/id6783102694"),
    link(
      "android", "Android App", "candybarphone",
      "https://omnigent.ai/docs/interact/mobile#android-app"),
    link(
      "github", "GitHub", "chevron.left.forwardslash.chevron.right",
      "https://github.com/omnigent-ai/omnigent"),
    link("discord", "Join Discord", "bubble.left.and.bubble.right", "https://discord.gg/omnigent"),
  ].compactMap(\.self)

  private static func link(_ id: String, _ title: String, _ symbol: String, _ address: String)
    -> Self?
  {
    URL(string: address).map { Self(id: id, title: title, systemImage: symbol, url: $0) }
  }
}

/// The landing's footer: app and community links, opened in the browser, and who maintains
/// Omnigent.
private struct LandingFooter: AuthContent {
  func render(in view: AuthView) {
    let open = view.options.openURL
    let links = LandingLink.all.map { link in
      AuthButton(
        title: link.title, kind: .link, icon: link.systemImage,
        identifier: "auth.landing-link.\(link.id)"
      ) { open(link.url) }
    }
    let footer = view.buttons(links, key: "links", gap: 26, centered: true)
    footer?.identify("auth.landing-footer")
    let attribution = view.label(
      "maintainers", "Maintained by Databricks and the Omnigent community",
      style: .caption1, secondary: true, gap: 4)
    attribution.align(.center)
  }
}

/// The first server is the default action. A separate chevron offers every organization server.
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
      return self.servers.map { server in
        NativeMenuItem(title: ServerText.escaped(server.displayName, limit: 80)) { [weak self] in
          self?.choose(server.url)
        }
      }
    }
  }

  func show(
    _ first: ManagedServerEntry, servers: [ManagedServerEntry],
    join: @escaping @MainActor (String) -> Void, host: AuthView
  ) {
    self.servers = servers
    self.join = join
    rtl = host.context.rtl
    let title = "Join your team (\(ServerText.escaped(first.displayName, limit: 40)))"
    preset.configureAuth(
      AuthButton(
        title: title, kind: .primary, icon: "person.2.fill",
        identifier: "auth.join-preset", action: { join(first.url) }), context: host.context)
    #if os(iOS)
      host.primaryKey = { join(first.url) }
    #endif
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
        chooser.isBordered = true
        chooser.controlSize = .large
        chooser.bezelColor = host.context.accent
        (chooser.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      #else
        var style = UIButton.Configuration.gray()
        style.image = UIImage(systemName: "chevron.down")
        style.buttonSize = .large
        chooser.configuration = style
      #endif
    }
    invalidateMeasurement()
  }

  private func choose(_ url: String) {
    guard chooser.isEnabled, servers.contains(where: { $0.url == url }) else { return }
    join?(url)
  }

  func height(at width: CGFloat) -> CGFloat {
    preset.authSize(at: max(0, width - (servers.count > 1 ? 50 : 0))).height
  }

  override func arrange(in rect: CGRect) {
    let extra: CGFloat = servers.count > 1 ? 50 : 0
    preset.place(
      x: rtl ? extra : 0, y: 0, width: max(0, rect.width - extra), height: rect.height)
    if servers.count > 1 {
      chooser.place(x: rtl ? 0 : rect.width - 44, y: 0, width: 44, height: rect.height)
    }
  }
}

/// "Set up Omnigent locally": what running on this Mac gives you, then Start (or Open, when the
/// server already runs; Install, when the CLI is missing).
private struct LocalIntroView: AuthContent {
  let state: LocalSetupState
  let back: @MainActor () -> Void
  let proceed: @MainActor () -> Void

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
  let back: @MainActor () -> Void
  let retry: @MainActor () -> Void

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
  fileprivate static func back(_ action: @escaping @MainActor () -> Void, enabled: Bool = true)
    -> Self
  {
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
  let back: @MainActor () -> Void
  let start: @MainActor () -> Void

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
private struct RunnerChoiceView: AuthContent {
  let serverUrl: String
  let directory: ServerDirectory
  let localSetup: LocalSetupState?
  /// The app can install the CLI here.
  var canInstall = false
  let back: @MainActor () -> Void
  let proceed: @MainActor (RunnerChoice) -> Void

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
private struct RunnerInstallView: AuthContent {
  let state: LocalSetupState
  let back: @MainActor () -> Void
  let retry: @MainActor () -> Void
  let join: @MainActor () -> Void
  let installed: @MainActor () -> Void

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

private extension AuthView {
  func logTail(_ lines: [String]) {
    let output = row("log-tail", make: { LogTail(frame: .zero) }, height: { _, _ in 150 })
    output.update(lines, font: authFont(.caption1))
  }

  func choice(
    _ key: String, title: String, detail: String, icon: String? = nil,
    selected: Bool, enabled: Bool = true, action: @escaping () -> Void
  ) {
    let button = row(key, make: { SetupChoice(frame: .zero) }, height: { $0.height(at: $1) })
    button.identify(icon == nil ? key : "auth.join-choice")
    button.configure(title, detail: detail, icon: icon, selected: selected, host: self)
    button.press = action
    button.isEnabled = options.isEnabled && enabled
  }
}

private final class SetupChoice: NativeButtonBase {
  var press: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      target = self
      action = #selector(choose)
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
        attributes: [
          .font: host.authFont(.body),
          .foregroundColor: NSColor.labelColor,
        ])
      title.append(
        NSAttributedString(
          string: "\n" + detail,
          attributes: [
            .font: host.authFont(.caption1),
            .foregroundColor: NSColor.secondaryLabelColor,
          ]))
      attributedTitle = title
      setAccessibilityLabel(name + ". " + detail)
    #else
      var config = UIButton.Configuration.plain()
      config.title = name
      config.subtitle = detail
      config.titleAlignment = .leading
      config.titleLineBreakMode = .byWordWrapping
      config.subtitleLineBreakMode = .byWordWrapping
      config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : (icon ?? "circle"))
      config.imagePadding = 8
      configuration = config
      contentHorizontalAlignment = .leading
      isSelected = selected
    #endif
  }

  func height(at width: CGFloat) -> CGFloat {
    #if os(macOS)
      let text = attributedTitle.boundingRect(
        with: CGSize(width: max(1, width - 32), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      return max(32, ceil(text.height) + 4)
    #else
      return max(44, sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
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
  private var previous: [String] = []
  private var initialized = false

  init(frame: CGRect) {
    super.init(cornerRadius: AuthMetrics.radius, borderWidth: 0.5)
    text.isEditable = false
    text.isSelectable = true
    text.identify("auth.local-log", label: "Server output")
    #if os(macOS)
      layer?.masksToBounds = true
      text.textContainerInset = CGSize(width: 6, height: 10)
      text.autoresizingMask = [.width]
      text.isVerticallyResizable = true
      unsafe text.textContainer?.widthTracksTextView = true
      text.backgroundColor = .controlBackgroundColor
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = text
      content = scroll
    #else
      clipsToBounds = true
      text.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
      text.backgroundColor = .secondarySystemBackground
      content = text
    #endif
  }

  func update(_ lines: [String], font: NativeFont) {
    text.font = .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
    guard !initialized || previous != lines else { return }
    initialized = true
    previous = lines
    let message = lines.isEmpty ? "Waiting for output\u{2026}" : lines.joined(separator: "\n")
    #if os(macOS)
      text.string = message
      text.textColor = lines.isEmpty ? .secondaryLabelColor : .labelColor
    #else
      text.text = message
      text.textColor = lines.isEmpty ? .secondaryLabel : .label
    #endif
    follow = !lines.isEmpty
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    #if os(macOS)
      text.setFrameSize(CGSize(width: scroll.contentSize.width, height: max(1, text.frame.height)))
      if follow {
        text.scrollToEndOfDocument(nil)
        follow = false
      }
    #else
      if follow {
        text.scrollRangeToVisible(NSRange(location: text.text.utf16.count, length: 0))
        follow = false
      }
    #endif
  }
}
