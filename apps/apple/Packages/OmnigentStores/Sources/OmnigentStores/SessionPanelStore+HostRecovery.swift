import Foundation
import OmnigentCoreFFI
public import OmnigentWorkspaceUI

/// First-load states for a host that stopped answering or returned recently.
nonisolated public enum PullRequestHostRecovery: Equatable, Sendable {
  /// Keep the initial loading indicator through a transient failure.
  case waiting
  /// More than one read failed and the watcher is reconnecting.
  case reconnecting
  /// Several consecutive reads failed. The user can explicitly check again.
  case unreachable(returned: Bool)
  /// The host answered again, but its repository check has timed out or is still starting.
  case repository
}

extension SessionPanelStore {
  /// The session's live host signal, when the server reports one.
  public var reportedHostAvailability: SessionHostAvailability { hostAvailability() }

  /// Records only an actual offline-to-online transition, including across repeated observations.
  @discardableResult public func observeHostAvailability(_ availability: SessionHostAvailability)
    -> Bool
  {
    guard availability != .unknown else { return false }
    let returned = lastHostAvailability == .offline && availability == .online
    lastHostAvailability = availability
    if returned { hostReturnedAt = .now }
    return returned
  }

  func observeHostRead(_ result: CreationLoad<PullRequestInfo>) {
    guard usesHostPullRequests else { return }
    if let error = result.error, error.isHostOffline || error.isConnectivityProblem {
      failedHostReads += 1
      return
    }
    if failedHostReads > 0, result.value != nil { hostReturnedAt = .now }
    failedHostReads = 0
  }

  /// A brief network interruption keeps the last successful PR on screen quietly.
  public var showsLastLoadedHostDetail: Bool { detailRefreshError != nil && failedHostReads >= 2 }

  /// Whether the PR detail needs a reconnect, retry, or repository startup state.
  public var hostRecovery: PullRequestHostRecovery? {
    guard usesHostPullRequests, detail.value?.pullRequest == nil else { return nil }
    let recent = hostReturnedAt.map { Date.now.timeIntervalSince($0) < 60 } ?? false
    switch failedHostReads {
    case 1: return .waiting
    case 2: return .reconnecting
    case 3...: return .unreachable(returned: recent)
    default: break
    }
    guard recent, let info = detail.value, info.provider == "github",
      case .repositoryUnresolved = info.availability, !info.accounts.isEmpty
    else { return nil }
    let checks = info.accounts.map(\.state)
    return checks.contains("success") || checks.allSatisfy { $0 == "timeout" } ? .repository : nil
  }
}
