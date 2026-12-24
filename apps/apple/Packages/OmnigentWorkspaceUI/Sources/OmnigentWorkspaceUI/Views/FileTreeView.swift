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

  /// Creates a file tree screen.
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
  private let toolbar = FileTreeToolbarView(frame: .zero)
  private let divider = NativeRule()
  private let table = FileTreeTable(frame: .zero)
  private let status = WorkspaceStatus(frame: .zero)
  private let load = WorkspaceListLoader()
  private var preparation: Task<Void, Never>?
  private var refreshTask: Task<Void, Never>?
  private var folderDraft: String?
  private weak var configured: FileTreeModel?
  private var couldBrowse = false
  private var visible = false
  private var listing = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(toolbar)
    #if os(iOS)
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
    display(table, when: listing)
    if listing {
      table.update(
        .init(model: model, source: tree.source, actions: tree.actions, openFile: tree.openFile))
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
      context: context)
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
    (listing ? table : status).place(in: region)
  }
}

// MARK: - Table

private struct FileTreeTableContent {
  let model: FileTreeModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let openFile: ((WorkspaceEntry) -> Void)?
}

private final class FileTreeTable: NativeLayoutView {
  let list = NativeListView<Int, String>(style: .plain, scrolls: true)
  private var tree: FileTreeTableContent?
  private var rows: [FileTreeModel.Row] = []
  private var rowByID: [String: FileTreeModel.Row] = [:]
  private var currentSelection: String?
  private var updating = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.selectionMode = .single(allowsEmpty: true)
    list.activationPolicy = .singleClick
    list.allowsInnerControlFocus = true
    list.preserveScrollAnchor = true
    list.tableView.configureAccessibility(id: "workspace.tree", label: String(localized: "Files"))
    #if os(macOS)
      list.contentInsets = ContentInsets(bottom: 8)
      list.rowHeight = .fixed(30)
    #else
      list.contentInsets = ContentInsets(top: 4, bottom: 4)
      updateTouchHeight()
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateTouchHeight))
    #endif
    list.reuseID = { [weak self] id in
      self?.rowByID[id]?.entry == nil ? "file-tree-status" : "file-tree-entry"
    }
    list.canSelect = { [weak self] id in self?.rowByID[id]?.entry != nil }
    list.makeRow = { key in
      key == "file-tree-entry" ? FileTreeRowView(frame: .zero) : FileTreeStatusRow(frame: .zero)
    }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = rowByID[id] else { return }
      if let entry = row.entry, let cell = view as? FileTreeRowView {
        cell.open = { [weak self] entry in self?.activate(entry) }
        cell.toggle = { [weak self] path in
          guard let model = self?.tree?.model else { return }
          Task { await model.toggle(path) }
        }
        #if os(iOS)
          cell.pathActions = { [weak self] in
            self?.pathMenu(for: entry)?.mobileAccessibilityActions ?? []
          }
        #endif
        cell.show(
          entry, row: row, download: tree?.actions.download, isSelected: state.isSelected)
      } else if let cell = view as? FileTreeStatusRow, let model = tree?.model {
        cell.show(row, model: model)
      }
    }
    list.onSelectionChanged = { [weak self] selected in
      guard let self, !updating else { return }
      tree?.model.selection = selected.first.flatMap { rowByID[$0]?.entry?.path }
    }
    list.onActivate = { [weak self] id, _ in
      guard let self, !updating, let entry = rowByID[id]?.entry else { return }
      activate(entry)
    }
    list.onKeyDown = { [weak self] key in self?.handleKey(key) ?? false }
    list.contextMenu = { [weak self] id in
      guard let self, let entry = rowByID[id]?.entry else { return [] }
      return pathMenu(for: entry)?.listActions ?? []
    }
  }

  #if os(iOS)
    @objc private func updateTouchHeight() {
      let height = ceil(
        UIFontMetrics(forTextStyle: .caption1).scaledValue(
          for: 22, compatibleWith: traitCollection))
      list.rowHeight = .fixed(height)
      list.tableView.estimatedRowHeight = 0
    }
  #endif

  func update(_ next: FileTreeTableContent) {
    updating = true
    defer { updating = false }
    tree = next
    let newRows = next.model.rows
    let changed = rows != newRows
    rows = newRows
    if changed {
      var map: [String: FileTreeModel.Row] = [:]
      map.reserveCapacity(newRows.count)
      for row in newRows where map[row.id] == nil { map[row.id] = row }
      rowByID = map
    }
    let sections = newRows.isEmpty ? [] : [NativeListSection(id: 0, rows: newRows.map(\.id))]
    list.apply(sections: sections)
    let nextSelection = next.model.selection
    let moved = currentSelection != nextSelection
    currentSelection = nextSelection
    let selectedIDs: Set<String> = nextSelection.flatMap { rowByID[$0] != nil ? [$0] : nil } ?? []
    list.setSelection(selectedIDs)
    if moved, let id = selectedIDs.first { list.reveal(id, position: .nearest) }
  }

  override func arrange(in rect: CGRect) { list.place(in: rect) }

  private func pathMenu(for entry: WorkspaceEntry) -> PathMenu? {
    guard let tree else { return nil }
    return PathMenu(entry: entry, model: tree.model, source: tree.source, actions: tree.actions)
  }

  private func activate(_ entry: WorkspaceEntry) {
    guard let tree else { return }
    tree.model.selection = entry.path
    list.requestFocus()
    Task { await tree.model.activate(entry, openFile: tree.openFile) }
  }

  private func handleKey(_ key: NativeListKey) -> Bool {
    guard let tree else { return false }
    switch key {
    case .down: tree.model.moveSelection(by: 1)
    case .up: tree.model.moveSelection(by: -1)
    case .right: Task { await tree.model.stepIn() }
    case .left: tree.model.stepOut()
    case .activate:
      if let entry = tree.model.selectedEntry { activate(entry) }
    default: return false
    }
    return true
  }
}

