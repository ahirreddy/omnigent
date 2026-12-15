public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A page of the workspace gallery.
nonisolated public enum WorkspaceGalleryPage: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// The browser: document beside the inspector panel.
  case browser
  /// The file tree with a directory expanded.
  case tree
  /// Text, clipped, image and binary files.
  case viewer
  /// Content search results and failures.
  case search
  /// The changed-files list.
  case changes
  /// Unified, side-by-side and special-case diffs.
  case diff

  /// The page title.
  public var title: String {
    switch self {
    case .browser: "Browser"
    case .tree: "File Tree"
    case .viewer: "File Viewer"
    case .search: "Content Search"
    case .changes: "Changed Files"
    case .diff: "Diffs"
    }
  }

  /// The raw value.
  public var id: String { rawValue }
}

/// Every workspace surface on sample data, for design review and screenshots.
public struct WorkspaceGalleryView: WorkspaceScreen {
  /// A gallery for navigating the offline samples.
  public init() {}

  /// Creates the native gallery.
  public func makeView() -> NativeView {
    let pane = GalleryNavigation(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing gallery in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? GalleryNavigation else { return }
    pane.bind(context) { [weak pane] in pane?.show() }
  }
}

/// An individual workspace sample.
public struct WorkspaceGalleryPageView: WorkspaceScreen {
  private let page: WorkspaceGalleryPage

  /// Creates the requested page.
  public init(page: WorkspaceGalleryPage) { self.page = page }

