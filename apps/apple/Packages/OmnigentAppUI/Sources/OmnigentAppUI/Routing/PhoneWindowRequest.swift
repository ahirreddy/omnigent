#if os(iOS)
  public import Foundation

  /// The server and page requested for a new iPad window. UIKit keeps the window ID across launches.
  public struct PhoneWindowRequest: Hashable, Sendable {
    /// Stable identifier used by the window’s tab archive.
    public let window: UUID
    /// The requested workspace URL or nil to reconnect to the last server.
    public let serverURL: String?
    /// The initial session for a newly created window.
    public let sessionID: String?

    /// Each request opens a separate window, even when it targets the same session.
    public init(window: UUID = UUID(), serverURL: String? = nil, sessionID: String? = nil) {
      self.window = window
      self.serverURL = serverURL
      self.sessionID = sessionID
    }

    private static let activityType = "ai.omnigent.ios.workspace"

    /// Recreates a window from the activity supplied by UIKit.
    public init?(activity: NSUserActivity) {
      guard activity.activityType == Self.activityType, let info = activity.userInfo,
        let raw = info["window"] as? String, let window = UUID(uuidString: raw)
      else { return nil }
      self.init(
        window: window, serverURL: info["server"] as? String, sessionID: info["session"] as? String)
    }

    /// Session selection is restored separately from the current tab archive.
    public func activity(restoring: Bool = false) -> NSUserActivity {
      let activity = NSUserActivity(activityType: Self.activityType)
      activity.isEligibleForHandoff = false
      activity.isEligibleForSearch = false
      activity.targetContentIdentifier = window.uuidString
      var info = ["window": window.uuidString]
      info["server"] = serverURL
      if !restoring { info["session"] = sessionID }
      activity.userInfo = info
      return activity
    }
  }
#endif
