import Foundation
import OmnigentCoreFFI
public import OmnigentWorkspaceUI

extension WorkspaceStore {
  /// Reads the push location for the session's primary workspace.
  public func repositoryLink(for path: String) async -> RepositoryFileLink? {
    guard environmentID == "default",
      let link = try? await core.workspaceFileLink(sessionId: sessionID, path: path)
    else { return nil }
    switch link {
    case .available(let url): return URL(string: url).map(RepositoryFileLink.available)
    case .unavailable(let reason): return .unavailable(reason)
    }
  }
}
