#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentAuthUI

  /// Records what the sign-in UI asked the store to do.
  @MainActor
  final class AuthSpy {
    var log: [String] = []
    var credentials: [AccountCredentials] = []
    var creations: [AccountCreationRequest] = []
    var browserOptions: [SignInOption] = []
    var reachability: ServerReachability = .reachable
    var reachabilityByServer: [String: ServerReachability] = [:]
    var opened: [URL] = []

    /// Actions that report here.
    func actions(localSetup: LocalSetupActions? = nil) -> AuthActions {
      AuthActions(
        connect: { self.log.append("connect \($0)") },
        submitCredentials: { self.credentials.append($0) },
        startBrowserSignIn: { self.browserOptions.append($0) },
        cancel: { self.log.append("cancel") },
        signOut: { self.log.append("signOut") },
        retry: { self.log.append("retry") },
        forgetServer: { self.log.append("forget \($0)") },
        createAccount: { self.creations.append($0) },
        showAccountForm: { self.log.append("form \($0)") },
        checkServer: { self.reachabilityByServer[$0] ?? self.reachability },
        localSetup: localSetup)
    }

    /// Local setup actions that report here, as `setup X` lines.
    func setup(canInstall: Bool = true) -> LocalSetupActions {
      var actions = LocalSetupActions(
        start: { self.log.append("setup start") },
        recheckCLI: { self.log.append("setup recheck") },
        hostAfterSignIn: { self.log.append("setup host \($0)") })
      actions.showLogs = { self.log.append("setup logs") }
      if canInstall { actions.installCLI = { self.log.append("setup install") } }
      return actions
    }

    /// Records opened links, so that no test reaches a real browser.
    var options: AuthViewOptions {
      var options = AuthViewOptions()
      options.openURL = { self.opened.append($0) }
      return options
    }
  }

  extension OffscreenWindow where Content == NSView {
    convenience init(
      _ screen: some AuthContent, options: AuthViewOptions = .init(),
      width: CGFloat, height: CGFloat
    ) {
      self.init(screen.makeView(options: options), width: width, height: height)
    }

    func show(_ screen: some AuthContent, options: AuthViewOptions? = nil) throws {
      guard let view = allViews.compactMap({ $0 as? AuthView }).first else {
        throw OffscreenWindowError.notFound("Auth view")
      }
      if let options { view.options = options }
      screen.update(view)
    }
  }

  extension OffscreenWindow {
    /// The editable fields, top to bottom.
    var fields: [NSTextField] {
      allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        .sorted { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }
    }

    /// Visible actions in the auth screen, including native picker controls.
    var authControlFrames: [CGRect] {
      let frames = controlFrames(including: { view in
        guard let button = view as? NSButton, button.isEnabled, button.alphaValue > 0 else {
          return false
        }
        return button.accessibilityIdentifier().hasPrefix("auth.")
      })
      let disabled = allViews.compactMap { view -> CGRect? in
        guard let button = view as? NSButton, !button.isEnabled,
          button.accessibilityIdentifier().hasPrefix("auth.")
        else { return nil }
        return button.convert(button.bounds, to: host)
      }
      return frames.filter { !disabled.contains($0) }
    }

    /// Clicks into the field at `index` and types into it.
    func fill(_ index: Int, _ text: String) throws {
      let all = fields
      guard all.indices.contains(index) else {
        throw OffscreenWindowError.notFound("field \(index) of \(all.count)")
      }
      try click(all[index])
      try type(text)
    }

    /// All the text drawn, as one string to search.
    func allText() throws -> String { try shownText().joined(separator: "\n") }

    /// Clicks the control at `index` from the end of the reading order.
    func clickFromEnd(_ index: Int = 0) throws {
      let frames = authControlFrames
      guard frames.count > index else {
        throw OffscreenWindowError.notFound("control \(index) from the end of \(frames.count)")
      }
      let frame = frames[frames.count - 1 - index]
      try click(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// The full-width rows of a server list, top to bottom: wide controls below the URL field.
    var serverRows: [CGRect] {
      let fieldBottom = fields.first.map { $0.convert($0.bounds, to: host).maxY } ?? 0
      return authControlFrames.filter { $0.width > 300 && $0.minY > fieldBottom }
    }

    /// The controls above the first field, where a form's banner puts Retry.
    var controlsAboveFields: [CGRect] {
      guard let first = fields.first else { return [] }
      let fieldTop = first.convert(first.bounds, to: host).minY
      return authControlFrames.filter { $0.maxY < fieldTop }
    }

    /// Clicks the middle of a frame.
    func click(_ frame: CGRect) throws { try click(CGPoint(x: frame.midX, y: frame.midY)) }

    /// Presses Return.
    func pressReturn() throws { try press(keyCode: 36, characters: "\r") }

    /// Presses Escape.
    func pressEscape() throws { try press(keyCode: 53, characters: "\u{1B}") }
  }

  /// Waits for a condition while tasks and the run loop proceed.
  @MainActor
  func settle<Content>(
    _ screen: OffscreenWindow<Content>, until condition: () -> Bool
  ) async -> Bool {
    await screen.waitUntil(timeout: .seconds(5), condition)
  }

  /// Lets started tasks run and the view update, until the window is at rest.
  @MainActor
  func flush<Content>(_ screen: OffscreenWindow<Content>) async {
    await screen.settleTasks()
  }

  /// Minimal sign-in fixtures shared across the UI test suites.
  nonisolated enum AuthSamples {
    static let oidcUrl = "https://omnigent.example.com"
    static let accountsUrl = "https://agents.acme.dev/api/omnigent"
    static let workspaceUrl = "https://workspace.example.com/omnigent?o=1234567890"

    static let directory = ServerDirectory(
      managed: [
        ManagedServerEntry(
          url: "https://omnigent.corp.example.com", name: "Acme Agents",
          origin: "https://omnigent.corp.example.com", authority: "omnigent.corp.example.com",
          displayName: "Acme Agents"),
        ManagedServerEntry(
          url: "https://staging.omnigent.corp.example.com", name: nil,
          origin: "https://staging.omnigent.corp.example.com",
          authority: "staging.omnigent.corp.example.com",
          displayName: "staging.omnigent.corp.example.com"),
      ],
      serversAreForced: false,
      recentServers: [oidcUrl, "http://127.0.0.1:6767", accountsUrl]
    )

    static let oidcServer = ServerIdentity(
      baseUrl: oidcUrl, serverName: "Example Agents", serverVersion: "0.9.2", mode: .oidc)
    static let accountsServer = ServerIdentity(
      baseUrl: accountsUrl, serverName: "Acme Agents", serverVersion: "0.9.1", mode: .accounts)
    static let workspaceServer = ServerIdentity(
      baseUrl: workspaceUrl, serverName: nil, serverVersion: "0.9.2", mode: .proxy)
  }
#endif