// MARK: - Row Views

typealias MacFileTreeCell = FileTreeRowView

final class FileTreeRowView: NativeLayoutView {
  private(set) var disclosure: NativeButton?
  private(set) var downloadButton: NativeButton?
  private let icon = NativeIcon()
  private let name = WorkspaceLabel(style: .body, lines: 1)
  private let detail = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private(set) var row: FileTreeModel.Row?
  var open: ((WorkspaceEntry) -> Void)?
  var toggle: ((String) -> Void)?
  #if os(iOS)
    var pathActions: (() -> [UIAccessibilityCustomAction])?
  #endif
  private var download: ((String) -> Void)?
  private var iconSymbol: String?
  private var showsMatchStyle = false
  private var expandedFolder = false
  private var disclosureTitle: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      name.font = .preferredFont(forTextStyle: .caption1)
    #endif
    for child in [icon, name, detail] as [NativeView] {
      child.configureAccessibility(isElement: false)
      addSubview(child)
    }
    configureAccessibility(role: .button, isElement: true)
    #if os(iOS)
      accessibilityCustomActionsBlock = { [weak self] in self?.touchAccessibilityActions() ?? [] }
    #endif
  }

  func show(
    _ entry: WorkspaceEntry, row: FileTreeModel.Row, download: ((String) -> Void)?,
    isSelected: Bool
  ) {
    self.download = download
    let showsDownload = download != nil && !entry.kind.isDirectory
    let downloadChanged = (downloadButton?.isHidden == false) != showsDownload
    configureAccessibility(selected: isSelected)
    guard self.row != row || downloadChanged else { return }
    let oldRow = self.row
    self.row = row
    updateDownload(entry, visible: showsDownload, changed: downloadChanged)
    let isMatch: Bool
    let expanded: Bool
    if case .entry(_, let isExpanded) = row.content {
      isMatch = false
      expanded = isExpanded
    } else {
      isMatch = true
      expanded = false
    }
    let styleChanged = oldRow == nil || showsMatchStyle != isMatch
    if styleChanged { updateTextStyle(isMatch: isMatch) }
    name.value = entry.name
    if isMatch {
      detail.value = row.directory
    } else if oldRow?.entry?.size != entry.size || oldRow?.entry?.kind != entry.kind || styleChanged
    {
      detail.value = row.sizeLabel ?? ""
    }
    updateIcon(entry, expanded: expanded)
    updateDisclosure(
      entry, isMatch: isMatch, expanded: expanded,
      downloadChanged: oldRow == nil || downloadChanged)
    let value = [
      detail.value,
      disclosure?.isHidden == false
        ? (expanded ? String(localized: "Expanded") : String(localized: "Collapsed")) : "",
    ].filter { !$0.isEmpty }.joined(separator: ", ")
    configureAccessibility(
      id: "workspace.tree.row." + entry.path, label: entry.name, value: value, selected: isSelected)
    requestLayout()
  }

  private func updateDownload(_ entry: WorkspaceEntry, visible: Bool, changed: Bool) {
    if visible, downloadButton == nil {
      let button = WorkspaceButton("", symbol: "arrow.down.circle", iconOnly: true) { [weak self] in
        if let entry = self?.row?.entry, !entry.kind.isDirectory { self?.download?(entry.path) }
      }
      addSubview(button)
      downloadButton = button
    }
    if changed { downloadButton?.isHidden = !visible }
    if visible, let downloadButton {
      let title = "Download " + entry.name
      downloadButton.identify("workspace.row.download." + entry.path, label: title)
      downloadButton.setToolTip(title)
    }
  }

  private func updateIcon(_ entry: WorkspaceEntry, expanded: Bool) {
    let symbol = entry.treeSymbol(expanded: expanded)
    guard symbol != iconSymbol else { return }
    iconSymbol = symbol
    icon.show(symbol: symbol, tintColor: .secondaryLabel)
  }

  private func updateDisclosure(
    _ entry: WorkspaceEntry, isMatch: Bool, expanded: Bool, downloadChanged: Bool
  ) {
    let showsFolder = entry.kind.isDirectory && !isMatch
    let wasHidden = disclosure?.isHidden != false
    if showsFolder, disclosure == nil {
      let button = WorkspaceButton("", symbol: "chevron.forward", iconOnly: true) { [weak self] in
        if let path = self?.row?.entry?.path { self?.toggle?(path) }
      }
      #if os(macOS)
        button.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
      #else
        button.isAccessibilityElement = false
      #endif
      addSubview(button)
      disclosure = button
    }
    if wasHidden == showsFolder { disclosure?.isHidden = !showsFolder }
    if showsFolder, wasHidden || expandedFolder != expanded {
      expandedFolder = expanded
      disclosure?.setSymbol(expanded ? "chevron.down" : "chevron.forward")
    }
    let title =
      showsFolder
      ? (expanded
        ? String(localized: "Collapse \(entry.name)") : String(localized: "Expand \(entry.name)"))
      : nil
    if title != disclosureTitle || downloadChanged {
      disclosureTitle = title
      if let title { disclosure?.identify(nil, label: title) }
      #if os(macOS)
        setMacActions(disclosureTitle: title)
      #endif
    }
  }

  private func updateTextStyle(isMatch: Bool) {
    showsMatchStyle = isMatch
    name.lineBreakMode = isMatch ? .byTruncatingTail : .byTruncatingMiddle
    detail.font = isMatch ? .systemFont(ofSize: 10) : .monospacedDigit(size: 10)
    detail.align(isMatch ? .natural : .right)
    detail.lineBreakMode = isMatch ? .byTruncatingHead : .byClipping
  }

  #if os(macOS)
    private func setMacActions(disclosureTitle: String?) {
      var actions: [NSAccessibilityCustomAction] = []
      if let disclosureTitle {
        actions.append(
          NSAccessibilityCustomAction(name: disclosureTitle) { [weak self] in
            guard let path = self?.row?.entry?.path else { return false }
            self?.toggle?(path)
            return true
          })
      }
      if downloadButton?.isHidden == false {
        actions.append(
          NSAccessibilityCustomAction(name: "Download") { [weak self] in
            guard let entry = self?.row?.entry, !entry.kind.isDirectory else { return false }
            self?.download?(entry.path)
            return true
          })
      }
      setAccessibilityCustomActions(actions)
    }

    override func accessibilityPerformPress() -> Bool {
      guard let entry = row?.entry, let open else { return false }
      open(entry)
      return true
    }
  #else
    override func accessibilityActivate() -> Bool {
      guard let entry = row?.entry, let open else { return false }
      open(entry)
      return true
    }

    private func touchAccessibilityActions() -> [UIAccessibilityCustomAction] {
      var actions = pathActions?() ?? []
      if let title = disclosureTitle, disclosure?.isHidden == false {
        actions.insert(
          UIAccessibilityCustomAction(name: title) { [weak self] _ in
            guard let path = self?.row?.entry?.path else { return false }
            self?.toggle?(path)
            return true
          }, at: 0)
      }
      return actions
    }
  #endif

  override func arrange(in rect: CGRect) {
    guard let row else { return }
    let rtl = isLayoutRightToLeft
    func place(_ view: NativeView, leading: CGFloat, width: CGFloat, height: CGFloat) {
      view.place(
        x: rtl ? rect.width - leading - width : leading, y: floor((rect.height - height) / 2),
        width: max(0, width), height: height)
    }
    let indent = min(CGFloat(row.depth) * 14 + 12, max(12, rect.width - 80))
    if let disclosure { place(disclosure, leading: indent, width: 16, height: 24) }
    place(icon, leading: indent + 20, width: 16, height: 16)
    let leading = indent + 40
    let end = rect.width - (downloadButton?.isHidden == false ? 28 : 10)
    if let downloadButton { place(downloadButton, leading: rect.width - 22, width: 20, height: 20) }
    let available = max(0, end - leading)
    let measured = detail.lineWidth
    let nameHeight = max(18, ceil(name.font?.lineHeight ?? 18))
    let detailHeight = max(15, ceil(detail.font?.lineHeight ?? 15))
    if case .match = row.content {
      let title = min(available, name.lineWidth)
      place(name, leading: leading, width: title, height: nameHeight)
      place(detail, leading: leading + title + 4, width: available - title - 4, height: detailHeight)
    } else {
      let detailWidth = min(measured, available)
      let nameWidth = max(0, available - (detailWidth > 0 ? detailWidth + 4 : 0))
      place(name, leading: leading, width: nameWidth, height: nameHeight)
      place(detail, leading: end - detailWidth, width: detailWidth, height: detailHeight)
    }
  }
}

