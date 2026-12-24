import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import QuickLook
  import UIKit
#endif

// MARK: - Workspace Actions

/// The workspace panel's host hooks: Download on the Mac, Reveal in Finder and Open in Editor
/// when the session's folder is on this Mac, Share and Quick Look on iPhone and iPad (downloads
/// read the whole file through the workspace, wherever the session runs), and the
/// conversation's Markdown for file previews.
enum WorkspaceActionsAdapter {
  #if os(macOS)
    /// Opens a file in its default app, or says it couldn't.
    static func openExternally(
      _ path: String, open: (URL) -> Bool = { NSWorkspace.shared.open($0) },
      report: @MainActor (String) -> Void
    ) {
      if !open(URL(fileURLWithPath: path)) { report("Could not open \(path).") }
    }
  #endif

  /// The hooks for `workspace`.
  /// - Parameters:
  ///   - workspace: The session's workspace.
  ///   - mention: Inserts a path reference into the composer.
  ///   - report: Shows a failure to open a path.
  /// - Returns: The hooks.
  static func actions(
    _ workspace: WorkspaceBrowserModel, mention: ((String) -> Void)?,
    report: @escaping @MainActor (String) -> Void
  ) -> WorkspaceActions {
    var actions = WorkspaceActions(mention: mention)
    #if os(macOS)
      // Download reads through the workspace, so it works wherever the session runs.
      let source = workspace.source
      actions.download = { path in
        Task { await WorkspaceFileSaver.save(path, from: source, report: report) }
      }
      // A remote host's paths mean nothing here; only a folder this Mac can see is offered.
      guard let root = workspace.source.absoluteLocation(of: ""), isLocalFolder(root) else {
        return actions
      }
      actions.reveal = { path in
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
      }
      actions.openExternally = { openExternally($0, report: report) }
    #else
      let source = workspace.source
      actions.share = { path in
        Task {
          await WorkspaceFilePresenter.present(path, from: source, as: .share, report: report)
        }
      }
      actions.quickLook = { path in
        Task {
          await WorkspaceFilePresenter.present(path, from: source, as: .quickLook, report: report)
        }
      }
    #endif
    return actions
  }

  /// Whether `path` is a folder on this machine.
  static func isLocalFolder(_ path: String) -> Bool {
    do {
      return try URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey])
        .isDirectory == true
    } catch {
      // No such folder here: the session runs on another machine.
      return false
    }
  }

  /// The file viewer's Markdown preview, in the transcript's Markdown style.
  static let markdownRenderer = WorkspaceMarkdownRenderer(
    id: "transcript", preparePreview: WorkspaceMarkdownPreviews.cachedPreview,
    renderMatches: { MarkdownView($0, highlighting: $1).makeView(in: $2) },
    render: { MarkdownView($0).makeView(in: $1) })
}

// MARK: - Workspace Review

/// The file viewer's agent actions on the composer.
enum WorkspaceReviewAdapter {
  /// "Ask About This": attaches the span's lines and quotes its text in the draft, as the
  /// transcript's Reply quotes a selection.
  /// - Parameters:
  ///   - span: The selected lines.
  ///   - composer: The conversation's composer.
  static func ask(_ span: FileTextSpan, _ composer: ComposerStore) {
    composer.addMention(span.reference)
    composer.quote(span.text)
  }
}

// MARK: - File Export

/// Copies a workspace file to a local file under its own name, so the share sheet and Quick Look
/// can open it. Each copy replaces the previous one: only one sheet shows at a time.
struct WorkspaceFileExport {
  /// Why a file was not copied.
  enum Failure: Error, Equatable, CustomStringConvertible {
    /// The server returned only part of the file.
    case truncated(name: String)
    /// The local copy could not be written.
    case write(name: String, reason: String)

    var description: String {
      switch self {
      case .truncated(let name):
        "\(name) is larger than the server returns in one read, so it cannot be exported whole."
      case .write(let name, let reason):
        "\(name) could not be saved for sharing: \(reason)"
      }
    }
  }

  /// Where copies go.
  let directory: URL

  /// Copies under the app's temporary directory, which the system clears.
  static let temporary = Self(
    directory: FileManager.default.temporaryDirectory.appending(
      path: "WorkspaceFiles", directoryHint: .isDirectory))

  /// Writes `contents` to `<directory>/<unique folder>/<file name>`, removing earlier copies.
  /// - Parameter contents: The file.
  /// - Returns: The local file.
  /// - Throws: ``Failure``.
  func write(_ contents: WorkspaceFileContents) throws(Failure) -> URL {
    let name = try Self.completeName(for: contents)
    let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let file = folder.appending(path: name, directoryHint: .notDirectory)
    do {
      let manager = FileManager.default
      if manager.fileExists(atPath: directory.path(percentEncoded: false)) {
        try manager.removeItem(at: directory)
      }
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      try contents.data.write(to: file, options: .atomic)
    } catch {
      throw .write(name: name, reason: error.localizedDescription)
    }
    return file
  }

