public import OmnigentPlatform

/// What the focused iPad scene's server can do from the hardware-keyboard menus. The Mac has
/// the same items in its desktop menus (`OmnigentDesktopCommands`); a `nil` action disables its
/// item.
public struct ServerCommandActions {
  /// Reconnect the scene's server (Option-Shift-Command-R).
  public var reconnect: (@MainActor () -> Void)?
  /// Leave the server for the server list.
  public var changeServer: (@MainActor () -> Void)?
  /// Sign out of a server with accounts.
  public var signOut: (@MainActor () -> Void)?
  /// Start a new session (Command-N).
  public var newSession: (@MainActor () -> Void)?
  /// Open another window on this server (Shift-Command-N), where the platform has windows.
  public var newWindow: (@MainActor () -> Void)?

  /// Creates the actions.
  /// - Parameters:
  ///   - reconnect: Reconnect.
  ///   - changeServer: Change server.
  ///   - signOut: Sign out.
  public init(
    reconnect: (@MainActor () -> Void)? = nil, changeServer: (@MainActor () -> Void)? = nil,
    signOut: (@MainActor () -> Void)? = nil
  ) {
    self.reconnect = reconnect
    self.changeServer = changeServer
    self.signOut = signOut
  }
}

extension ServerCommandActions: FocusedActions {
  /// Which commands are enabled.
  public var menuSignature: [Bool] {
    [reconnect != nil, changeServer != nil, signOut != nil, newSession != nil, newWindow != nil]
  }

  /// A copy whose commands call `latest`'s.
  /// - Parameter latest: The newest actions.
  /// - Returns: The forwarding copy.
  public func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      reconnect: Self.forward(reconnect, \.reconnect, to: latest),
      changeServer: Self.forward(changeServer, \.changeServer, to: latest),
      signOut: Self.forward(signOut, \.signOut, to: latest))
    copy.newSession = Self.forward(newSession, \.newSession, to: latest)
    copy.newWindow = Self.forward(newWindow, \.newWindow, to: latest)
    return copy
  }
}

extension NativeViewContext {
  /// The focused scene's server commands.
  public var serverCommands: ServerCommandActions? {
    get { self[ServerCommandsOption.self] }
    set { self[ServerCommandsOption.self] = newValue }
  }

  private enum ServerCommandsOption: NativeContextKey {
    static let defaultValue: ServerCommandActions? = nil
  }
}

extension OmnigentCommands {
  static func server(_ actions: ServerCommandActions?) -> [WindowMenuCommand] {
    [
      .init("Change Server…", nil, actions?.changeServer),
      .init("Sign Out of Server", nil, actions?.signOut),
    ]
  }

  static func newSession(_ actions: ServerCommandActions?) -> [WindowMenuCommand] {
    [
      .init("New Session", AppShortcuts.newSession, actions?.newSession),
      .init("New Window", AppShortcuts.newWindow, actions?.newWindow),
    ]
  }
}
