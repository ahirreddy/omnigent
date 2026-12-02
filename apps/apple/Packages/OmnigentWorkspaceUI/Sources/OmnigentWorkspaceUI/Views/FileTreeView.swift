public import SwiftUI

/// The lazily loaded file tree. Directories read their first page when expanded; long
/// directories end in a "Load more" row. Keyboard: up and down select, right expands or steps
/// in, left collapses or steps out, return opens, and the context menu copies or reveals paths.
public struct FileTreeView: View {
  @Bindable private var model: FileTreeModel
  private let source: any WorkspaceDataSource
  private let actions: WorkspaceActions
  private let sandbox: WorkspaceListSandbox
  private let openFile: ((WorkspaceEntry) -> Void)?

  /// A tree.
  /// - Parameters:
  ///   - model: The tree state.
  ///   - source: Used for absolute paths in the context menu.
  ///   - actions: Host hooks for reveal, open and mention.
  ///   - sandbox: Whether the session sandbox can serve reads.
  ///   - openFile: Chooses a file in the current tab, when browsing beside a document.
  public init(
    model: FileTreeModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
    sandbox: WorkspaceListSandbox = .available, openFile: ((WorkspaceEntry) -> Void)? = nil
  ) {
    self.model = model
    self.source = source
    self.actions = actions
    self.sandbox = sandbox
    self.openFile = openFile
  }

  /// The view.
  public var body: some View {
    VStack(spacing: 0) {
      FileTreeToolbar(model: model, source: source, actions: actions)
      Divider()
      if sandbox.showsHint(loaded: model.hasLoadedRoot, failure: model.rootFailure) {
        sandbox.hint
      } else if let failure = model.rootFailure {
        FailureView(failure: failure) { Task { await model.retry(model.root) } }
      } else {
        rows
      }
    }
    .modifier(
      WorkspaceListLoad(sandbox: sandbox) { resumed in
        if resumed || model.rootFailure?.kind == .runnerOffline {
          await model.retry(model.root)
        } else {
          await model.loadRoot()
        }
      }
    )
    .task { await source.prepareFolderNavigation() }
    .onChange(of: source.canBrowseHost) { _, owner in
      if !owner { Task { await model.dismissHostFolders() } }
    }
  }

  @ViewBuilder private var rows: some View {
    #if os(macOS)
      MacFileTreeTable(model: model, source: source, actions: actions, openFile: openFile)
    #else
      MobileFileTreeTable(model: model, source: source, actions: actions, openFile: openFile)
    #endif
  }
}

extension FileTreeModel.Row {
  var sizeLabel: String? {
    guard case .entry(let entry, _) = content, !entry.kind.isDirectory else { return nil }
    return entry.size?.formatted(.byteCount(style: .file))
  }
}

extension WorkspaceEntry {
  func treeSymbol(expanded: Bool) -> String {
    switch kind {
    case .directory: expanded ? "folder.fill" : "folder"
    case .symlink: "arrow.triangle.turn.up.right.diamond"
    case .other, .unknown: "questionmark.square.dashed"
    case .file: FileIcons.symbol(forName: name)
    }
  }
}

/// SF Symbols for file names, display only.
public enum FileIcons {
  /// The symbol for a file called `name`.
  /// - Parameter name: The file name.
  /// - Returns: An SF Symbol name.
  public static func symbol(forName name: String) -> String {
    let lower = name.lowercased()
    let ext = lower.split(separator: ".").last.map(String.init) ?? ""
    switch ext {
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico", "svg": return "photo"
    case "md", "markdown", "txt", "rst": return "doc.text"
    case "json", "yaml", "yml", "toml", "plist", "xml": return "curlybraces"
    case "zip", "gz", "tar", "tgz", "xz": return "doc.zipper"
    case "pdf": return "doc.richtext"
    case "xlsx", "parquet": return "tablecells"
    default: return "chevron.left.forwardslash.chevron.right"
    }
  }
}

#Preview("File tree") {
  @Previewable @State var model = FileTreeModel(source: SampleWorkspaceDataSource())
  FileTreeView(model: model, source: SampleWorkspaceDataSource(), actions: .none)
    .frame(width: 300, height: 480)
}