private final class FileTreeStatusRow: NativeLayoutView {
  private let spinner = NativeSpinner(size: .mini, spinning: false)
  private let icon = NativeIcon()
  private let label = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let button = WorkspaceButton("", role: .link)
  private var indentation: CGFloat = 8
  private var status: FileTreeStatus?
  private var directory = ""
  private weak var model: FileTreeModel?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      button.controlSize = .small
      button.contentTintColor = .controlAccentColor
    #endif
    button.invoke = { [weak self] in self?.activateStatus() }
    for item in [spinner, icon, label, button] as [NativeView] { addSubview(item) }
  }

  func show(_ row: FileTreeModel.Row, model: FileTreeModel) {
    self.model = model
    directory = row.directory
    let inset = CGFloat(row.depth) * 14 + 8
    if indentation != inset {
      indentation = inset
      requestLayout()
    }
    guard let next = FileTreeStatus(row.content), status != next else { return }
    status = next
    label.value = next.text
    label.isHidden = next.text.isEmpty
    icon.show(symbol: next.symbol, tintColor: .systemOrange)
    icon.isHidden = next.symbol == nil
    spinner.isSpinning = next.loading
    spinner.isHidden = !next.loading
    button.setTitle(next.action?.title ?? "")
    button.isHidden = next.action == nil
    setToolTip(next.text.isEmpty ? nil : next.text)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    var leading = min(indentation, max(8, rect.width - 55))
    func place(_ item: NativeView, width: CGFloat, height: CGFloat) {
      guard !item.isHidden else { return }
      item.place(
        x: rtl ? rect.width - leading - width : leading, y: floor((rect.height - height) / 2),
        width: max(0, width), height: height)
      leading += width + 5
    }
    place(spinner, width: 12, height: 12)
    place(icon, width: 14, height: 14)
    let buttonWidth = button.isHidden ? 0 : ceil(button.intrinsicContentSize.width)
    let reserved = button.isHidden ? 0 : buttonWidth + 5
    place(
      label, width: min(label.lineWidth, max(0, rect.width - leading - reserved - 5)), height: 18)
    place(button, width: buttonWidth, height: 20)
  }

  private func activateStatus() {
    guard let action = status?.action, let model else { return }
    let path = directory
    Task { await action.perform(in: path, model: model) }
  }
}

