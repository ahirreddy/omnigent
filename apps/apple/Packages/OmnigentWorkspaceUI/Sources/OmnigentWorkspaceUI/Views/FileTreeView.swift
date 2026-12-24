import Foundation
public import OmnigentCoreFFI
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
    private let table = MacFileTreeTable.Coordinator()
  #else
    private let toolbar = MobileFileTreeControls()
    private let divider = UIView()
    private let table = MobileFileTreeController(style: .plain)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(toolbar)
    #if os(iOS)
      divider.backgroundColor = .separator
      addSubview(divider)
    #endif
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
    var top = height
    #if os(iOS)
      divider.place(x: 0, y: height, width: width, height: 1)
      top += 1
    #endif
    let region = CGRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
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

// MARK: - Toolbar

/// Folder actions, search filters and ordering for both file tree controllers.
struct FileTreeToolbar {
  let model: FileTreeModel
  let root: String
  let showsFilters: Bool
  let folderMenu: FileTreeFolderMenu
  let folderDraft: String?
  let isRefreshing: Bool
  let refresh: () -> Void
  let openFolder: (String) -> Void
  let cancelFolder: () -> Void
}

#if os(macOS)

  final class MacFileTreeToolbar: WorkspaceSurface {
    private let controls = FileTreeControlRow()
    private let root = WorkspaceLabel(style: .caption, lines: 1)
    private let folder = WorkspaceInput("Folder path", id: "workspace.tree.folderPath")
    private let open = WorkspaceButton("Open", id: "workspace.tree.openFolder")
    private let cancel = WorkspaceButton("Cancel", id: "workspace.tree.cancelFolder")
    private let include = WorkspaceInput(
      "Files to include, e.g. src/**, *.ts", id: "workspace.tree.include")
    private let exclude = WorkspaceInput(
      "Files to exclude, e.g. **/test/**", id: "workspace.tree.exclude")
    private var content: FileTreeToolbar?
    private var reverse = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      root.lineBreakMode = .byTruncatingHead
      root.identify("workspace.tree.root")
      folder.submitted = { [weak self] in self?.openPath() }
      folder.escaped = { [weak self] in self?.content?.cancelFolder() }
      open.invoke = { [weak self] in self?.openPath() }
      cancel.invoke = { [weak self] in self?.content?.cancelFolder() }
      include.changed = { [weak self] in self?.content?.model.include = $0 }
      exclude.changed = { [weak self] in self?.content?.model.exclude = $0 }
      addSubview(controls)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func openPath() { content?.openFolder(folder.value) }

    func show(_ next: FileTreeToolbar, direction: InterfaceDirection) {
      let focus = content?.folderDraft == nil && next.folderDraft != nil
      content = next
      reverse = direction == .rightToLeft
      root.align(reverse ? .right : .left)
      root.value = next.root
      display(root, when: !next.root.isEmpty)
      controls.show(
        next.model, isRefreshing: next.isRefreshing, refresh: next.refresh, rightToLeft: reverse,
        folder: next.folderMenu.isAvailable ? next.folderMenu : nil)
      for child in [folder, open, cancel] as [NSView] {
        display(child, when: next.folderDraft != nil)
      }
      if focus, let path = next.folderDraft {
        folder.value = path
        folder.focus()
      }
      display(include, when: next.showsFilters)
      display(exclude, when: next.showsFilters)
      include.value = next.model.include
      exclude.value = next.model.exclude
      needsLayout = true
    }

    func height(for width: CGFloat) -> CGFloat {
      guard let content else { return 0 }
      return controls.height(for: max(0, width - 16)) + 16
        + (content.root.isEmpty ? 0 : root.height(for: width - 16) + 4)
        + (content.showsFilters ? 52 : 0) + (content.folderDraft == nil ? 0 : 26)
    }

    override func placeContents() {
      guard let content else { return }
      let width = max(0, bounds.width - 16)
      var top: CGFloat = 8
      func place(_ view: NSView, _ left: CGFloat, _ span: CGFloat, height: CGFloat = 22) {
        view.place(
          x: 8 + (reverse ? width - left - span : left), y: top, width: span, height: height)
      }
      if !content.root.isEmpty {
        let height = root.height(for: width)
        place(root, 0, width, height: height)
        top += height + 4
      }
      let controlHeight = controls.height(for: width)
      place(controls, 0, width, height: controlHeight)
      top += controlHeight + 4
      if content.folderDraft != nil {
        let cancelWidth = min(cancel.intrinsicContentSize.width, width / 3)
        let openWidth = min(open.intrinsicContentSize.width, width / 3)
        let fieldWidth = max(0, width - cancelWidth - openWidth - 8)
        place(folder, 0, fieldWidth)
        place(open, fieldWidth + 4, openWidth)
        place(cancel, width - cancelWidth, cancelWidth)
        top += 26
      }
      if content.showsFilters {
        place(include, 0, width)
        top += 26
        place(exclude, 0, width)
      }
    }
  }
#else

  extension MobileFileTreeControls {
    func height(for width: CGFloat) -> CGFloat {
      height(
        width: width, root: !rootLabel.isHidden, folder: !path.isHidden, filters: !include.isHidden,
        folderMenu: !folder.isHidden)
    }
  }
#endif

// MARK: - Folder Menu

/// Browsing actions for the tree's current location and selected session owner.
@MainActor
struct FileTreeFolderMenu {
  let model: FileTreeModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let chooseFolder: @MainActor () -> Void

  var isAvailable: Bool {
    source.canBrowseHost || model.activePath != nil || !model.root.isEmpty
      || source.absoluteLocation(of: model.root) != nil
  }

  var items: [WorkspaceCommand] {
    var items: [WorkspaceCommand] = []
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
        .init(title: String(localized: "Copy Folder Path")) { Pasteboard.copy(root) })
      if let reveal = actions.reveal {
        items.append(
          .init(title: String(localized: "Reveal in \(PathMenu.fileManagerName)")) {
            reveal(root)
          })
      }
      if let open = actions.openExternally {
        items.append(.init(title: String(localized: "Open in Editor")) { open(root) })
      }
    }
    return items
  }
}

// MARK: - Status

/// The tree's non-entry rows share their labels and actions across both native lists.
struct FileTreeStatus: Equatable {
  enum Action {
    case more, retry

    var title: String {
      switch self {
      case .more: String(localized: "Load more")
      case .retry: String(localized: "Retry")
      }
    }

    func perform(in directory: String, model: FileTreeModel) async {
      switch self {
      case .more: await model.loadMore(directory)
      case .retry: await model.retry(directory)
      }
    }
  }

  var text = ""
  var symbol: String?
  var action: Action?
  var loading = false

  init?(_ content: FileTreeModel.RowContent) {
    switch content {
    case .entry, .match: return nil
    case .loading:
      loading = true
      text = String(localized: "Loading")
    case .loadMore: action = .more
    case .empty: text = String(localized: "Empty folder")
    case .failure(let failure):
      symbol = failure.symbol
      text = failure.displayMessage
      action = .retry
    case .note(let note): text = note
    }
  }
}
