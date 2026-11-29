import SwiftUI

/// Each segment opens a tree of its siblings, with file selections staying in this tab.
struct WorkspaceFileBreadcrumbs: View {
  let browser: WorkspaceBrowserModel
  let path: String
  @State private var selected: String?

  static func segments(_ path: String) -> [String] {
    var prefix = path.hasPrefix("/") ? "/" : ""
    return path.split(separator: "/").map { name in
      prefix = prefix.isEmpty || prefix == "/" ? prefix + name : "\(prefix)/\(name)"
      return prefix
    }
  }

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 3) {
        ForEach(Self.segments(path), id: \.self) { segment in
          if segment.contains("/") {
            Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
          }
          Button(WorkspacePaths.name(of: segment)) { selected = segment }
            .buttonStyle(.plain)
            .help("Show items beside \(WorkspacePaths.name(of: segment))")
            .popover(
              isPresented: Binding(get: { selected == segment }, set: { if !$0 { selected = nil } })
            ) {
              BreadcrumbTree(browser: browser, segment: segment) { selected = nil }
            }
            .contextMenu {
              Button(segment.hasPrefix("/") ? "Copy Path" : "Copy Relative Path") {
                WorkspacePlatform.copy(segment)
              }
              if segment != path && segment != browser.tree.root {
                Button("Show Folder as Tree Root") {
                  Task { await browser.tree.showFolder(segment) }
                }
              }
            }
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .scrollIndicators(.hidden)
    .defaultScrollAnchor(.trailing)
    .accessibilityLabel("File path")
    .onChange(of: path) { selected = nil }
  }
}

private struct BreadcrumbTree: View {
  let browser: WorkspaceBrowserModel
  let segment: String
  let dismiss: () -> Void
  @State private var tree: FileTreeModel

  init(browser: WorkspaceBrowserModel, segment: String, dismiss: @escaping () -> Void) {
    self.browser = browser
    self.segment = segment
    self.dismiss = dismiss
    _tree = State(
      initialValue: FileTreeModel(
        source: browser.source, root: WorkspacePaths.directory(of: segment)))
  }

  var body: some View {
    FileTreeView(model: tree, source: browser.source, actions: .none) { entry in
      dismiss()
      Task { await browser.chooseFile(entry.path) }
    }
    .task { await tree.reveal(segment) }
    .frame(minWidth: 265, idealWidth: 320, minHeight: 200, idealHeight: 360)
  }
}
