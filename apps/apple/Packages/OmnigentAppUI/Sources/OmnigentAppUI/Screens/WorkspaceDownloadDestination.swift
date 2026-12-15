import Foundation
import OmnigentPlatform
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The current inspector owns its views. These references don't keep a closed panel alive.
final class WorkspacePanelViews {
  weak var files: WorkspaceDownloadDestination?
  weak var changes: WorkspaceDownloadDestination?
  weak var search: WorkspaceDownloadDestination?
  weak var documents: WorkspaceDownloadDestination?
  weak var agents: NativeView?
}

/// Delay building a native tree or viewer until the user opens that tab.
final class WorkspaceDownloadDestination: NativeSlot {
  private var show: (() -> Void)?
  private weak var source: WorkspaceBrowserModel?
  #if os(iOS)
    private var download: Task<Void, Never>?
    deinit { download?.cancel() }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in
      if attached { self?.show?() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  struct Source {
    let workspace: WorkspaceBrowserModel
    let actions: WorkspaceActions
    let report: @MainActor (String) -> Void
  }

  static func panel<Screen: WorkspaceScreen>(
    _ source: Source, in context: NativeViewContext,
    reusing existing: WorkspaceDownloadDestination?,
    content: (WorkspaceActions) -> Screen
  ) -> WorkspaceDownloadDestination {
    let workspace = source.workspace
    let host = existing?.source === workspace ? existing ?? Self(frame: .zero) : Self(frame: .zero)
    host.source = workspace
    var local = source.actions
    #if os(iOS)
      local.download = { [weak host, report = source.report] path in
        host?.prepare(workspace, path: path, report: report)
      }
    #endif
    let screen = content(local)
    host.show = { [weak host] in
      guard let host else { return }
      var context = context
      context.presentationAnchor = host
      if let current = host.content {
        screen.update(current, in: context)
      } else {
        host.content = screen.makeView(in: context)
      }
    }
    if host.contentIsAttached { host.show?() }
    return host
  }

  #if os(iOS)
    private func prepare(
      _ workspace: WorkspaceBrowserModel, path: String,
      report: @escaping @MainActor (String) -> Void
    ) {
      download?.cancel()
      download = Task { [weak self] in
        do {
          let file = try await workspace.source.download(path)
          guard !Task.isCancelled, let self, self.window != nil else { return }
          try self.exportDocument(file.data, filename: WorkspaceFileExport.completeName(for: file))
        } catch {
          guard !Task.isCancelled else { return }
          report((error as? WorkspaceFailure)?.message ?? String(describing: error))
        }
      }
    }
  #endif
}
