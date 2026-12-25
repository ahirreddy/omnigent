import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Lazily loaded workspace file tree with filtering, sorting, and keyboard navigation.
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
    (self.model, self.source, self.actions, self.sandbox, self.openFile) = (
      model, source, actions, sandbox, openFile
    )
  }

  /// Creates the native file tree.
  public func makeView() -> NativeView { makeBoundView(FileTreePane(frame: .zero)) }
  /// Updates an existing file tree in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    updateBoundView(view, as: FileTreePane.self, context: context) { $0.show(self) }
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
    divider.isHidden = platformValue(mac: true, touch: false)
    if !divider.isHidden { addSubview(divider) }
  }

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
      refreshTask?.cancel()
      (preparation, refreshTask, folderDraft, couldBrowse) = (nil, nil, nil, false)
    }
    if visible {
      if preparation == nil { preparation = Task { await tree.source.prepareFolderNavigation() } }
      load.update(tree.sandbox, model: model) { resumed in
        if resumed || model.rootFailure?.kind == .runnerOffline {
          await model.retry(model.root)
        } else {
          await model.loadRoot()
        }
      }
    }
    if couldBrowse && !tree.source.canBrowseHost {
      folderDraft = nil
      Task { await model.dismissHostFolders() }
    }
    couldBrowse = tree.source.canBrowseHost
    let menu = FileTreeFolderMenu(model: model, source: tree.source, actions: tree.actions) {
      [weak self] in
      self?.folderDraft =
        tree.source.absoluteLocation(of: model.root)
        ?? (model.root.isEmpty ? tree.source.workingFolder ?? "" : model.root)
      self?.refresh()
    }
    toolbar.show(
      model: model, folderMenu: menu, folderDraft: folderDraft, isRefreshing: refreshTask != nil,
      refresh: { [weak self] in self?.refreshFiles(model) },
      openFolder: { [weak self] path in
        self?.closeFolder()
        Task { await model.showFolder(path) }
      }, cancelFolder: { [weak self] in self?.closeFolder() }, context: context)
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
    if listing { table.update(tree) }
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
    if !divider.isHidden {
      divider.place(x: 0, y: height, width: width, height: 1)
      top += 1
    }
    (listing ? table : status).place(
      x: 0, y: top, width: width, height: max(0, bounds.height - top))
  }
}

private final class FileTreeTable: NativeLayoutView {
  let list = NativeListView<Int, String>(style: .plain, scrolls: true)
  private var tree: FileTreeView?
  private var rows: [FileTreeModel.Row] = []
  private var rowByID: [String: FileTreeModel.Row] = [:]
  private var currentSelection: String?
  private var updating = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    list.selectionMode = .single(allowsEmpty: true)
    list.activationPolicy = .singleClick
    (list.allowsInnerControlFocus, list.preserveScrollAnchor) = (true, true)
    list.contentInsets = platformValue(
      mac: ContentInsets(bottom: 8), touch: ContentInsets(top: 4, bottom: 4))
    list.tableView.configureAccessibility(id: "workspace.tree", label: String(localized: "Files"))
    updateRowHeight()
    onAppearanceChange { [weak self] in self?.updateRowHeight() }
    list.reuseID = { [weak self] id in
      self?.rowByID[id]?.entry == nil ? "file-tree-status" : "file-tree-entry"
    }
    list.canSelect = { [weak self] id in self?.rowByID[id]?.entry != nil }
    list.makeRow = {
      $0 == "file-tree-entry" ? FileTreeRowView(frame: .zero) : FileTreeStatusRow(frame: .zero)
    }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = rowByID[id] else { return }
      if let entry = row.entry, let cell = view as? FileTreeRowView {
        cell.open = { [weak self] in self?.activate($0) }
        cell.toggle = { [weak self] path in
          if let model = self?.tree?.model { Task { await model.toggle(path) } }
        }
        cell.pathActions = { [weak self] in self?.pathMenu(for: entry)?.menuItems ?? [] }
        cell.show(entry, row: row, download: tree?.actions.download, isSelected: state.isSelected)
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
    list.onKeyDown = { [weak self] in self?.handleKey($0) ?? false }
    list.contextMenu = { [weak self] id in
      guard let self, let entry = rowByID[id]?.entry else { return [] }
      return pathMenu(for: entry)?.listActions ?? []
    }
  }