// MARK: - Toolbar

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

private final class FileTreeToolbarView: WorkspaceSurface {
  private let rootLabel = WorkspaceLabel(style: .caption, lines: 1)
  private let search = WorkspaceInput(
    String(localized: "Find files by name"), id: "workspace.tree.filter",
    label: String(localized: "Find files by name"))
  private let sort = WorkspaceMenuButton()
  private let filters = WorkspaceButton(
    String(localized: "Search filters"), symbol: "line.3.horizontal.decrease.circle",
    id: "workspace.tree.searchFilters", iconOnly: true)
  private let hiddenButton = WorkspaceButton(
    String(localized: "Show hidden files"), symbol: "eye",
    id: "workspace.tree.hidden", iconOnly: true)
  private let reload = WorkspaceButton(
    String(localized: "Refresh files"), symbol: "arrow.clockwise",
    id: "workspace.tree.refresh", iconOnly: true)
  private let folder = WorkspaceMenuButton()
  private let folderPath = WorkspaceInput("Folder path", id: "workspace.tree.folderPath")
  private let open = WorkspaceButton("Open", id: "workspace.tree.openFolder")
  private let cancel = WorkspaceButton("Cancel", id: "workspace.tree.cancelFolder")
  private let include = WorkspaceInput(
    "Files to include, e.g. src/**, *.ts", id: "workspace.tree.include")
  private let exclude = WorkspaceInput(
    "Files to exclude, e.g. **/test/**", id: "workspace.tree.exclude")
  private var content: FileTreeToolbar?

