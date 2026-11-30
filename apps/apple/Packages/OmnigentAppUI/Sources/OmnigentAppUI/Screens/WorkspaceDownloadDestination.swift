import Foundation
import OmnigentWorkspaceUI
import SwiftUI
import UniformTypeIdentifiers

/// Keeps the Files picker in the window and workspace that requested the download.
struct WorkspaceDownloadDestination<Content: View>: View {
  let workspace: WorkspaceBrowserModel
  let actions: WorkspaceActions
  let report: @MainActor (String) -> Void
  @ViewBuilder let content: (WorkspaceActions) -> Content

  static func panel(
    _ workspace: WorkspaceBrowserModel, actions: WorkspaceActions,
    report: @escaping @MainActor (String) -> Void,
    @ViewBuilder content: @escaping (WorkspaceActions) -> Content
  ) -> AnyView {
    #if os(iOS)
      AnyView(
        Self(workspace: workspace, actions: actions, report: report, content: content).id(
          ObjectIdentifier(workspace)))
    #else
      AnyView(content(actions))
    #endif
  }

  #if os(iOS)
    @State private var requestedPath: String?
    @State private var bytes: Data?
    @State private var filename = ""
    @State private var saving = false

    var body: some View {
      var local = actions
      local.download = { requestedPath = $0 }
      return content(local)
        .task(id: requestedPath) { await prepare() }
        .fileExporter(
          isPresented: $saving, item: bytes, contentTypes: [.data], defaultFilename: filename
        ) { result in
          if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
            report(error.localizedDescription)
          }
          clear()
        } onCancellation: {
          clear()
        }
    }

    private func prepare() async {
      guard let path = requestedPath else { return }
      do {
        let file = try await workspace.source.download(path)
        guard !Task.isCancelled else { return }
        filename = try WorkspaceFileExport.completeName(for: file)
        bytes = file.data
        saving = true
      } catch {
        guard !Task.isCancelled else { return }
        report((error as? WorkspaceFailure)?.message ?? String(describing: error))
        clear()
      }
    }

    private func clear() {
      requestedPath = nil
      bytes = nil
    }
  #else
    var body: some View { content(actions) }
  #endif
}
