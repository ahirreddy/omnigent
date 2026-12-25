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

enum WorkspaceActionsAdapter {
  static let markdownRenderer = WorkspaceMarkdownRenderer(
    id: "transcript", preparePreview: WorkspaceMarkdownPreviews.cachedPreview,
    renderMatches: { MarkdownView($0, highlighting: $1).makeView(in: $2) },
    render: { MarkdownView($0).makeView(in: $1) })
  static func openExternally(
    _ path: String,
    open: (URL) -> Bool = { OmnigentPlatform.ExternalURLOpener.openImmediately($0) },
    report: @MainActor (String) -> Void
  ) {
    if !open(URL(fileURLWithPath: path)) { report("Could not open \(path).") }
  }
  static func actions(
    _ workspace: WorkspaceBrowserModel, mention: ((String) -> Void)?,
    report: @escaping @MainActor (String) -> Void
  ) -> WorkspaceActions {
    var actions = WorkspaceActions(mention: mention)
    configurePlatformActions(&actions, source: workspace.source, report: report)
    return actions
  }
  static func isLocalFolder(_ path: String) -> Bool {
    (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
  }
}
enum WorkspaceReviewAdapter {
  static func ask(_ span: FileTextSpan, _ composer: ComposerStore) {
    composer.addMention(span.reference)
    composer.quote(span.text)
  }
}
struct WorkspaceFileExport {
  enum Failure: Error, Equatable, CustomStringConvertible {
    case truncated(name: String)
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
  let directory: URL
  static let temporary = Self(
    directory: FileManager.default.temporaryDirectory.appending(
      path: "WorkspaceFiles", directoryHint: .isDirectory))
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
    } catch { throw .write(name: name, reason: error.localizedDescription) }
    return file
  }
  static func completeName(for contents: WorkspaceFileContents) throws(Failure) -> String {
    let name = fileName(of: contents.path)
    guard !contents.truncated else { throw .truncated(name: name) }
    return name
  }
  static func fileName(of path: String) -> String {
    let name = WorkspacePaths.name(of: path)
    return name.isEmpty || name == "." || name == ".." ? "file" : name
  }
}
#if os(macOS)
  extension WorkspaceActionsAdapter {
    fileprivate static func configurePlatformActions(
      _ actions: inout WorkspaceActions, source: any WorkspaceDataSource,
      report: @escaping @MainActor (String) -> Void
    ) {
      actions.download = asyncAction {
        await WorkspaceFileSaver.save($0, from: source, report: report)
      }
      guard let root = source.absoluteLocation(of: ""), isLocalFolder(root) else { return }
      actions.reveal = {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)])
      }
      actions.openExternally = { openExternally($0, report: report) }
    }
  }
  @MainActor
  enum WorkspaceFileSaver {
    static func save(
      _ path: String, from source: any WorkspaceDataSource,
      report: @escaping @MainActor (String) -> Void
    ) async {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = WorkspaceFileExport.fileName(of: path)
      (panel.canCreateDirectories, panel.allowsOtherFileTypes) = (true, true)
      guard await choose(panel) == .OK, let destination = panel.url else { return }
      await download(path, from: source, to: destination, report: report)
    }
    static func download(
      _ path: String, from source: any WorkspaceDataSource, to destination: URL,
      report: @escaping @MainActor (String) -> Void
    ) async {
      let name = WorkspaceFileExport.fileName(of: path)
      let contents: WorkspaceFileContents
      do { contents = try await source.download(path) } catch {
        report("\(name) could not be downloaded: \(error.message)")
        return
      }
      do { try contents.data.write(to: destination, options: .atomic) } catch {
        report("\(name) could not be saved: \(error.localizedDescription)")
      }
    }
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
#else
  extension WorkspaceActionsAdapter {
    fileprivate static func configurePlatformActions(
      _ actions: inout WorkspaceActions, source: any WorkspaceDataSource,
      report: @escaping @MainActor (String) -> Void
    ) {
      actions.share = asyncAction {
        await WorkspaceFilePresenter.present($0, from: source, as: .share, report: report)
      }
      actions.quickLook = asyncAction {
        await WorkspaceFilePresenter.present($0, from: source, as: .quickLook, report: report)
      }
    }
  }
  enum WorkspaceFilePresenter {
    enum Presentation {
      case share
      case quickLook
    }
    private static var previewSource: PreviewSource?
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
        let bounds = presenter.view.bounds
        (popover.sourceView, popover.permittedArrowDirections) = (presenter.view, [])
        popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
      }
      presenter.present(controller, animated: true)
    }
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
    private final class PreviewSource: NSObject, QLPreviewControllerDataSource {
      let file: URL
      init(file: URL) { self.file = file }
      nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
      nonisolated func previewController(
        _ controller: QLPreviewController, previewItemAt index: Int
      ) -> any QLPreviewItem {
        file as NSURL  // swiftlint:disable:this legacy_objc_type
      }
    }
  }
#endif
