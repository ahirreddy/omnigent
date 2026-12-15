#if os(iOS)
  public import Foundation
  import OmnigentAuthUI
  import OmnigentDeepLinks
  import OmnigentStores
  public import OmnigentUIComponents
  public import OmnigentPlatform

  /// Routes links through one scene, including links received before sign-in finishes.
  @MainActor public final class PhoneDeepLinks {
    private var session: ServerSession?
    private var restoringServer: URL?
    private let destination: NativeValue<SidebarDestination?>
    private var knownServers: [URL] = []
    private let switchServer: @MainActor (URL) -> Void
    private var context = NativeViewContext()
    private var waiting: OmnigentDeepLink?
    private var pending: (route: OmnigentDeepLinks.DeepLinkRoute, origin: ServerOrigin)?
    private var consent: OmnigentDeepLink?
    private var problem: String?
    private var navigation: Task<Void, Never>?

    /// Each window keeps its own server, navigation and settings actions.
    public init(
      selection: NativeValue<SidebarDestination?>, switchServer: @escaping @MainActor (URL) -> Void
    ) {
      destination = selection
      self.switchServer = switchServer
    }

    private var selection: SidebarDestination? {
      get { destination.value }
      set { destination.value = newValue }
    }

    private var readyServer: URL? {
      session?.isSignedIn == true ? session?.connectedURL : nil
    }

    /// Refresh the route as the scene signs in or switches servers.
    public func update(
      session: ServerSession?, restoringServer: URL? = nil,
      knownServers: [URL], in context: NativeViewContext
    ) {
      if self.session !== session { navigation?.cancel() }
      self.session = session
      self.restoringServer = restoringServer
      self.knownServers = knownServers
      self.context = context
      routeWaiting()
      deliverPending()
      presentPrompt()
    }

    /// Returns false for pairing links, which the supervision controller confirms separately.
    @discardableResult public func receive(_ url: URL) -> Bool {
      guard !Self.isPairingCode(url) else { return false }
      navigation?.cancel()
      pending = nil
      problem = nil
      consent = nil
      do {
        waiting = try OmnigentDeepLink(parsing: url.absoluteString)
        routeWaiting()
      } catch {
        waiting = nil
        problem = "This link could not be opened in Omnigent."
      }
      presentPrompt()
      return true
    }

    private func presentPrompt() {
      if let problem, context.acknowledge("Can’t Open This Link", message: problem) {
        self.problem = nil
      } else if let link = consent {
        let message = """
          This link will connect Omnigent to \(link.origin.authority). Only open links from \
          a server you trust. Once connected, it can show notifications.
          """
        if context.confirm(
          "Open this Omnigent link?", message: message, accept: "Open",
          action: { [weak self] in
            self?.open(link)
          })
        {
          consent = nil
        }
      }
    }

    private func routeWaiting() {
      guard session != nil, let link = waiting else { return }
      waiting = nil
      route(link)
    }

    private func route(_ link: OmnigentDeepLink) {
      guard let session else { return }
      let plan = SceneLinkPlan.plan(
        link, sceneServer: session.targetURL ?? restoringServer, isReady: readyServer != nil,
        knownServers: knownServers)
      switch plan {
      case .apply(let route):
        apply(route, server: session.targetURL ?? link.origin.url)
      case .applyWhenReady(let route):
        pending = (route, link.origin)
      case .switchServer(let url, let route):
        move(to: url, then: route, origin: link.origin)
      case .confirm:
        consent = link
      }
    }

    /// The user agreed to connect to the link's server.
    private func open(_ link: OmnigentDeepLink) {
      guard let url = link.origin.url else {
        problem = "\(link.origin.authority) isn’t a server address this app can open."
        presentPrompt()
        return
      }
      move(to: url, then: link.route, origin: link.origin)
    }

    private func move(
      to server: URL, then route: OmnigentDeepLinks.DeepLinkRoute, origin: ServerOrigin
    ) {
      guard let session else { return }
      if case .register(let invite) = route,
        let link = SceneLinkPlan.inviteLink(server: server, invite: invite)
      {
        // Connecting with the invite link opens Create Account with it.
        session.connection.disconnect()
        selection = nil
        session.signIn.connect(link)
        return
      }
      pending = (route, origin)
      switchServer(server)
    }

    private func deliverPending() {
      guard let server = readyServer, let pending, ServerOrigin(validURL: server) == pending.origin
      else { return }
      self.pending = nil
      apply(pending.route, server: server)
    }

    // One case per route: a new route fails to compile here instead of going nowhere.
    // swiftlint:disable:next cyclomatic_complexity
    private func apply(_ route: OmnigentDeepLinks.DeepLinkRoute, server: URL?) {
      switch route {
      case .home:
        selection = nil
      case .conversation(let sessionID):
        showChat(sessionID)
      case .file(let sessionID, let path, let commentID):
        navigation = Task { [weak self, session] in
          if let destination = await session?.showLinkedFile(
            path, commentID: commentID, in: sessionID), !Task.isCancelled
          {
            self?.selection = destination
          }
        }
      case .message(let sessionID, let messageID):
        session?.transcriptFocus.focus(messageID, in: sessionID)
        showChat(sessionID)
      case .page(let page):
        selection = DeepLinkDestinations.selection(for: page)
      case .automation(let id):
        session?.connection.pages?.requestedAutomationID = id
        selection = .automations
      case .workflow(let id):
        session?.connection.workflows?.requestedWorkflowID = id
        selection = .workflows
      case .canvas(let board, let sessionID):
        session?.connection.canvas?.requestedLink = CanvasLinkRequest(
          board: board, sessionID: sessionID)
        selection = .canvas
      case .extensionPage(let extensionID, let route):
        selection = .extensionPage(extensionID: extensionID, route: route)
      case .settings(let section):
        // The screen shows the scene's own server.
        context.openSettingsAt?(DeepLinkDestinations.settings(section: section, server: nil))
      case .register(let invite):
        guard let server, let link = SceneLinkPlan.inviteLink(server: server, invite: invite)
        else { return }
        session?.signIn.openInvite(link)
      case .approval:
        session?.approvalLink = ApprovalLinkRequest(route)
      }
    }

    /// Shows the session's chat. A side chat or terminal of the session already selects it at
    /// compact widths, so the selection alone would not change; its chat tab is focused too. A
    /// sub-agent or side chat shows in the strip of the session it runs under.
    private func showChat(_ sessionID: String) {
      guard let session else { return }
      navigation = Task { [weak self] in
        let destination = await session.showLinkedSession(sessionID)
        if !Task.isCancelled { self?.selection = destination }
      }
    }

    /// Pairing codes, valid or not, belong to the pairing confirmation.
    private static func isPairingCode(_ url: URL) -> Bool {
      do {
        _ = try PairingCode(parsing: url.absoluteString)
        return true
      } catch .notAPairingCode {
        return false
      } catch {
        return true
      }
    }
  }
#endif
