import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI
import SwiftUI

/// Workspace file links for a session's messages, over its workspace browser: folder listings,
/// image reads and recordings through the core; a click opens a file in the workspace viewer, or
/// shows a folder in the Files tree.
enum MarkdownLinksAdapter {
  /// Pages read per folder when checking that a cited file exists.
  static let maxListingPages = 20

  /// Links over `workspace`; `report` shows a failed recording download.
  static func links(
    _ workspace: WorkspaceBrowserModel, report: @escaping @MainActor (String) -> Void = { _ in }
  ) -> WorkspaceFileLinks {
    let source = workspace.source
    let store = source as? WorkspaceStore
    let readFamilyImage: (@MainActor (String) async throws -> Data)?
    if let store {
      readFamilyImage = { path in try await store.readChatImage(path) }
    } else {
      readFamilyImage = nil
    }
    return WorkspaceFileLinks(
      root: { source.workingFolder },
      home: { store?.environment?.home },
      loadLocations: { await store?.loadEnvironment() },
      canBrowseHost: { source.canBrowseHost }, report: report,
      listFolder: { folder in try await listing(of: folder, source: source) },
      readImage: { path in
        if let store { return try await store.readChatImage(path) }
        guard case .image(_, let data) = try await source.readFile(path).preview else {
          throw WorkspaceImageError.notAnImage
        }
        return data
      },
      readFamilyImage: readFamilyImage,
      videoSource: source,
      downloadVideo: WorkspaceActionsAdapter.actions(workspace, mention: nil, report: report)
        .download,
      open: { [weak workspace] target in
        guard let workspace else { return }
        Task { await open(target, in: workspace) }
      })
  }

  /// Opens a file in the viewer, or shows a folder expanded and selected in the Files tree.
  static func open(_ target: WorkspaceFileTarget, in workspace: WorkspaceBrowserModel) async {
    guard target.isFolder else {
      await workspace.open(.file(path: target.path, line: target.line.map { UInt64($0) }))
      return
    }
    workspace.hideDocument()
    if workspace.tab != .files { workspace.tab = .files }
    await workspace.tree.reveal(target.path, expandingFolder: true)
  }

  /// The files and subfolders of `folder`, across its pages.
  static func listing(of folder: String, source: any WorkspaceDataSource) async throws
    -> WorkspaceFolderListing
  {
    var listing = WorkspaceFolderListing(files: [])
    var cursor: String?
    var pages = 0
    repeat {
      let page = try await source.listDirectory(folder, after: cursor)
      for entry in page.entries {
        if entry.kind == .directory {
          listing.folders.insert(entry.name)
        } else {
          listing.files.insert(entry.name)
        }
      }
      cursor = page.nextCursor
      pages += 1
    } while cursor != nil && pages < maxListingPages
    listing.isComplete = cursor == nil
    return listing
  }
}

/// A conversation's message media: workspace file links and uploaded image previews.
struct MessageMediaEnvironment: ViewModifier {
  let workspace: WorkspaceBrowserModel?
  let viewer: WorkspaceBrowserModel?
  let conversation: ConversationStore
  let report: @MainActor (String) -> Void
  @State private var fileLinks: WorkspaceFileLinks?
  @State private var imageLinks: WorkspaceFileLinks?
  @State private var previews: (owner: ObjectIdentifier, reader: AttachmentPreviews)?

  func body(content: Content) -> some View {
    content
      .environment(\.workspaceFileLinks, fileLinks)
      .environment(\.workspaceImageLinks, imageLinks)
      .environment(
        \.attachmentPreviews,
        previews?.owner == ObjectIdentifier(conversation) ? previews?.reader : nil
      )
      .task(id: [workspace, viewer].map { $0.map(ObjectIdentifier.init) }) {
        imageLinks = workspace.map { MarkdownLinksAdapter.links($0, report: report) }
        if let viewer, viewer !== workspace {
          fileLinks = MarkdownLinksAdapter.links(viewer, report: report)
        } else {
          fileLinks = imageLinks
        }
      }
      .task(id: ObjectIdentifier(conversation)) {
        previews?.reader.invalidate()
        let reader = AttachmentPreviews { [conversation] reference in
          try await conversation.attachmentPreview(reference: reference)
        }
        previews = (ObjectIdentifier(conversation), reader)
      }
      .onDisappear {
        previews?.reader.invalidate()
        previews = nil
      }
  }
}
