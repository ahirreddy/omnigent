public import Foundation
import OmnigentCoreFFI
public import OmnigentWorkspaceUI

/// Read-only previews for transcripts and the workspace viewer.
extension WorkspaceStore {
  /// Reads a chat image through the scope the session's server enforces.
  public func readChatImage(_ path: String) async throws(WorkspaceFailure) -> Data {
    try await call {
      try await core.readChatImage(sessionId: sessionID, environmentId: environmentID, path: path)
    }
  }

  /// The table of a data file's unsaved text, as the core parses it.
  /// - Parameters:
  ///   - text: The edited text.
  ///   - path: The file.
  /// - Returns: The table, or `nil` without rows.
  public func dataTable(_ text: String, path: String) -> DataTablePreview? {
    workspaceDataTable(text: text, path: path).map(WorkspaceMapping.dataTable)
  }
}
