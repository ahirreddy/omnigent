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
    let advance: (OnboardingStep) -> Void = { [weak view, weak session] next in
      session?.step = next
      view?.refresh()
    }
    let join: (String) -> Void = { server in joinServer(server, advance: advance) }
    let start: () -> Void = {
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
      ServerPickerView(
        directory: directory, prefill: prefill, banner: banner,
        validator: validator, actions: actions, localSetup: localSetup,
        back: offersLanding ? { advance(.landing) } : nil, join: join,
        startLocal: setup == nil ? nil : start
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

  private func joinServer(_ server: String, advance: (OnboardingStep) -> Void) {
    if OnboardingStep.asksForRunner(joining: server, directory: directory, localSetup: localSetup) {
      advance(.runner(serverUrl: server))
    } else {
      actions.connect(server)
    }
  }

  private func showSetup(
    _ step: OnboardingStep, state: LocalSetupState, setup: LocalSetupActions,
    advance: @escaping (OnboardingStep) -> Void, start: @escaping () -> Void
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

  private func runnerChoice(_ serverUrl: String, advance: @escaping (OnboardingStep) -> Void)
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
struct LandingView: AuthContent {
  let directory: ServerDirectory
  let offersLocalSetup: Bool
  let getStarted: () -> Void
  let joinTeam: () -> Void
  let join: (String) -> Void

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
