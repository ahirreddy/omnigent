import SwiftUI

/// Browsing actions for the tree's current location and selected session owner.
struct FileTreeFolderMenu: View {
  let model: FileTreeModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let chooseFolder: () -> Void

  var body: some View {
    Menu {
      if let active = model.activePath {
        Button("Reveal Active File in Tree", systemImage: "scope") {
          Task { await model.reveal(active) }
        }
        let folder = WorkspacePaths.directory(of: active)
        Button("Show Active File’s Folder as Tree Root", systemImage: "folder") {
          Task { await model.showFolder(folder) }
        }
        .disabled(model.root == folder)
      }
      if source.canBrowseHost {
        Button("Go to Folder…", systemImage: "folder", action: chooseFolder)
      }
      if let parent = model.parentFolder {
        Button("Go to Parent Folder", systemImage: "arrow.up") {
          Task { await model.showFolder(parent) }
        }
      }
      if !model.root.isEmpty {
        Button("Back to Working Folder", systemImage: "folder") {
          Task { await model.showFolder("") }
        }
      }
      if let root = source.absoluteLocation(of: model.root) {
        Button("Copy Folder Path") { WorkspacePlatform.copy(root) }
        if let reveal = actions.reveal {
          Button("Reveal in \(WorkspacePlatform.fileManagerName)") { reveal(root) }
        }
        if let open = actions.openExternally {
          Button("Open in Editor") { open(root) }
        }
      }
    } label: {
      Image(systemName: "folder")
    }
    .menuIndicator(.hidden)
    .fixedSize()
    .help(source.absoluteLocation(of: model.root) ?? "Folder actions")
    .accessibilityLabel("Folder actions")
    .accessibilityIdentifier("workspace.tree.folder")
  }
}

struct FileTreeEntryMenu: View {
  let entry: WorkspaceEntry
  let model: FileTreeModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions

  var body: some View {
    if entry.kind.isDirectory {
      Button("Show Folder as Tree Root", systemImage: "folder") {
        Task { await model.showFolder(entry.path) }
      }
    }
    PathMenu(
      path: entry.path, source: source, actions: actions,
      isFile: !entry.kind.isDirectory)
  }
}