  /// The suggested name for exporting a complete file.
  static func completeName(for contents: WorkspaceFileContents) throws(Failure) -> String {
    let name = fileName(of: contents.path)
    guard !contents.truncated else { throw .truncated(name: name) }
    return name
  }

  /// The file's own name, or a stand-in when the path has none a file system accepts.
  /// - Parameter path: An environment-relative path.
  /// - Returns: The name.
  static func fileName(of path: String) -> String {
    let name = WorkspacePaths.name(of: path)
    return name.isEmpty || name == "." || name == ".." ? "file" : name
  }
}

// MARK: - File Presenter (iOS)

#if os(iOS)
  /// Copies a workspace file locally, then presents the share sheet or Quick Look from the
  /// foreground window's view controller.
  enum WorkspaceFilePresenter {
    /// What to show once the file is local.
    enum Presentation {
      case share
      case quickLook
    }

    /// The Quick Look controller's data source; the controller holds it weakly.
    private static var previewSource: PreviewSource?

    /// Reads `path` and presents it.
    /// - Parameters:
    ///   - path: The environment-relative file.
    ///   - source: The session's workspace.
    ///   - presentation: Share sheet or Quick Look.
    ///   - report: Shows a failure.
    static func present(
      _ path: String, from source: any WorkspaceDataSource, as presentation: Presentation,
      report: @escaping @MainActor (String) -> Void
    ) async {
      let file: URL
      do {
        file = try WorkspaceFileExport.temporary.write(try await source.download(path))
      } catch let failure as WorkspaceFailure {
        report(failure.message)
        return
      } catch {
        report(String(describing: error))
        return
      }
      guard let presenter = topViewController() else {
        report("No window is showing to share \(WorkspacePaths.name(of: path)) from.")
        return
      }
      let controller: UIViewController
      switch presentation {
      case .share:
        controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      case .quickLook:
        let preview = QLPreviewController()
        let dataSource = PreviewSource(file: file)
        previewSource = dataSource
        preview.dataSource = dataSource
        controller = preview
      }
      if let popover = controller.popoverPresentationController {
        // iPad: anchored to the window's centre, since the menu that asked is gone.
        let bounds = presenter.view.bounds
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
      }
      presenter.present(controller, animated: true)
    }

    /// The front-most view controller of the foreground window.
    private static func topViewController() -> UIViewController? {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      let scene =
        scenes.first { $0.activationState == .foregroundActive }
        ?? scenes.first { $0.activationState == .foregroundInactive }
      var top = scene?.keyWindow?.rootViewController
      while let presented = top?.presentedViewController, !presented.isBeingDismissed {
        top = presented
      }
      return top
    }

    /// One file for Quick Look.
    private final class PreviewSource: NSObject, QLPreviewControllerDataSource {
      let file: URL

      init(file: URL) {
        self.file = file
      }

      nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

      nonisolated func previewController(
        _ controller: QLPreviewController, previewItemAt index: Int
      ) -> any QLPreviewItem {
        // QLPreviewItem is an Objective-C protocol that only NSURL adopts.
        file as NSURL  // swiftlint:disable:this legacy_objc_type
      }
    }
  }
#endif

// MARK: - File Saver (macOS)

#if os(macOS)
  /// Saves a workspace file where the person picks, as the web's Download does: the save panel
  /// asks where under the file's own name, then the whole file is downloaded there, wherever the
  /// session runs.
  @MainActor
  enum WorkspaceFileSaver {
    /// Asks where to save `path`, then downloads it there.
    /// - Parameters:
    ///   - path: The environment-relative file.
    ///   - source: The session's workspace.
    ///   - report: Shows a failure.
    static func save(
      _ path: String, from source: any WorkspaceDataSource,
      report: @escaping @MainActor (String) -> Void
    ) async {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = WorkspaceFileExport.fileName(of: path)
      panel.canCreateDirectories = true
      panel.allowsOtherFileTypes = true
      guard await choose(panel) == .OK, let destination = panel.url else { return }
      await download(path, from: source, to: destination, report: report)
    }

    /// Downloads `path` to `destination`, replacing what is there.
    /// - Parameters:
    ///   - path: The environment-relative file.
    ///   - source: The session's workspace.
    ///   - destination: The local file.
    ///   - report: Shows a failure.
    static func download(
      _ path: String, from source: any WorkspaceDataSource, to destination: URL,
      report: @MainActor (String) -> Void
    ) async {
      let name = WorkspaceFileExport.fileName(of: path)
      let contents: WorkspaceFileContents
      do {
        contents = try await source.download(path)
      } catch {
        report("\(name) could not be downloaded: \(error.message)")
        return
      }
      do {
        try contents.data.write(to: destination, options: .atomic)
      } catch {
        report("\(name) could not be saved: \(error.localizedDescription)")
      }
    }

    /// Shows `panel` on the key window, or on its own without one.
    private static func choose(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
      await withCheckedContinuation { continuation in
        if let window = NSApplication.shared.keyWindow {
          panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        } else {
          panel.begin { continuation.resume(returning: $0) }
        }
      }
    }
  }
#endif
