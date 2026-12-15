import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The lazily loaded file tree. Directories read their first page when expanded; long
/// directories end in a "Load more" row. Keyboard: up and down select, right expands or steps
/// in, left collapses or steps out, return opens, and the context menu copies or reveals paths.
public struct FileTreeView: WorkspaceScreen {
  fileprivate let model: FileTreeModel
  fileprivate let source: any WorkspaceDataSource
  fileprivate let actions: WorkspaceActions
  fileprivate let sandbox: WorkspaceListSandbox
  fileprivate let openFile: ((WorkspaceEntry) -> Void)?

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

  /// Creates the native file tree.
  public func makeView() -> NativeView {
    let pane = FileTreePane(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing file tree in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? FileTreePane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class FileTreePane: WorkspaceSurface {
  private let status = WorkspaceStatus(frame: .zero)
  private let load = WorkspaceListLoader()
  private var preparation: Task<Void, Never>?
  private var refreshTask: Task<Void, Never>?
  private var folderDraft: String?
  private weak var configured: FileTreeModel?
  private var couldBrowse = false
  private var visible = false
  private var listing = false

  #if os(macOS)
    private let toolbar = MacFileTreeToolbar(frame: .zero)
    private let divider = NSBox()
    private let table = MacFileTreeTable.Coordinator()
  #else
    private let toolbar = MobileFileTreeControls()
    private let divider = UIView()
    private let table = MobileFileTreeController(style: .plain)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      divider.boxType = .separator
    #else
      divider.backgroundColor = .separator
    #endif
    addSubview(toolbar)
    addSubview(divider)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func attached(_ visible: Bool) {
    self.visible = visible
    if visible {
      refresh()
    } else {
      load.cancel()
      preparation?.cancel()
      preparation = nil
      #if os(iOS)
        detach(table)
      #endif
    }
  }

  func show(_ tree: FileTreeView) {
    let model = tree.model
    if configured !== model {
      configured = model
      preparation?.cancel()
      preparation = nil
      refreshTask?.cancel()
      refreshTask = nil
      folderDraft = nil
      couldBrowse = false
    }
    if visible { loadIfNeeded(tree) }
    if couldBrowse && !tree.source.canBrowseHost {
      folderDraft = nil
      Task { await model.dismissHostFolders() }
    }
    couldBrowse = tree.source.canBrowseHost
    showToolbar(tree)
    if tree.sandbox.showsHint(loaded: model.hasLoadedRoot, failure: model.rootFailure) {
      listing = false
      status.sandbox(tree.sandbox)
    } else if let failure = model.rootFailure {
      listing = false
      status.failure(failure) { Task { await model.retry(model.root) } }
    } else {
      listing = true
    }
    display(status, when: !listing)
    #if os(macOS)
      display(table.scroll, when: listing)
    #else
      if listing && visible { attach(table) } else { detach(table) }
    #endif
    if listing {
      table.update(
        .init(
          model: model, source: tree.source, actions: tree.actions, openFile: tree.openFile))
    }
  }

  private func loadIfNeeded(_ tree: FileTreeView) {
    if preparation == nil {
      preparation = Task { await tree.source.prepareFolderNavigation() }
    }
    let model = tree.model
    load.update(tree.sandbox, model: model) { resumed in
      if resumed || model.rootFailure?.kind == .runnerOffline {
        await model.retry(model.root)
      } else {
        await model.loadRoot()
      }
    }
  }

  private func showToolbar(_ tree: FileTreeView) {
    let model = tree.model
    let source = tree.source
    let menu = FileTreeFolderMenu(
      model: model, source: source, actions: tree.actions
    ) { [weak self] in
      self?.folderDraft =
        source.absoluteLocation(of: model.root)
        ?? (model.root.isEmpty ? source.workingFolder ?? "" : model.root)
      self?.refresh()
    }
    toolbar.show(
      FileTreeToolbar(
        model: model, root: model.root, showsFilters: model.showsSearchFilters, folderMenu: menu,
        folderDraft: folderDraft, isRefreshing: refreshTask != nil,
        refresh: { [weak self] in self?.refreshFiles(model) },
        openFolder: { [weak self] path in
          self?.closeFolder()
          Task { await model.showFolder(path) }
        }, cancelFolder: { [weak self] in self?.closeFolder() }),
      direction: context.layoutDirection)
  }

  private func closeFolder() {
    folderDraft = nil
    refresh()
  }

  private func refreshFiles(_ model: FileTreeModel) {
    guard refreshTask == nil else { return }
    refreshTask = Task { [weak self] in
      await model.refresh()
      guard self?.configured === model else { return }
      self?.refreshTask = nil
      self?.refresh()
    }
    refresh()
  }

  override func placeContents() {
    let width = bounds.width
    let height = min(toolbar.height(for: width), bounds.height)
    toolbar.place(x: 0, y: 0, width: width, height: height)
    divider.place(x: 0, y: height, width: width, height: 1)
    let region = CGRect(
      x: 0, y: height + 1, width: width, height: max(0, bounds.height - height - 1))
    if listing {
      #if os(macOS)
        table.scroll.place(in: region)
      #else
        table.view.place(in: region)
      #endif
    } else {
      status.place(in: region)
    }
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
