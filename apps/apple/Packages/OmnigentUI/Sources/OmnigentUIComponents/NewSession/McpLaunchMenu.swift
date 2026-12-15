import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Whether the viewer can use an MCP service.
nonisolated public enum McpServiceConnection: Hashable, Sendable {
  /// The viewer's account is connected (or the service needs none).
  case connected
  /// A personal token connects it, in Settings.
  case needsToken
  /// The viewer signs in to it through the browser.
  case needsSignIn
}

/// The MCPs menu's actions.
public struct McpLaunchActions {
  /// Turns a service on or off for the launch.
  public var toggle: @MainActor (String, Bool) -> Void
  /// Reads the services again after a failure.
  public var reload: @MainActor () -> Void
  /// Opens the server's MCP settings on the web, where OAuth and provider sign-ins finish with
  /// the browser's own session; `nil` offers none.
  public var signIn: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - toggle: Turn a service on or off.
  ///   - reload: Read the services again.
  public init(
    toggle: @escaping @MainActor (String, Bool) -> Void, reload: @escaping @MainActor () -> Void
  ) {
    self.toggle = toggle
    self.reload = reload
  }
}

/// The server-configured MCP services a new session can start with (the web's
/// `McpRegistryLaunchPicker`). Credentials stay on the server.
nonisolated public struct McpLaunchServices: Hashable, Sendable {
  /// One service.
  public struct Service: Hashable, Sendable, Identifiable {
    /// The service id sent at launch.
    public var id: String
    /// Its name.
    public var title: String
    /// One line about it.
    public var description: String?
    /// Whether the viewer can use it.
    public var connection: McpServiceConnection
    /// It goes with the session.
    public var isSelected: Bool

    /// Creates a service.
    /// - Parameters:
    ///   - id: Service id.
    ///   - title: Name.
    ///   - description: About it.
    ///   - connection: Whether the viewer can use it.
    ///   - isSelected: It goes with the session.
    public init(
      id: String, title: String, description: String? = nil, connection: McpServiceConnection,
      isSelected: Bool
    ) {
      self.id = id
      self.title = title
      self.description = description
      self.connection = connection
      self.isSelected = isSelected
    }

    /// The line under its name, in the web's words.
    public var status: String {
      switch connection {
      case .connected: "Connected"
      case .needsToken: "Connect your account in settings"
      case .needsSignIn: "Needs sign-in"
      }
    }

    /// Turning it on is allowed: only a connected service; one already on can always go off.
    public var canToggle: Bool { isSelected || connection == .connected }

    /// The viewer still has to connect an account before it can be turned on.
    public var needsAccount: Bool { connection != .connected }
  }

  /// Reading the registry.
  public enum Phase: Hashable, Sendable {
    /// Being read.
    case loading
    /// Listed.
    case loaded
    /// It could not be read.
    case failed(String)
  }

  /// The registry read.
  public var phase: Phase
  /// The services, in the server's order.
  public var services: [Service]
  /// How many are selected: the remembered count while the list is unknown.
  public var selectedCount: Int

  /// Creates the state.
  /// - Parameters:
  ///   - phase: The read.
  ///   - services: Services.
  ///   - selectedCount: Selected, as the chip counts them.
  public init(phase: Phase, services: [Service], selectedCount: Int) {
    self.phase = phase
    self.services = services
    self.selectedCount = selectedCount
  }

  /// Selected services the viewer still has to connect.
  public var needsSignInCount: Int {
    services.filter { $0.isSelected && $0.connection != .connected }.count
  }

  /// The chip's text: `MCPs`, or `MCPs · 2`.
  public var chipTitle: String {
    selectedCount > 0 ? "MCPs \u{00B7} \(selectedCount)" : "MCPs"
  }
}

/// The MCPs chip and its menu of services under the new-session composer; nothing where the
/// server has no registry or the page offers no toggles.
struct McpLaunchMenu {
  let state: McpLaunchServices?
  let actions: McpLaunchActions?

  func makeView(in context: NativeViewContext) -> NativeView {
    guard let state, let actions else { return NativeSlot(frame: .zero) }
    let needs = state.needsSignInCount
    let title = needs > 0 ? "\(state.chipTitle) · \(needs) needs sign-in" : state.chipTitle
    let menu = contentMenu(
      title, symbol: needs > 0 ? "exclamationmark.triangle.fill" : "powerplug", iconOnly: false,
      in: context
    ) {
      Self.entries(state, actions: actions)
    }
    menu.explain(needs > 0 ? "\(needs) MCP services need sign-in" : "MCP services")
    menu.describeContent(Self.accessibilityLabel(state))
    return menu.named("new-session-mcp-services")
  }

  static func entries(_ state: McpLaunchServices, actions: McpLaunchActions) -> [TabMenuEntry] {
    var items: [TabMenuEntry] = [.action(.init(title: "Tools for this session", enabled: false) {})]
    switch state.phase {
    case .loading:
      items.append(.action(.init(title: "Loading MCP services…", enabled: false) {}))
    case .failed(let message):
      items.append(.action(.init(title: message, enabled: false) {}))
      items.append(.action(.init(title: "Retry", run: actions.reload)))
    case .loaded where state.services.isEmpty:
      items.append(
        .action(
          .init(title: "No managed services are available for your account.", enabled: false) {}))
    case .loaded:
      for service in state.services {
        items.append(
          .action(
            .init(
              title: "\(service.title) · \(service.status)",
              symbol: service.isSelected ? "checkmark" : nil,
              identifier: "new-session-mcp-\(service.id)",
              help: service.description ?? service.title, enabled: service.canToggle
            ) {
              actions.toggle(service.id, !service.isSelected)
            }))
      }
      if let signIn = actions.signIn, state.services.contains(where: \.needsAccount) {
        items.append(.divider)
        items.append(
          .action(
            .init(
              title: "Sign In on the Web…", symbol: "safari", identifier: "new-session-mcp-sign-in",
              run: signIn)))
      }
    }
    return items
  }

  static func accessibilityLabel(_ state: McpLaunchServices) -> String {
    let needs = state.needsSignInCount
    return "MCP services: \(state.selectedCount) selected"
      + (needs > 0 ? ", \(needs) needs sign-in" : "")
  }
}
