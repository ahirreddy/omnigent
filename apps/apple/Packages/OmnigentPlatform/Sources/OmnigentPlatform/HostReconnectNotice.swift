/// Shared timing for native reconnect notices and terminal status rows.
public enum HostReconnectNotice {
  /// Suppress alerts for connections that recover quickly.
  public static let gracePeriod = Duration.seconds(3)
}
