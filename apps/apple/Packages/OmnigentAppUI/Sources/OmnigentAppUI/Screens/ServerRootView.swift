import OmnigentAuthUI
public import OmnigentPlatform
import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// What a window or scene shows for its ``ServerSession``: the sign-in flow until the core is
/// connected, then the connected app.
public struct ServerRootView {
  fileprivate let session: ServerSession
  @NativeValue fileprivate var selection: SidebarDestination?
  fileprivate let isWindowFocused: Bool
  fileprivate let openInNewWindow: (@MainActor (String) -> Void)?
  fileprivate let tabContext: TabWindowContext
  fileprivate let serverSwitching: ServerSwitching?

  /// Creates the root.
  /// - Parameters:
  ///   - session: The connection and its sign-in.
  ///   - selection: What the connected app shows; kept by the host for deep links.
  ///   - isWindowFocused: Whether the window is key.
  ///   - openInNewWindow: Opens a session in a new window, where the platform has windows.
  ///   - tabContext: Where the window's tabs are saved, the browser, and tear-off.
  ///   - serverSwitching: Other servers the sidebar's switcher offers.
  public init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>,
    isWindowFocused: Bool = true, openInNewWindow: (@MainActor (String) -> Void)? = nil,
    tabContext: TabWindowContext = TabWindowContext(), serverSwitching: ServerSwitching? = nil
  ) {
    self.session = session
    _selection = selection
    self.isWindowFocused = isWindowFocused
    self.openInNewWindow = openInNewWindow
    self.tabContext = tabContext
    self.serverSwitching = serverSwitching
  }

  /// Installs the active workspace or its sign-in screen.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let host = ServerRootHost(frame: .zero)
    host.apply(self, in: context)
    return host
  }

  /// Updates scene inputs while preserving the mounted workspace.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ServerRootHost)?.apply(self, in: context)
  }
}

private final class ServerRootHost: NativeSlot {
  private let route = NativeObservation()
  private let signIn = NativeObservation()
  private let brand = NativeObservation()
  private let reconnect = ServerReconnectWatch()
  private var branding: ServerBrandingEnvironment?
  private var approvals: ApprovalLinkPresentation?
  private var imports: ImportReviewPresenter?
  private var input: ServerRootView?
  private var context = NativeViewContext()
  private var attached = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] visible in self?.mounted(visible) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func mounted(_ visible: Bool) {
    guard attached != visible else { return }
    attached = visible
    if let input, visible {
      reconnect.start(AutomaticReconnect(session: input.session))
      if input.session.showsSessions { present() }
    } else {
      reconnect.stop()
      imports?.stop()
      approvals = nil
    }
  }

  func apply(_ root: ServerRootView, in values: NativeViewContext) {
    let session = root.session
    if input?.session !== session {
      reconnect.stop()
      imports?.stop()
      branding = ServerBrandingEnvironment(connection: session.connection)
      imports = ImportReviewPresenter(connection: session.connection)
      approvals = nil
      content = nil
    }
    input = root
    context = values
    context.presentationAnchor = self
    if attached { reconnect.start(AutomaticReconnect(session: session)) }
    route.bind {
      session.showsSessions
    } update: { [weak self] connected in
      if connected { self?.showWorkspace(root) } else { self?.showAuthentication(root) }
    }
  }

  private func showAuthentication(_ root: ServerRootView) {
    brand.cancel()
    imports?.stop()
    approvals = nil
    context.workspaceCommands?(nil)
    var options = AuthViewOptions()
    #if os(iOS)
      options = context.phoneAuthOptions
    #else
      options.accent = context.controlAccent
      options.openURL = context.openURL
      options.locale = context.locale
      options.direction = context.isRightToLeft ? .rightToLeft : .leftToRight
    #endif
    let signIn = root.session.signIn
    (content as? AuthView)?.options = options
    self.signIn.start {
      AuthFlowView(state: signIn.state, actions: signIn.actions, validator: .app)
    } deliver: { [weak self] auth in
      guard let self else { return }
      if let view = self.content as? AuthView {
        auth.update(view)
      } else {
        let view = auth.makeView(options: options)
        view.identify("auth.flow")
        self.content = view
      }
    }
  }

  private func showWorkspace(_ root: ServerRootView) {
    signIn.cancel()
    if content is AuthView { content = nil }
    brand.start { [context, branding] in
      var values = context
      branding?.update(&values)
      return values
    } deliver: { [weak self] values in
      guard let self else { return }
      let workspace = ConnectedServerView(
        session: root.session, selection: root.$selection,
        isWindowFocused: root.isWindowFocused, openInNewWindow: root.openInNewWindow,
        tabContext: root.tabContext, serverSwitching: root.serverSwitching)
      if let content = self.content {
        workspace.update(content, in: values)
      } else {
        self.content = workspace.makeView(in: values)
      }
      if self.attached { self.present() }
    }
  }

  private func present() {
    guard let input else { return }
    if approvals == nil {
      let session = input.session
      approvals = ApprovalLinkPresentation(session: session) { [weak self] sessionID in
        Task { [weak self] in
          let destination = await session.showLinkedSession(sessionID)
          guard self?.input?.session === session else { return }
          self?.input?.selection = destination
        }
      }
    }
    approvals?.update(in: context)
    imports?.update(in: context)
  }
}