  private func updateRowHeight() {
    list.rowHeight = .fixed(scaledCaptionRowHeight(22))
    list.disableTouchEstimates()
  }

  func update(_ next: FileTreeView) {
    updating = true
    defer { updating = false }
    tree = next
    let newRows = next.model.rows
    if rows != newRows {
      rows = newRows
      var map: [String: FileTreeModel.Row] = [:]
      map.reserveCapacity(newRows.count)
      for row in newRows where map[row.id] == nil { map[row.id] = row }
      rowByID = map
    }
    list.apply(sections: newRows.isEmpty ? [] : [NativeListSection(id: 0, rows: newRows.map(\.id))])
    let nextSelection = next.model.selection
    let moved = currentSelection != nextSelection
    currentSelection = nextSelection
    list.syncSelection(nextSelection.flatMap { rowByID[$0] != nil ? $0 : nil }, moved: moved)
  }

  private func pathMenu(for entry: WorkspaceEntry) -> PathMenu? {
    tree.map { PathMenu(entry: entry, model: $0.model, source: $0.source, actions: $0.actions) }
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
    case .activate: if let entry = tree.model.selectedEntry { activate(entry) }
    default: return false
    }
    return true
  }
}

typealias MacFileTreeCell = FileTreeRowView

final class FileTreeRowView: WorkspaceInteractiveRow {
  private(set) var disclosure: NativeButton?
  private(set) var downloadButton: NativeButton?
  private let icon = NativeIcon()
  private let name = WorkspaceLabel(style: .body, lines: 1)
  private let detail = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private(set) var row: FileTreeModel.Row?
  var open: ((WorkspaceEntry) -> Void)?
  var toggle: ((String) -> Void)?
  var pathActions: (() -> [WorkspaceCommand])?
  private var download: ((String) -> Void)?
  private var iconSymbol: String?
  private var showsMatchStyle = false
  private var expandedFolder = false
  private var disclosureTitle: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    name.font = platformValue(
      mac: WorkspaceTextStyle.body.font, touch: .preferredFont(forTextStyle: .caption1))
    let children: [NativeView] = [icon, name, detail]
    for child in children { child.configureAccessibility(isElement: false) }
    addSubviews(children)
    configureAccessibility(role: .button, isElement: true)
    setMobileAccessibilityActions { [weak self] in
      guard let self else { return [] }
      var actions = pathActions?() ?? []
      if let title = disclosureTitle, disclosure?.isHidden == false {
        actions.insert(
          WorkspaceCommand(title: title) { [weak self] in
            if let path = self?.row?.entry?.path { self?.toggle?(path) }
          }, at: 0)
      }
      return actions
    }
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
    let (isMatch, expanded): (Bool, Bool) =
      if case .entry(_, let isExpanded) = row.content { (false, isExpanded) } else { (true, false) }
    let styleChanged = oldRow == nil || showsMatchStyle != isMatch
    if styleChanged { updateTextStyle(isMatch: isMatch) }
    name.value = entry.name
    if isMatch {
      detail.value = row.directory
    } else if oldRow?.entry?.size != entry.size || oldRow?.entry?.kind != entry.kind || styleChanged
    {
      detail.value = row.sizeLabel ?? ""
    }
    let symbol = entry.treeSymbol(expanded: expanded)
    if symbol != iconSymbol {
      iconSymbol = symbol
      icon.show(symbol: symbol, tintColor: .secondaryLabel)
    }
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

