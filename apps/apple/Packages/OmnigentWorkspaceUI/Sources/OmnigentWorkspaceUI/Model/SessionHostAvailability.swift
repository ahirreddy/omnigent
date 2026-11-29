/// The workspace host's last availability report, when the server provided one.
public nonisolated enum SessionHostAvailability: Equatable, Sendable {
  /// The session has no report for this host.
  case unknown
  /// The host reported that it is online.
  case online
  /// The host reported that it is offline.
  case offline
}
