import Foundation
import OmnigentCoreFFI
public import OmnigentWorkspaceUI

extension WorkspaceMapping {
  static func changes(_ list: WorkspaceChanges) -> OmnigentWorkspaceUI.ChangesList {
    return OmnigentWorkspaceUI.ChangesList(
      files: list.files.map { file in
        OmnigentWorkspaceUI.ChangedFile(
          path: file.path, status: Self.status(file.status),
          linesAdded: file.linesAdded,
          linesRemoved: file.linesRemoved, modifiedAt: Self.date(file.modifiedAt))
      },
      totals: OmnigentWorkspaceUI.ChangeTotals(
        created: list.totals.created, modified: list.totals.modified,
        deleted: list.totals.deleted, linesAdded: list.totals.linesAdded,
        linesRemoved: list.totals.linesRemoved),
      hasMore: list.hasMore)
  }

}

extension WorkspaceStore {
  /// Preferences belong to the server, account, session and environment.
  public var comparisonPreferenceKey: String? {
    guard let comparisonServer else { return nil }
    let parts = [
      comparisonServer, viewerID() ?? "", sessionID, environmentID, environment?.root ?? "",
    ]
    return "workspace.gitComparison." + parts.map { "\($0.utf8.count).\($0)" }.joined()
  }

  /// Methods granted to this viewer for the host workspace.
  public func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures
  {
    guard environmentID == "default" else { return .init() }
    let result = try await call {
      try await core.workspaceComparisonCapabilities(sessionId: sessionID)
    }
    return .init(
      branchPoint: result.branchPoint, revisions: result.revisions, refs: result.suggestions.refs,
      commits: result.suggestions.commits)
  }

  /// List and read the committed objects named in this specific snapshot.
  public func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  {
    let listing = try await call {
      try await core.workspaceComparisonListing(
        sessionId: sessionID, base: choice.base, head: choice.head)
    }
    return WorkspaceComparisonResult(
      files: WorkspaceMapping.changes(listing.changedFiles()),
      title: listing.comparisonTitle(), workingCopy: listing.workingCopyHead()
    ) { path throws(WorkspaceFailure) in
      let diff = try await self.call {
        try await self.core.workspaceComparisonDiff(
          sessionId: self.sessionID, listing: listing, path: path)
      }
      return WorkspaceMapping.fileDiff(diff)
    }
  }

  /// Suggestions requested when the revision picker opens.
  public func revisionSuggestions(commits: Bool) async throws(WorkspaceFailure)
    -> [WorkspaceRevision]
  {
    let values = try await call {
      try await core.workspaceRevisionSuggestions(sessionId: sessionID, commits: commits)
    }
    return values.map { WorkspaceRevision(revision: $0.revision, subject: $0.subject) }
  }
}