  override init(frame: CGRect) {
    super.init(frame: frame)
    rootLabel.lineBreakMode = .byTruncatingHead
    rootLabel.identify("workspace.tree.root")
    sort.identify("workspace.tree.sort")
    sort.show(String(localized: "Sort files"), symbol: "arrow.up.arrow.down", iconOnly: true)
    sort.items = { [weak self] in
      guard let model = self?.content?.model else { return [] }
      return FileTreeSort.allCases.map { order in
        WorkspaceCommand(title: order.title, symbol: order.symbol, selected: order == model.sort) {
          model.sort = order
        }
      }
    }
    folder.identify("workspace.tree.folder")
    folder.show(String(localized: "Folder actions"), symbol: "folder", iconOnly: true)
    folder.items = { [weak self] in self?.content?.folderMenu.items ?? [] }
    #if os(iOS)
      search.textField.returnKeyType = .search
      folderPath.textField.returnKeyType = .go
    #endif
    search.changed = { [weak self] in self?.content?.model.filter = $0 }
    search.submitted = { [weak self] in
      if let model = self?.content?.model { Task { await model.searchNow() } }
    }
    filters.invoke = { [weak self] in self?.content?.model.showsSearchFilters.toggle() }
    hiddenButton.invoke = { [weak self] in self?.content?.model.showsHidden.toggle() }
    reload.invoke = { [weak self] in self?.content?.refresh() }
    folderPath.submitted = { [weak self] in self?.openPath() }
    folderPath.escaped = { [weak self] in self?.content?.cancelFolder() }
    open.invoke = { [weak self] in self?.openPath() }
    cancel.invoke = { [weak self] in self?.content?.cancelFolder() }
    include.changed = { [weak self] in self?.content?.model.include = $0 }
    exclude.changed = { [weak self] in self?.content?.model.exclude = $0 }
    for view in [search, sort, filters, hiddenButton, reload] as [NativeView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func openPath() { content?.openFolder(folderPath.value) }

  func show(_ next: FileTreeToolbar, context: NativeViewContext) {
    let focus = content?.folderDraft == nil && next.folderDraft != nil
    content = next
    use(context)
    let model = next.model
    rootLabel.align(rtl ? .right : .left)
    rootLabel.value = next.root
    display(rootLabel, when: !next.root.isEmpty)
    display(folder, when: next.folderMenu.isAvailable)
    if next.folderMenu.isAvailable {
      folder.setToolTip(
        next.folderMenu.source.absoluteLocation(of: model.root)
          ?? String(localized: "Folder actions"))
    }
    search.value = model.filter
    let filtering = model.showsSearchFilters
    filters.toggle(filtering)
    filters.setSymbol(
      filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
    filters.setHelp(
      filtering
        ? String(localized: "Hide search filters") : String(localized: "Show search filters"))
    let showsHidden = model.showsHidden
    hiddenButton.toggle(showsHidden)
    hiddenButton.setSymbol(showsHidden ? "eye.slash" : "eye")
    let hiddenHelp =
      showsHidden ? String(localized: "Hide hidden files") : String(localized: "Show hidden files")
    hiddenButton.rename(hiddenHelp)
    let sortHelp = String(localized: "Sort files: \(model.sort.title)")
    sort.identify("workspace.tree.sort", label: sortHelp)
    sort.setToolTip(sortHelp)
    reload.isEnabled = !next.isRefreshing
    for view in [folderPath, open, cancel] as [NativeView] {
      display(view, when: next.folderDraft != nil)
    }
    if focus, let path = next.folderDraft {
      folderPath.value = path
      folderPath.focus()
    }
    display(include, when: filtering)
    display(exclude, when: filtering)
    include.value = model.include
    exclude.value = model.exclude
    requestLayout()
  }

  private var fieldHeight: CGFloat {
    #if os(macOS)
      22
    #else
      max(34, ceil(search.contentSizeThatFits(width: 240).height))
    #endif
  }

  private var buttonSide: CGFloat {
    #if os(macOS)
      24
    #else
      max(30, fieldHeight)
    #endif
  }

  private func visibleButtons() -> [NativeView] {
    var list: [NativeView] = [sort, filters, hiddenButton, reload]
    if content?.folderMenu.isAvailable == true { list.append(folder) }
    return list
  }

  private func wrapsButtons(width: CGFloat) -> Bool {
    let actionsWidth = CGFloat(visibleButtons().count) * (buttonSide + 2)
    return width - 16 - actionsWidth < 110
  }

  func height(for width: CGFloat) -> CGFloat {
    guard let content else { return 0 }
    let searchHeight = max(fieldHeight, 28)
    let wrap = wrapsButtons(width: width)
    return 14 + searchHeight + (wrap ? buttonSide + 4 : 0)
      + (content.root.isEmpty ? 0 : rootLabel.height(for: max(0, width - 16)) + 4)
      + (content.folderDraft == nil ? 0 : fieldHeight + 4)
      + (content.showsFilters ? 2 * (fieldHeight + 4) : 0)
  }

  override func placeContents() {
    guard let content else { return }
    let width = max(0, bounds.width - 16)
    let line = fieldHeight
    let searchHeight = max(line, 28)
    var top: CGFloat = 7
    func place(_ view: NativeView, _ left: CGFloat, _ span: CGFloat, height: CGFloat) {
      position(view, leading: 8 + left, top: top, width: max(0, span), height: height)
    }
    if !content.root.isEmpty {
      let height = rootLabel.height(for: width)
      place(rootLabel, 0, width, height: height)
      top += height + 4
    }
    let buttons = visibleButtons()
    let wrap = wrapsButtons(width: bounds.width)
    let stride = min(buttonSide + 2, width / CGFloat(max(1, buttons.count)))
    let actionsWidth = CGFloat(buttons.count) * stride
    let searchWidth = wrap ? width : max(0, width - actionsWidth - 2)
    search.placeholder =
      searchWidth < 156 ? String(localized: "Find files") : String(localized: "Find files by name")
    place(search, 0, searchWidth, height: searchHeight)
    let buttonY = wrap ? top + searchHeight + 4 : top + floor((searchHeight - buttonSide) / 2)
    for (index, button) in buttons.enumerated() {
      let side = min(buttonSide, stride)
      let start =
        wrap
        ? CGFloat(index) * stride
        : width - CGFloat(buttons.count - index) * stride + (stride - side) / 2
      position(button, leading: 8 + start, top: buttonY, width: side, height: side)
    }
    top += searchHeight + (wrap ? buttonSide + 8 : 4)
    if content.folderDraft != nil {
      let cancelWidth = min(ceil(cancel.intrinsicContentSize.width) + 6, width / 3)
      let openWidth = min(ceil(open.intrinsicContentSize.width) + 6, width / 3)
      let pathWidth = max(0, width - cancelWidth - openWidth - 8)
      place(folderPath, 0, pathWidth, height: line)
      place(open, pathWidth + 4, openWidth, height: line)
      place(cancel, width - cancelWidth, cancelWidth, height: line)
      top += line + 4
    }
    if content.showsFilters {
      place(include, 0, width, height: line)
      top += line + 4
      place(exclude, 0, width, height: line)
    }
  }
}

// MARK: - Helpers & Folder Menu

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
