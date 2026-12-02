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
  @FocusState private var folderFocused: Bool

  var body: some View {
    VStack(spacing: 4) {
      if !model.root.isEmpty {
        Text(model.root).font(.caption).lineLimit(1).truncationMode(.head)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      buttons
      if choosingFolder {
        HStack {
          TextField("Folder path", text: $folderPath).focused($folderFocused)
            .onSubmit(openFolder)
            .onAppear { folderFocused = true }
          Button("Open", action: openFolder)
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

  private func openFolder() {
    choosingFolder = false
    Task { await model.showFolder(folderPath) }
  }

  private func refresh() {
    isRefreshing = true
    Task {
      await model.refresh()
      isRefreshing = false
    }
  }

  private var buttons: some View {
    HStack(spacing: 4) {
      #if os(macOS)
        MacFileTreeControls(model: model, isRefreshing: isRefreshing, refresh: refresh)
      #else
        TextField("Find files by name", text: $model.filter)
          .onSubmit { Task { await model.searchNow() } }
          .accessibilityIdentifier("workspace.tree.filter")
        Button {
          model.showsSearchFilters.toggle()
        } label: {
          Image(systemName: "line.3.horizontal.decrease.circle")
            .symbolVariant(model.showsSearchFilters ? .fill : .none)
        }
        .help(model.showsSearchFilters ? "Hide search filters" : "Show search filters")
        .accessibilityLabel("Search filters")
        .accessibilityIdentifier("workspace.tree.searchFilters")
        Menu {
          Picker("Sort Files", selection: $model.sort) {
            ForEach(FileTreeSort.allCases) { sort in
              Label(sort.title, systemImage: sort.symbol).tag(sort)
            }
          }
          .pickerStyle(.inline)
        } label: {
          Image(systemName: "arrow.up.arrow.down")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort files: \(model.sort.title)")
        .accessibilityLabel("Sort files: \(model.sort.title)")
        .accessibilityIdentifier("workspace.tree.sort")
        Button {
          model.showsHidden.toggle()
        } label: {
          Image(systemName: model.showsHidden ? "eye.slash" : "eye")
        }
        .help(model.showsHidden ? "Hide hidden files" : "Show hidden files")
        .accessibilityLabel(model.showsHidden ? "Hide hidden files" : "Show hidden files")
        .accessibilityIdentifier("workspace.tree.hidden")
        Button {
          refresh()
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .disabled(isRefreshing)
        .help("Refresh files")
        .accessibilityLabel("Refresh files")
        .accessibilityIdentifier("workspace.tree.refresh")
      #endif
      if source.canBrowseHost || model.activePath != nil || !model.root.isEmpty
        || source.absoluteLocation(of: model.root) != nil
      {
        FileTreeFolderMenu(model: model, source: source, actions: actions) {
          folderPath =
            source.absoluteLocation(of: model.root)
            ?? (model.root.isEmpty ? source.workingFolder ?? "" : model.root)
          choosingFolder = true
        }
      }
    }
    .buttonStyle(.borderless)
  }

}
