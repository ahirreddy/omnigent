import SwiftUI

/// The tree's header, as the web's Files panel: a workspace-wide file search with include and
/// exclude globs, the sort order, show hidden files, refresh, and the working folder's path
/// actions.
struct FileTreeToolbar: View {
  @Bindable var model: FileTreeModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  @State private var isRefreshing = false
  @State private var choosingFolder = false
  @State private var folderPath = ""
  #if os(macOS)
    @FocusState private var folderFocused: Bool
  #endif

  var body: some View {
    #if os(iOS)
      MobileFileTreeToolbar(
        model: model, root: model.root, showsFilters: model.showsSearchFilters,
        folderMenu: folderMenu, folderDraft: choosingFolder ? folderPath : nil,
        isRefreshing: isRefreshing, refresh: refresh, openFolder: openFolder,
        cancelFolder: { choosingFolder = false }
      )
      .fixedSize(horizontal: false, vertical: true)
    #else
      macToolbar
    #endif
  }

  #if os(macOS)
    private var macToolbar: some View {
      VStack(spacing: 4) {
        if !model.root.isEmpty {
          Text(model.root).font(.caption).lineLimit(1).truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        buttons
        if choosingFolder {
          HStack {
            TextField("Folder path", text: $folderPath).focused($folderFocused)
              .onSubmit { openFolder(folderPath) }
              .onAppear { folderFocused = true }
            Button("Open") { openFolder(folderPath) }
            Button("Cancel") { choosingFolder = false }
          }
        }
        if model.showsSearchFilters {
          TextField("Files to include, e.g. src/**, *.ts", text: $model.include)
            .accessibilityIdentifier("workspace.tree.include")
          TextField("Files to exclude, e.g. **/test/**", text: $model.exclude)
            .accessibilityIdentifier("workspace.tree.exclude")
        }
      }
      .textFieldStyle(.roundedBorder)
      .controlSize(.small)
      .autocorrectionDisabled()
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
    }

    private var buttons: some View {
      HStack(spacing: 4) {
        MacFileTreeControls(model: model, isRefreshing: isRefreshing, refresh: refresh)
        if folderMenu.isAvailable { folderMenu }
      }
      .buttonStyle(.borderless)
    }

  #endif

  private var folderMenu: FileTreeFolderMenu {
    FileTreeFolderMenu(model: model, source: source, actions: actions) {
      folderPath =
        source.absoluteLocation(of: model.root)
        ?? (model.root.isEmpty ? source.workingFolder ?? "" : model.root)
      choosingFolder = true
    }
  }

  private func openFolder(_ path: String) {
    choosingFolder = false
    Task { await model.showFolder(path) }
  }

  private func refresh() {
    guard !isRefreshing else { return }
    isRefreshing = true
    Task {
      await model.refresh()
      isRefreshing = false
    }
  }

}
