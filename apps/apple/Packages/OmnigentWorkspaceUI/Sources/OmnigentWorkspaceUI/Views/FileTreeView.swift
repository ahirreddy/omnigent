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
  fileprivate let model: FileTreeModel, source: any WorkspaceDataSource, actions: WorkspaceActions
  fileprivate let sandbox: WorkspaceListSandbox, openFile: ((WorkspaceEntry) -> Void)?
  /// Creates a file tree screen.
  public init(model: FileTreeModel, source: any WorkspaceDataSource, actions: WorkspaceActions, sandbox: WorkspaceListSandbox = .available, openFile: ((WorkspaceEntry) -> Void)? = nil) {
    (self.model, self.source, self.actions, self.sandbox, self.openFile) = (model, source, actions, sandbox, openFile)
  }
  /// Creates the native file tree.
  public func makeView() -> NativeView { makeBoundView(FileTreePane(frame: .zero)) }
  /// Updates an existing file tree in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: FileTreePane.self, context: context) { $0.show(self) } }
}
private final class FileTreePane: WorkspaceSurface {
  private let rootLabel = WorkspaceLabel(style: .caption, lines: 1), divider = NativeRule(), status = WorkspaceStatus(frame: .zero)
  private let search = WorkspaceInput(String(localized: "Find files by name"), id: "workspace.tree.filter", label: String(localized: "Find files by name"))
  private let sort = WorkspaceMenuButton(), folder = WorkspaceMenuButton()
  private let filters = WorkspaceButton(String(localized: "Search filters"), symbol: "line.3.horizontal.decrease.circle", id: "workspace.tree.searchFilters", iconOnly: true)
  private let hiddenButton = WorkspaceButton(String(localized: "Show hidden files"), symbol: "eye", id: "workspace.tree.hidden", iconOnly: true)
  private let reload = WorkspaceButton(String(localized: "Refresh files"), symbol: "arrow.clockwise", id: "workspace.tree.refresh", iconOnly: true)
  private let folderPath = WorkspaceInput("Folder path", id: "workspace.tree.folderPath")
  private let open = WorkspaceButton("Open", id: "workspace.tree.openFolder"), cancel = WorkspaceButton("Cancel", id: "workspace.tree.cancelFolder")
  private let include = WorkspaceInput("Files to include, e.g. src/**, *.ts", id: "workspace.tree.include")
  private let exclude = WorkspaceInput("Files to exclude, e.g. **/test/**", id: "workspace.tree.exclude")
  private let list = NativeListView<Int, String>(style: .plain, scrolls: true), load = WorkspaceListLoader()
  private var tree: FileTreeView?, rows: [FileTreeModel.Row] = [], rowByID: [String: FileTreeModel.Row] = [:]
  private var currentSelection: String?, folderDraft: String?, preparation: Task<Void, Never>?, refreshTask: Task<Void, Never>?
  private var updatingList = false, hasDraft = false, folderAvailable = false, couldBrowse = false, visible = false, listing = false
  private weak var configured: FileTreeModel?
  override init(frame: CGRect) {
    super.init(frame: frame)
    configureToolbar()
    configureList()
    divider.isHidden = platformValue(mac: true, touch: false)
    if !divider.isHidden { addSubview(divider) }
  }
  private func configureToolbar() {
    rootLabel.lineBreakMode = .byTruncatingHead
    rootLabel.identify("workspace.tree.root")
    sort.identify("workspace.tree.sort")
    sort.show(String(localized: "Sort files"), symbol: "arrow.up.arrow.down", iconOnly: true)
    sort.items = { [weak self] in
      guard let model = self?.tree?.model else { return [] }
      return FileTreeSort.allCases.map { order in WorkspaceCommand(title: order.title, symbol: order.symbol, isSelected: order == model.sort) { model.sort = order } }
    }
    folder.identify("workspace.tree.folder")
    folder.show(String(localized: "Folder actions"), symbol: "folder", iconOnly: true)
    folder.items = { [weak self] in self?.folderCommands() ?? [] }
    search.configureReturnKey(search: true)
    folderPath.configureReturnKey(go: true)
    (search.changed, search.submitted) = ({ [weak self] in self?.tree?.model.filter = $0 }, { [weak self] in if let model = self?.tree?.model { Task { await model.searchNow() } } })
    filters.invoke = { [weak self] in self?.tree?.model.showsSearchFilters.toggle() }
    hiddenButton.invoke = { [weak self] in self?.tree?.model.showsHidden.toggle() }
    reload.invoke = { [weak self] in if let model = self?.tree?.model { self?.refreshFiles(model) } }
    (folderPath.submitted, folderPath.escaped) = ({ [weak self] in self?.openDraftFolder() }, { [weak self] in self?.closeFolder() })
    open.invoke = { [weak self] in self?.openDraftFolder() }
    cancel.invoke = { [weak self] in self?.closeFolder() }
    (include.changed, exclude.changed) = ({ [weak self] in self?.tree?.model.include = $0 }, { [weak self] in self?.tree?.model.exclude = $0 })
    addSubviews([search, sort, filters, hiddenButton, reload])
  }
  private func configureList() {
    list.configureSingleSelection(id: "workspace.tree", label: String(localized: "Files"))
    list.contentInsets = platformValue(mac: ContentInsets(bottom: 8), touch: ContentInsets(top: 4, bottom: 4))
    updateRowHeight()
    onAppearanceChange { [weak self] in self?.updateRowHeight() }
    (list.reuseID, list.canSelect) = ({ [weak self] in self?.rowByID[$0]?.entry == nil ? "file-tree-status" : "file-tree-entry" }, { [weak self] in self?.rowByID[$0]?.entry != nil })
    list.makeRow = { $0 == "file-tree-entry" ? FileTreeRowView(frame: .zero) : FileTreeStatusRow(frame: .zero) }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = rowByID[id] else { return }
      if let entry = row.entry, let cell = view as? FileTreeRowView {
        (cell.open, cell.toggle, cell.pathActions) = ({ [weak self] in self?.activate($0) },
          { [weak self] path in if let model = self?.tree?.model { Task { await model.toggle(path) } } },
          { [weak self] in self?.pathMenu(for: entry)?.menuItems ?? [] })
        cell.show(entry, row: row, download: tree?.actions.download, isSelected: state.isSelected)
      } else if let cell = view as? FileTreeStatusRow, let model = tree?.model { cell.show(row, model: model) }
    }
    list.onSelectionChanged = { [weak self] selected in
      guard let self, !updatingList else { return }
      tree?.model.selection = selected.first.flatMap { rowByID[$0]?.entry?.path }
    }
    list.onActivate = { [weak self] id, _ in if let self, !updatingList, let entry = rowByID[id]?.entry { activate(entry) } }
    list.onKeyDown = { [weak self] in self?.handleKey($0) ?? false }
    list.contextMenu = { [weak self] id in self?.rowByID[id]?.entry.flatMap { self?.pathMenu(for: $0)?.listActions } ?? [] }
  }
  private func updateRowHeight() {
    list.rowHeight = .fixed(scaledCaptionRowHeight(22))
    list.disableTouchEstimates()
  }
  override func attached(_ visible: Bool) {
    self.visible = visible
    if visible { refresh() } else {
      load.cancel()
      preparation?.cancel()
      preparation = nil
    }
  }
  func show(_ tree: FileTreeView) {
    self.tree = tree
    let model = tree.model
    if configured !== model {
      configured = model
      preparation?.cancel()
      refreshTask?.cancel()
      (preparation, refreshTask, folderDraft, hasDraft, couldBrowse) = (nil, nil, nil, false, false)
    }
    if visible {
      if preparation == nil { preparation = Task { await tree.source.prepareFolderNavigation() } }
      load.update(tree.sandbox, model: model) { resumed in
        if resumed || model.rootFailure?.kind == .runnerOffline { await model.retry(model.root) } else { await model.loadRoot() }
      }
    }
    if couldBrowse && !tree.source.canBrowseHost {
      folderDraft = nil
      Task { await model.dismissHostFolders() }
    }
    couldBrowse = tree.source.canBrowseHost
    updateToolbar(model: model, source: tree.source)
    listing = false
    if tree.sandbox.showsHint(loaded: model.hasLoadedRoot, failure: model.rootFailure) { status.sandbox(tree.sandbox) }
    else if let failure = model.rootFailure { status.failure(failure) { Task { await model.retry(model.root) } } }
    else { listing = true }
    display(status, when: !listing)
    display(list, when: listing)
    if listing { updateList(model) }
  }
  private func updateToolbar(model: FileTreeModel, source: any WorkspaceDataSource) {
    let focus = !hasDraft && folderDraft != nil, (filtering, showsHidden) = (model.showsSearchFilters, model.showsHidden)
    hasDraft = folderDraft != nil
    folderAvailable = source.canBrowseHost || model.activePath != nil || !model.root.isEmpty || source.absoluteLocation(of: model.root) != nil
    rootLabel.align(rtl ? .right : .left)
    (rootLabel.value, search.value, reload.isEnabled) = (model.root, model.filter, refreshTask == nil)
    display(rootLabel, when: !model.root.isEmpty)
    display(folder, when: folderAvailable)
    if folderAvailable { folder.setToolTip(source.absoluteLocation(of: model.root) ?? String(localized: "Folder actions")) }
    filters.toggle(filtering)
    filters.setSymbol(filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
    filters.setHelp(filtering ? String(localized: "Hide search filters") : String(localized: "Show search filters"))
    hiddenButton.toggle(showsHidden)
    hiddenButton.setLabel(showsHidden ? String(localized: "Hide hidden files") : String(localized: "Show hidden files"), symbol: showsHidden ? "eye.slash" : "eye")
    let sortHelp = String(localized: "Sort files: \(model.sort.title)")
    sort.identify("workspace.tree.sort", label: sortHelp)
    sort.setToolTip(sortHelp)
    display([folderPath, open, cancel], when: hasDraft)
    if focus, let path = folderDraft {
      folderPath.value = path
      folderPath.focus()
    }
    display([include, exclude], when: filtering)
    (include.value, exclude.value) = (model.include, model.exclude)
  }
  private func updateList(_ model: FileTreeModel) {
    updatingList = true
    defer { updatingList = false }
    let newRows = model.rows
    if rows != newRows {
      rows = newRows
      rowByID = Dictionary(newRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    list.apply(sections: newRows.isEmpty ? [] : [NativeListSection(id: 0, rows: newRows.map(\.id))])
    let nextSelection = model.selection, moved = currentSelection != nextSelection
    currentSelection = nextSelection
    list.syncSelection(nextSelection.flatMap { rowByID[$0] != nil ? $0 : nil }, moved: moved)
  }
  private func folderCommands() -> [WorkspaceCommand] {
    guard let tree else { return [] }
    let (model, source) = (tree.model, tree.source)
    var items: [WorkspaceCommand] = []
    if let active = model.activePath {
      let folder = WorkspacePaths.directory(of: active)
      items += [
        .init(title: String(localized: "Reveal Active File in Tree"), symbol: "scope") { Task { await model.reveal(active) } },
        .init(title: String(localized: "Show Active File’s Folder as Tree Root"), symbol: "folder", isEnabled: model.root != folder) { Task { await model.showFolder(folder) } },
      ]
    }
    if source.canBrowseHost {
      items.append(.init(title: String(localized: "Go to Folder…"), symbol: "folder") { [weak self] in
        self?.folderDraft = source.absoluteLocation(of: model.root) ?? (model.root.isEmpty ? source.workingFolder ?? "" : model.root)
        self?.refresh()
      })
    }
    if let parent = model.parentFolder { items.append(.init(title: String(localized: "Go to Parent Folder"), symbol: "arrow.up") { Task { await model.showFolder(parent) } }) }
    if !model.root.isEmpty { items.append(.init(title: String(localized: "Back to Working Folder"), symbol: "folder") { Task { await model.showFolder("") } }) }
    if let root = source.absoluteLocation(of: model.root) {
      items.append(.init(title: String(localized: "Copy Folder Path")) { Pasteboard.copy(root) })
      if let reveal = tree.actions.reveal { items.append(.init(title: String(localized: "Reveal in \(PathMenu.fileManagerName)")) { reveal(root) }) }
      if let open = tree.actions.openExternally { items.append(.init(title: String(localized: "Open in Editor")) { open(root) }) }
    }
    return items
  }
  private func pathMenu(for entry: WorkspaceEntry) -> PathMenu? { tree.map { PathMenu(entry: entry, model: $0.model, source: $0.source, actions: $0.actions) } }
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
  private func openDraftFolder() {
    let path = folderPath.value
    closeFolder()
    if let model = tree?.model { Task { await model.showFolder(path) } }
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
    guard let model = tree?.model else { return }
    let (fullWidth, width) = (bounds.width, max(0, bounds.width - 16))
    let line = platformValue(mac: CGFloat(22), touch: max(34, ceil(search.contentSizeThatFits(width: 240).height)))
    let (searchHeight, buttonSide) = (max(line, 28), platformValue(mac: CGFloat(24), touch: max(30, line)))
    var top: CGFloat = 7
    func put(_ view: NativeView, _ left: CGFloat, _ span: CGFloat, height: CGFloat) { position(view, leading: 8 + left, top: top, width: max(0, span), height: height) }
    if !model.root.isEmpty {
      let height = rootLabel.height(for: width)
      put(rootLabel, 0, width, height: height)
      top += height + 4
    }
    let buttons: [NativeView] = [sort, filters, hiddenButton, reload] + (folderAvailable ? [folder] : [])
    let wrap = fullWidth - 16 - CGFloat(buttons.count) * (buttonSide + 2) < 110
    let stride = min(buttonSide + 2, width / CGFloat(max(1, buttons.count)))
    let searchWidth = wrap ? width : max(0, width - CGFloat(buttons.count) * stride - 2)
    search.placeholder = searchWidth < 156 ? String(localized: "Find files") : String(localized: "Find files by name")
    put(search, 0, searchWidth, height: searchHeight)
    let buttonY = wrap ? top + searchHeight + 4 : top + floor((searchHeight - buttonSide) / 2)
    for (index, button) in buttons.enumerated() {
      let side = min(buttonSide, stride)
      let start = wrap ? CGFloat(index) * stride : width - CGFloat(buttons.count - index) * stride + (stride - side) / 2
      position(button, leading: 8 + start, top: buttonY, width: side, height: side)
    }
    top += searchHeight + (wrap ? buttonSide + 8 : 4)
    if hasDraft {
      let (cancelWidth, openWidth) = (min(ceil(cancel.intrinsicContentSize.width) + 6, width / 3), min(ceil(open.intrinsicContentSize.width) + 6, width / 3))
      let pathWidth = max(0, width - cancelWidth - openWidth - 8)
      put(folderPath, 0, pathWidth, height: line)
      put(open, pathWidth + 4, openWidth, height: line)
      put(cancel, width - cancelWidth, cancelWidth, height: line)
      top += line + 4
    }
    if model.showsSearchFilters {
      for field in [include, exclude] {
        put(field, 0, width, height: line)
        top += line + 4
      }
    }
    top = min(top + 3, bounds.height)
    if !divider.isHidden { stackRow(divider, top: &top, width: fullWidth, height: 1) }
    (listing ? list : status).place(x: 0, y: top, width: fullWidth, height: max(0, bounds.height - top))
  }
}
typealias MacFileTreeCell = FileTreeRowView
final class FileTreeRowView: WorkspaceInteractiveRow {
  private(set) var disclosure: NativeButton?, downloadButton: NativeButton?, row: FileTreeModel.Row?
  private let icon = NativeIcon(), name = WorkspaceLabel(style: .body, lines: 1), detail = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  var open: ((WorkspaceEntry) -> Void)?, toggle: ((String) -> Void)?, pathActions: (() -> [WorkspaceCommand])?
  private var download: ((String) -> Void)?, iconSymbol: String?, disclosureTitle: String?, showsMatchStyle = false, expandedFolder = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    name.font = platformValue(mac: WorkspaceTextStyle.body.font, touch: .preferredFont(forTextStyle: .caption1))
    addHiddenChildren([icon, name, detail])
    configureAccessibility(role: .button, isElement: true)
    setMobileAccessibilityActions { [weak self] in
      guard let self else { return [] }
      var actions = pathActions?() ?? []
      if let title = disclosureTitle, disclosure?.isHidden == false {
        actions.insert(WorkspaceCommand(title: title) { [weak self] in if let path = self?.row?.entry?.path { self?.toggle?(path) } }, at: 0)
      }
      return actions
    }
  }
  func show(_ entry: WorkspaceEntry, row: FileTreeModel.Row, download: ((String) -> Void)?, isSelected: Bool) {
    self.download = download
    let showsDownload = download != nil && !entry.kind.isDirectory, downloadChanged = (downloadButton?.isHidden == false) != showsDownload
    configureAccessibility(selected: isSelected)
    guard self.row != row || downloadChanged else { return }
    let oldRow = self.row
    self.row = row
    updateDownload(entry, visible: showsDownload, changed: downloadChanged)
    let (isMatch, expanded): (Bool, Bool) = if case .entry(_, let isExpanded) = row.content { (false, isExpanded) } else { (true, false) }
    let styleChanged = oldRow == nil || showsMatchStyle != isMatch
    if styleChanged {
      (showsMatchStyle, name.lineBreakMode, detail.font, detail.lineBreakMode) = (
        isMatch, isMatch ? .byTruncatingTail : .byTruncatingMiddle,
        isMatch ? .systemFont(ofSize: 10) : .monospacedDigit(size: 10), isMatch ? .byTruncatingHead : .byClipping)
      detail.align(isMatch ? .natural : .right)
    }
    name.value = entry.name
    if isMatch { detail.value = row.directory }
    else if oldRow?.entry?.size != entry.size || oldRow?.entry?.kind != entry.kind || styleChanged {
      detail.value = entry.kind.isDirectory ? "" : (entry.size?.formatted(.byteCount(style: .file)) ?? "")
    }
    let symbol = entry.treeSymbol(expanded: expanded)
    if symbol != iconSymbol {
      iconSymbol = symbol
      icon.show(symbol: symbol, tintColor: .secondaryLabel)
    }
    updateDisclosure(entry, isMatch: isMatch, expanded: expanded, downloadChanged: oldRow == nil || downloadChanged)
    let value = [detail.value, disclosure?.isHidden == false ? (expanded ? String(localized: "Expanded") : String(localized: "Collapsed")) : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    configureAccessibility(id: "workspace.tree.row." + entry.path, label: entry.name, value: value, selected: isSelected)
    requestLayout()
  }
  private func ensureButton(_ slot: inout NativeButton?, symbol: String, setup: (NativeButton) -> Void = { _ in }, action: @escaping @MainActor () -> Void) -> NativeButton {
    if let existing = slot { return existing }
    let button = WorkspaceButton("", symbol: symbol, iconOnly: true, pressed: action)
    setup(button)
    addSubview(button)
    slot = button
    return button
  }
  private func updateDownload(_ entry: WorkspaceEntry, visible: Bool, changed: Bool) {
    if visible {
      let button = ensureButton(&downloadButton, symbol: "arrow.down.circle") { [weak self] in if let entry = self?.row?.entry, !entry.kind.isDirectory { self?.download?(entry.path) } }
      let title = "Download " + entry.name
      button.identify("workspace.row.download." + entry.path, label: title)
      button.setToolTip(title)
    }
    if changed { downloadButton?.isHidden = !visible }
  }
  private func updateDisclosure(_ entry: WorkspaceEntry, isMatch: Bool, expanded: Bool, downloadChanged: Bool) {
    let showsFolder = entry.kind.isDirectory && !isMatch, wasHidden = disclosure?.isHidden != false
    if showsFolder { _ = ensureButton(&disclosure, symbol: "chevron.forward", setup: { $0.styleDisclosure() }) { [weak self] in if let path = self?.row?.entry?.path { self?.toggle?(path) } } }
    if wasHidden == showsFolder { disclosure?.isHidden = !showsFolder }
    if showsFolder, wasHidden || expandedFolder != expanded {
      expandedFolder = expanded
      disclosure?.setSymbol(expanded ? "chevron.down" : "chevron.forward")
    }
    let title = showsFolder ? (expanded ? String(localized: "Collapse \(entry.name)") : String(localized: "Expand \(entry.name)")) : nil
    guard title != disclosureTitle || downloadChanged else { return }
    disclosureTitle = title
    if let title { disclosure?.identify(nil, label: title) }
    var actions: [(String, @MainActor () -> Bool)] = []
    if let title {
      actions.append((title, { [weak self] in
        guard let path = self?.row?.entry?.path else { return false }
        self?.toggle?(path)
        return true
      }))
    }
    if downloadButton?.isHidden == false {
      actions.append(("Download", { [weak self] in
        guard let entry = self?.row?.entry, !entry.kind.isDirectory else { return false }
        self?.download?(entry.path)
        return true
      }))
    }
    setMacAccessibilityActions(actions)
  }
  override func performAccessibilityActivate() -> Bool {
    guard let entry = row?.entry, let open else { return false }
    open(entry)
    return true
  }
  override func arrange(in rect: CGRect) {
    guard let row else { return }
    let indent = min(CGFloat(row.depth) * 14 + 12, max(12, rect.width - 80))
    if let disclosure { placeCentered(disclosure, leading: indent, width: 16, height: 24, in: rect) }
    placeCentered(icon, leading: indent + 20, width: 16, height: 16, in: rect)
    let (leading, end) = (indent + 40, rect.width - (downloadButton?.isHidden == false ? 28 : 10))
    if let downloadButton { placeCentered(downloadButton, leading: rect.width - 22, width: 20, height: 20, in: rect) }
    let (available, nameHeight, detailHeight) = (max(0, end - leading), name.lineHeight(minimum: 18), detail.lineHeight(minimum: 15))
    if case .match = row.content {
      let title = min(available, name.lineWidth)
      placeCentered(name, leading: leading, width: title, height: nameHeight, in: rect)
      placeCentered(detail, leading: leading + title + 4, width: available - title - 4, height: detailHeight, in: rect)
    } else {
      let detailWidth = min(detail.lineWidth, available)
      placeCentered(name, leading: leading, width: max(0, available - (detailWidth > 0 ? detailWidth + 4 : 0)), height: nameHeight, in: rect)
      placeCentered(detail, leading: end - detailWidth, width: detailWidth, height: detailHeight, in: rect)
    }
  }
}
private final class FileTreeStatusRow: NativeLayoutView {
  private let spinner = NativeSpinner(size: .mini, spinning: false), icon = NativeIcon()
  private let label = WorkspaceLabel(style: .caption, secondary: true, lines: 1), button = WorkspaceButton("", role: .link)
  private var indentation: CGFloat = 8, content: FileTreeModel.RowContent?, directory = ""
  private weak var model: FileTreeModel?
  override init(frame: CGRect) {
    super.init(frame: frame)
    button.setAccentLinkStyle()
    button.invoke = { [weak self] in
      guard let self, let model, let content else { return }
      let path = directory
      Task {
        if case .loadMore = content { await model.loadMore(path) }
        else if case .failure = content { await model.retry(path) }
      }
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
    guard content != row.content else { return }
    let config: (String, String?, String?, Bool)? = switch row.content {
      case .entry, .match: nil
      case .loading: (String(localized: "Loading"), nil, nil, true)
      case .loadMore: ("", nil, String(localized: "Load more"), false)
      case .empty: (String(localized: "Empty folder"), nil, nil, false)
      case .failure(let failure): (failure.displayMessage, failure.symbol, String(localized: "Retry"), false)
      case .note(let note): (note, nil, nil, false)
      }
    guard let (text, symbol, actionTitle, loading) = config else { return }
    content = row.content
    (label.value, label.isHidden, icon.isHidden, spinner.isSpinning, spinner.isHidden, button.isHidden) = (text, text.isEmpty, symbol == nil, loading, !loading, actionTitle == nil)
    icon.show(symbol: symbol, tintColor: .systemOrange)
    button.setTitle(actionTitle ?? "")
    setToolTip(text.isEmpty ? nil : text)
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
    place(label, width: min(label.lineWidth, max(0, rect.width - leading - (button.isHidden ? 0 : buttonWidth + 5) - 5)), height: 18)
    place(button, width: buttonWidth, height: 20)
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