  /// Creates the native gallery.
  public func makeView() -> NativeView {
    let pane = GallerySamples(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing gallery in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? GallerySamples else { return }
    pane.bind(context) { [weak pane] in pane?.show(page) }
  }
}

private final class GalleryNavigation: WorkspaceSurface {
  private let title = WorkspaceLabel("Workspace", style: .heading)
  private let menuButton = WorkspaceMenuButton()
  private let pages = WorkspaceGalleryPage.allCases
  private let detail = WorkspacePage(frame: .zero)
  private var selected = WorkspaceGalleryPage.browser
  private var buttons: [WorkspaceButton] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(title)
    addSubview(menuButton)
    addSubview(detail)
    for page in pages {
      let button = WorkspaceButton(page.title, id: "workspace.gallery." + page.id) { [weak self] in
        self?.select(page)
      }
      #if os(macOS)
        button.setButtonType(.toggle)
        button.alignment = .left
        button.isBordered = false
      #else
        button.contentHorizontalAlignment = .leading
      #endif
      buttons.append(button)
      addSubview(button)
    }
    menuButton.commands = { [weak self] in
      guard let self else { return [] }
      return self.pages.map { page in
        WorkspaceCommand(title: page.title, selected: self.selected == page) { [weak self] in
          self?.select(page)
        }
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func select(_ page: WorkspaceGalleryPage) {
    selected = page
    refresh()
  }

  func show() {
    menuButton.show(selected.title, symbol: "sidebar.leading")
    for (page, button) in zip(pages, buttons) {
      button.isEnabled = context.isEnabled
      button.toggle(page == selected)
    }
    detail.show(WorkspaceGalleryPageView(page: selected), context: context)
  }

  override func placeContents() {
    let wide = bounds.width >= 760
    title.isHidden = !wide
    menuButton.isHidden = wide
    menuButton.place(x: 12, y: 4, width: bounds.width - 24, height: 36)
    position(title, leading: 12, top: 12, width: 174, height: 26)
    for (index, button) in buttons.enumerated() {
      button.isHidden = !wide
      position(button, leading: 12, top: 48 + CGFloat(index) * 38, width: 174, height: 36)
    }
    let leading: CGFloat = wide ? 198 : 0
    let top: CGFloat = wide ? 0 : 44
    position(
      detail, leading: leading, top: top, width: bounds.width - leading, height: bounds.height - top
    )
  }
}

private final class GallerySamples: WorkspaceSurface {
  private let source = SampleWorkspaceDataSource()
  private lazy var browser = WorkspaceBrowserModel(source: source)
  private lazy var tree = FileTreeModel(source: source)
  private lazy var changes = ChangesModel(source: source)
  private lazy var search = WorkspaceSamples.searchedModel()
  private var current: WorkspaceGalleryPage?
  private var task: Task<Void, Never>?
  private var cards: [WorkspacePage] = []

  private func prepare(_ page: WorkspaceGalleryPage) {
    if current != page {
      task?.cancel()
      for card in cards { card.removeFromSuperview() }
      cards = []
      current = page
      if page == .browser { task = Task { [browser] in await WorkspaceGallery.prepare(browser) } }
      if page == .tree { task = Task { [tree] in await WorkspaceGallery.prepare(tree) } }
    }
  }

  func show(_ page: WorkspaceGalleryPage) {
    prepare(page)
    switch page {
    case .browser:
      card(0).show(WorkspaceBrowserView(model: browser), context: context)
    case .tree:
      card(0).show(FileTreeView(model: tree, source: source, actions: .none), context: context)
    case .viewer:
      let files = [
        WorkspaceSamples.libFile, WorkspaceSamples.logoFile,
        WorkspaceSamples.generatedFile, WorkspaceSamples.binaryFile,
      ]
      for (index, file) in files.enumerated() {
        card(index).show(
          FileViewerView(file: file, line: index == 0 ? 7 : nil, source: source),
          context: context)
      }
    case .search:
      card(0).show(
        ContentSearchPanel(model: search, source: source, actions: .none) { _ in },
        context: context)
      card(1).status(context).failure(
        WorkspaceFailure(
          .searchFailed,
          message: "regex parse error:\n    (unclosed\n    ^\nerror: unclosed group"))
    case .changes:
      card(0).show(
        ChangedFilesList(model: changes, source: source, actions: .none) { _ in },
        context: context)
    case .diff:
      card(0).show(
        DiffViewerView(diff: WorkspaceSamples.libDiff, mode: .split, source: source),
        context: context)
      card(1).show(
        DiffViewerView(diff: WorkspaceSamples.mainDiff, mode: .unified, source: source),
        context: context)
      card(2).show(
        DiffViewerView(diff: WorkspaceSamples.tooLargeDiff, source: source), context: context)
    }
  }

  private func card(_ index: Int) -> WorkspacePage {
    if cards.indices.contains(index) { return cards[index] }
    let page = WorkspacePage(frame: .zero)
    cards.append(page)
    addSubview(page)
    guard current == .viewer || current == .diff || current == .search else { return page }
    #if os(macOS)
      page.wantsLayer = true
      page.layer?.cornerRadius = 8
      page.layer?.masksToBounds = true
      page.layer?.borderWidth = 1
      page.layer?.borderColor = NSColor.separatorColor.cgColor
      page.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
    #else
      page.layer.cornerRadius = 8
      page.layer.masksToBounds = true
      page.layer.borderWidth = 1
      page.layer.borderColor = UIColor.separator.cgColor
      page.backgroundColor = .systemBackground
    #endif
    return page
  }

  override func placeContents() {
    guard !cards.isEmpty else { return }
    if cards.count == 1 {
      let width = current == .browser ? bounds.width : min(360, bounds.width)
      cards[0].place(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height)
      return
    }
    let width = bounds.width - 24
    let rows =
      bounds.width < 660
      ? cards.map { [$0] }
      : current == .viewer
        ? [Array(cards.prefix(2)), Array(cards.suffix(2))]
        : current == .diff ? [[cards[0]], Array(cards.suffix(2))] : [cards]
    let height = max(0, (bounds.height - 12) / CGFloat(rows.count) - 12)
    for (index, row) in rows.enumerated() {
      let top = 12 + CGFloat(index) * (height + 12)
      let first = current == .search ? 360 : (width - 12) / 2
      position(row[0], leading: 12, top: top, width: row.count == 1 ? width : first, height: height)
      if row.count == 2 {
        position(row[1], leading: first + 24, top: top, width: width - first - 12, height: height)
      }
    }
  }
}

/// Loads sample models into the states the gallery shows.
public enum WorkspaceGallery {
  /// Loads the root and expands `src`.
  /// - Parameter tree: The tree.
  public static func prepare(_ tree: FileTreeModel) async {
    await tree.loadRoot()
    await tree.expand("src")
    await tree.expand("src/util")
    tree.selection = "src/main.rs"
  }

  /// Prepares the tree and opens the `src/lib.rs` diff.
  /// - Parameter browser: The browser.
  public static func prepare(_ browser: WorkspaceBrowserModel) async {
    await prepare(browser.tree)
    await browser.changes.reload()
    browser.tab = .files
    await browser.open(.diff(path: "src/lib.rs"))
  }
}