  private func updateDisclosure(
    _ entry: WorkspaceEntry, isMatch: Bool, expanded: Bool, downloadChanged: Bool
  ) {
    let showsFolder = entry.kind.isDirectory && !isMatch
    let wasHidden = disclosure?.isHidden != false
    if showsFolder, disclosure == nil {
      let button = WorkspaceButton("", symbol: "chevron.forward", iconOnly: true) { [weak self] in
        if let path = self?.row?.entry?.path { self?.toggle?(path) }
      }
      button.styleDisclosure()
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
    guard title != disclosureTitle || downloadChanged else { return }
    disclosureTitle = title
    if let title { disclosure?.identify(nil, label: title) }
    var actions: [(String, @MainActor () -> Bool)] = []
    if let title {
      actions.append(
        (
          title,
          { [weak self] in
            guard let path = self?.row?.entry?.path else { return false }
            self?.toggle?(path)
            return true
          }
        ))
    }
    if downloadButton?.isHidden == false {
      actions.append(
        (
          "Download",
          { [weak self] in
            guard let entry = self?.row?.entry, !entry.kind.isDirectory else { return false }
            self?.download?(entry.path)
            return true
          }
        ))
    }
    setMacAccessibilityActions(actions)
  }

  private func updateTextStyle(isMatch: Bool) {
    showsMatchStyle = isMatch
    name.lineBreakMode = isMatch ? .byTruncatingTail : .byTruncatingMiddle
    detail.font = isMatch ? .systemFont(ofSize: 10) : .monospacedDigit(size: 10)
    detail.align(isMatch ? .natural : .right)
    detail.lineBreakMode = isMatch ? .byTruncatingHead : .byClipping
  }

  override func performAccessibilityActivate() -> Bool {
    guard let entry = row?.entry, let open else { return false }
    open(entry)
    return true
  }

  override func arrange(in rect: CGRect) {
    guard let row else { return }
    let indent = min(CGFloat(row.depth) * 14 + 12, max(12, rect.width - 80))
    if let disclosure {
      placeCentered(disclosure, leading: indent, width: 16, height: 24, in: rect)
    }
    placeCentered(icon, leading: indent + 20, width: 16, height: 16, in: rect)
    let leading = indent + 40
    let end = rect.width - (downloadButton?.isHidden == false ? 28 : 10)
    if let downloadButton {
      placeCentered(downloadButton, leading: rect.width - 22, width: 20, height: 20, in: rect)
    }
    let available = max(0, end - leading)
    let nameHeight = max(18, ceil(name.font?.lineHeight ?? 18))
    let detailHeight = max(15, ceil(detail.font?.lineHeight ?? 15))
    if case .match = row.content {
      let title = min(available, name.lineWidth)
      placeCentered(name, leading: leading, width: title, height: nameHeight, in: rect)
      placeCentered(
        detail, leading: leading + title + 4, width: available - title - 4, height: detailHeight,
        in: rect)
    } else {
      let detailWidth = min(detail.lineWidth, available)
      let nameWidth = max(0, available - (detailWidth > 0 ? detailWidth + 4 : 0))
      placeCentered(name, leading: leading, width: nameWidth, height: nameHeight, in: rect)
      placeCentered(
        detail, leading: end - detailWidth, width: detailWidth, height: detailHeight, in: rect)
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
    button.setAccentLinkStyle()
    button.invoke = { [weak self] in
      guard let self, let action = status?.action, let model else { return }
      let path = directory
      Task { await action.perform(in: path, model: model) }
    }
    addSubviews([spinner, icon, label, button])
  }

  func show(_ row: FileTreeModel.Row, model: FileTreeModel) {
    (self.model, directory) = (model, row.directory)
    let inset = CGFloat(row.depth) * 14 + 8
    if indentation != inset {
      indentation = inset
      requestLayout()
    }
    guard let next = FileTreeStatus(row.content), status != next else { return }
    status = next
    (label.value, label.isHidden) = (next.text, next.text.isEmpty)
    icon.show(symbol: next.symbol, tintColor: .systemOrange)
    icon.isHidden = next.symbol == nil
    (spinner.isSpinning, spinner.isHidden) = (next.loading, !next.loading)
    button.setTitle(next.action?.title ?? "")
    button.isHidden = next.action == nil
    setToolTip(next.text.isEmpty ? nil : next.text)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    var leading = min(indentation, max(8, rect.width - 55))
    func place(_ item: NativeView, width: CGFloat, height: CGFloat) {
      guard !item.isHidden else { return }
      placeCentered(item, leading: leading, width: width, height: height, in: rect)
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
  private var model: FileTreeModel?
  private var folderMenu: FileTreeFolderMenu?
  private var hasDraft = false
  private var onRefresh: (() -> Void)?
  private var onOpenFolder: ((String) -> Void)?
  private var onCancelFolder: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    rootLabel.lineBreakMode = .byTruncatingHead
    rootLabel.identify("workspace.tree.root")
    sort.identify("workspace.tree.sort")
    sort.show(String(localized: "Sort files"), symbol: "arrow.up.arrow.down", iconOnly: true)
    sort.items = { [weak self] in
      guard let model = self?.model else { return [] }
      return FileTreeSort.allCases.map { order in
        WorkspaceCommand(title: order.title, symbol: order.symbol, isSelected: order == model.sort)
        { model.sort = order }
      }
    }
    folder.identify("workspace.tree.folder")
    folder.show(String(localized: "Folder actions"), symbol: "folder", iconOnly: true)
    folder.items = { [weak self] in self?.folderMenu?.items ?? [] }
    search.configureReturnKey(search: true)
    folderPath.configureReturnKey(go: true)
    search.changed = { [weak self] in self?.model?.filter = $0 }
    search.submitted = { [weak self] in
      if let model = self?.model { Task { await model.searchNow() } }
    }
    filters.invoke = { [weak self] in self?.model?.showsSearchFilters.toggle() }
    hiddenButton.invoke = { [weak self] in self?.model?.showsHidden.toggle() }
    reload.invoke = { [weak self] in self?.onRefresh?() }
    folderPath.submitted = { [weak self] in self?.openPath() }
    folderPath.escaped = { [weak self] in self?.onCancelFolder?() }
    open.invoke = { [weak self] in self?.openPath() }
    cancel.invoke = { [weak self] in self?.onCancelFolder?() }
    include.changed = { [weak self] in self?.model?.include = $0 }
    exclude.changed = { [weak self] in self?.model?.exclude = $0 }
    addSubviews([search, sort, filters, hiddenButton, reload])
  }

  private func openPath() { onOpenFolder?(folderPath.value) }

  func show(
    model: FileTreeModel, folderMenu: FileTreeFolderMenu, folderDraft: String?, isRefreshing: Bool,
    refresh: @escaping () -> Void, openFolder: @escaping (String) -> Void,
    cancelFolder: @escaping () -> Void, context: NativeViewContext
  ) {
    let focus = !hasDraft && folderDraft != nil
    (self.model, self.folderMenu, hasDraft, onRefresh, onOpenFolder, onCancelFolder) = (
      model, folderMenu, folderDraft != nil, refresh, openFolder, cancelFolder
    )
    use(context)
    rootLabel.align(rtl ? .right : .left)
    rootLabel.value = model.root
    display(rootLabel, when: !model.root.isEmpty)
    display(folder, when: folderMenu.isAvailable)
    if folderMenu.isAvailable {
      folder.setToolTip(
        folderMenu.source.absoluteLocation(of: model.root) ?? String(localized: "Folder actions"))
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
    hiddenButton.rename(
      showsHidden ? String(localized: "Hide hidden files") : String(localized: "Show hidden files"))
    let sortHelp = String(localized: "Sort files: \(model.sort.title)")
    sort.identify("workspace.tree.sort", label: sortHelp)
    sort.setToolTip(sortHelp)
    reload.isEnabled = !isRefreshing
    for view in [folderPath, open, cancel] as [NativeView] { display(view, when: hasDraft) }
    if focus, let path = folderDraft {
      folderPath.value = path
      folderPath.focus()
    }
    display(include, when: filtering)
    display(exclude, when: filtering)
    (include.value, exclude.value) = (model.include, model.exclude)
    requestLayout()
  }

  private var fieldHeight: CGFloat {
    platformValue(mac: 22, touch: max(34, ceil(search.contentSizeThatFits(width: 240).height)))
  }
  private var buttonSide: CGFloat { platformValue(mac: 24, touch: max(30, fieldHeight)) }
  private func visibleButtons() -> [NativeView] {
    [sort, filters, hiddenButton, reload] + (folderMenu?.isAvailable == true ? [folder] : [])
  }
  private func wrapsButtons(width: CGFloat) -> Bool {
    width - 16 - CGFloat(visibleButtons().count) * (buttonSide + 2) < 110
  }

  func height(for width: CGFloat) -> CGFloat {
    guard let model else { return 0 }
    return 14 + max(fieldHeight, 28) + (wrapsButtons(width: width) ? buttonSide + 4 : 0)
      + (model.root.isEmpty ? 0 : rootLabel.height(for: max(0, width - 16)) + 4)
      + (hasDraft ? fieldHeight + 4 : 0) + (model.showsSearchFilters ? 2 * (fieldHeight + 4) : 0)
  }

  override func placeContents() {
    guard let model else { return }
    let width = max(0, bounds.width - 16)
    let line = fieldHeight
    let searchHeight = max(line, 28)
    var top: CGFloat = 7
    func place(_ view: NativeView, _ left: CGFloat, _ span: CGFloat, height: CGFloat) {
      position(view, leading: 8 + left, top: top, width: max(0, span), height: height)
    }
    if !model.root.isEmpty {
      let height = rootLabel.height(for: width)
      place(rootLabel, 0, width, height: height)
      top += height + 4
    }
    let buttons = visibleButtons()
    let wrap = wrapsButtons(width: bounds.width)
    let stride = min(buttonSide + 2, width / CGFloat(max(1, buttons.count)))
    let searchWidth = wrap ? width : max(0, width - CGFloat(buttons.count) * stride - 2)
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
    if hasDraft {
      let cancelWidth = min(ceil(cancel.intrinsicContentSize.width) + 6, width / 3)
      let openWidth = min(ceil(open.intrinsicContentSize.width) + 6, width / 3)
      let pathWidth = max(0, width - cancelWidth - openWidth - 8)
      place(folderPath, 0, pathWidth, height: line)
      place(open, pathWidth + 4, openWidth, height: line)
      place(cancel, width - cancelWidth, cancelWidth, height: line)
      top += line + 4
    }
    if model.showsSearchFilters {
      place(include, 0, width, height: line)
      top += line + 4
      place(exclude, 0, width, height: line)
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
  /// Returns the SF Symbol name representing `name`.
  public static func symbol(forName name: String) -> String {
    switch name.lowercased().split(separator: ".").last.map(String.init) ?? "" {
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico", "svg": "photo"
    case "md", "markdown", "txt", "rst": "doc.text"
    case "json", "yaml", "yml", "toml", "plist", "xml": "curlybraces"
    case "zip", "gz", "tar", "tgz", "xz": "doc.zipper"
    case "pdf": "doc.richtext"
    case "xlsx", "parquet": "tablecells"
    default: "chevron.left.forwardslash.chevron.right"
    }
  }
}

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
          isEnabled: model.root != folder
        ) { Task { await model.showFolder(folder) } })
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
      items.append(.init(title: String(localized: "Copy Folder Path")) { Pasteboard.copy(root) })
      if let reveal = actions.reveal {
        items.append(
          .init(title: String(localized: "Reveal in \(PathMenu.fileManagerName)")) { reveal(root) })
      }
      if let open = actions.openExternally {
        items.append(.init(title: String(localized: "Open in Editor")) { open(root) })
      }
    }
    return items
  }
}

struct FileTreeStatus: Equatable {
  enum Action {
    case more
    case retry
    var title: String {
      self == .more ? String(localized: "Load more") : String(localized: "Retry")
    }
    func perform(in directory: String, model: FileTreeModel) async {
      if self == .more { await model.loadMore(directory) } else { await model.retry(directory) }
    }
  }
  var text = ""
  var symbol: String?
  var action: Action?
  var loading = false

  init?(_ content: FileTreeModel.RowContent) {
    switch content {
    case .entry, .match: return nil
    case .loading: (loading, text) = (true, String(localized: "Loading"))
    case .loadMore: action = .more
    case .empty: text = String(localized: "Empty folder")
    case .failure(let failure):
      (symbol, text, action) = (failure.symbol, failure.displayMessage, .retry)
    case .note(let note): text = note
    }
  }
}
