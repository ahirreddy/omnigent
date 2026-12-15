/// Determines who attaches the native window and provides the router's window opener.
nonisolated public enum ServerWindowOwner: Sendable {
  /// The scene attaches when its content reaches a window.
  case scene
  /// The application delegate and window controller manage the window directly.
  case appKit
}

/// What a server window tells the desktop shell about itself.
public struct ServerWindowStatus {
  /// Whether the window is connected and can navigate.
  public var isReady: Bool
  /// The conversation it shows, which suppresses its notifications.
  public var viewedSessionID: String?
  /// Its server's unread count for the Dock badge.
  public var unreadCount: Int
  /// Its menu actions.
  public var actions: ServerWindowActions

  /// Creates a status.
  /// - Parameters:
  ///   - isReady: Whether the window is connected and can navigate.
  ///   - viewedSessionID: The conversation it shows.
  ///   - unreadCount: Its server's unread count.
  ///   - actions: Its menu actions.
  public init(
    isReady: Bool, viewedSessionID: String? = nil, unreadCount: Int = 0,
    actions: ServerWindowActions = ServerWindowActions()
  ) {
    self.isReady = isReady
    self.viewedSessionID = viewedSessionID
    self.unreadCount = unreadCount
    self.actions = actions
  }
}
