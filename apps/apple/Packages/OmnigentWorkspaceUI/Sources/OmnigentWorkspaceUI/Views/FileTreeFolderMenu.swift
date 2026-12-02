import SwiftUI

struct FileTreeToolbarCommand {
  let title: String
  var symbol: String?
  var enabled = true
  var selected = false
  let perform: () -> Void
}

/// Browsing actions for the tree's current location and selected session owner.
struct FileTreeFolderMenu: View {
  let model: FileTreeModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let chooseFolder: () -> Void

  var isAvailable: Bool {
    source.canBrowseHost || model.activePath != nil || !model.root.isEmpty
      || source.absoluteLocation(of: model.root) != nil
  }

  var items: [FileTreeToolbarCommand] {
    var items: [FileTreeToolbarCommand] = []
    if let active = model.activePath {
      items.append(
        .init(title: String(localized: "Reveal Active File in Tree"), symbol: "scope") {
          Task { await model.reveal(active) }
        })
      let folder = WorkspacePaths.directory(of: active)
      items.append(
        .init(
          title: String(localized: "Show Active File’s Folder as Tree Root"), symbol: "folder",
          enabled: model.root != folder
        ) {
          Task { await model.showFolder(folder) }
        })
    }
    if source.canBrowseHost {
      items.append(
        .init(title: String(localized: "Go to Folder…"), symbol: "folder", perform: chooseFolder))
    }
    if let parent = model.parentFolder {
      items.append(
        .init(title: String(localized: "Go to Parent Folder"), symbol: "arrow.up") {
          Task { await model.showFolder(parent) }
        })
    }
    if !model.root.isEmpty {
      items.append(
        .init(title: String(localized: "Back to Working Folder"), symbol: "folder") {
          Task { await model.showFolder("") }
        })
    }
    if let root = source.absoluteLocation(of: model.root) {
      items.append(
        .init(title: String(localized: "Copy Folder Path")) { WorkspacePlatform.copy(root) })
      if let reveal = actions.reveal {
        items.append(
          .init(title: String(localized: "Reveal in \(WorkspacePlatform.fileManagerName)")) {
            reveal(root)
          })
      }
      if let open = actions.openExternally {
        items.append(.init(title: String(localized: "Open in Editor")) { open(root) })
      }
    }
    return items
  }

  var body: some View {
    Menu {
      ForEach(items, id: \.title) { item in
        Button(action: item.perform) {
          if let symbol = item.symbol {
            Label(item.title, systemImage: symbol)
          } else {
            Text(item.title)
          }
        }
        .disabled(!item.enabled)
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
