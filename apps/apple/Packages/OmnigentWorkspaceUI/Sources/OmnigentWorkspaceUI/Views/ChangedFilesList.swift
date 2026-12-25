public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// The session's changed files with their status and line counts. Selecting one opens its diff.
public struct ChangedFilesList: WorkspaceScreen {
  fileprivate let model: ChangesModel, source: any WorkspaceDataSource, actions: WorkspaceActions
  fileprivate let sandbox: WorkspaceListSandbox, onOpen: (ChangedFile) -> Void
  /// Creates a changed-files list screen.
  public init(model: ChangesModel, source: any WorkspaceDataSource, actions: WorkspaceActions, sandbox: WorkspaceListSandbox = .available, onOpen: @escaping (ChangedFile) -> Void) {
    (self.model, self.source, self.actions, self.sandbox, self.onOpen) = (model, source, actions, sandbox, onOpen)
  }
  /// Creates the native changed-files list.
  public func makeView() -> NativeView { makeBoundView(ChangedFilesPane(frame: .zero)) }
  /// Updates an existing changed-files list in place.
  public func update(_ view: NativeView, context: NativeViewContext?) { updateBoundView(view, as: ChangedFilesPane.self, context: context) { $0.show(self) } }
}
private final class ChangedFilesPane: WorkspaceSurface {
  private let picker = WorkspaceComparisonPicker(frame: .zero), fallback = WorkspaceNotice(frame: .zero)
  private let status = WorkspaceStatus(frame: .zero), summary = ChangeSummary(frame: .zero), more = WorkspaceNotice(frame: .zero)
  private let load = WorkspaceListLoader(), list = NativeListView<Int, Int>(style: .plain, scrolls: true)
  private let divider = NativeRule(), summaryDivider = NativeRule()
  private var settings: ChangedFilesList?, files: [ChangedFile] = [], rowHeights: (base: CGFloat, nested: CGFloat) = (26, 34)
  private var visible = false, choosing = false, hasFallback = false, hasMore = false, hasUpdated = false, updatingList = false, selection: String?
  private weak var listed: ChangesModel?
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.changes")
    configureList()
  }
  private func configureList() {
    list.configureSingleSelection(id: "workspace.changes.list", label: String(localized: "Changed files"), activation: platformValue(mac: .none, touch: .singleClick))
    list.showsSeparators = platformValue(mac: false, touch: true)
    list.disableTouchEstimates(sectionHeaderHeight: 0)
    list.reuseID = { _ in "changed-file" }
    rowHeights = changedFileRowHeights(minimum: 44)
    let estimate: CGFloat = platformValue(mac: 30, touch: 44)
    list.rowHeight = .measured(estimated: estimate) { [weak self] row, _ in
      guard let self, files.indices.contains(row) else { return estimate }
      return files[row].path.contains("/") ? rowHeights.nested : rowHeights.base
    }
    onAppearanceChange { [weak self] in
      guard let self else { return }
      rowHeights = changedFileRowHeights(minimum: 44)
      list.invalidateRowHeights()
    }
    list.contextMenu = { [weak self] row in
      guard let self, files.indices.contains(row), let settings else { return [] }
      return PathMenu(file: files[row], source: settings.source, actions: settings.actions).listActions
    }
    list.makeRow = { _ in ChangedFileRowView(frame: .zero) }
    list.configureRow = { [weak self] view, row, state in
      guard let self, let cell = view as? ChangedFileRowView, files.indices.contains(row) else { return }
      cell.show(files[row], download: settings?.actions.download, isSelected: state.isSelected)
      cell.pathMenu = { [weak self] file in self?.settings.map { PathMenu(file: file, source: $0.source, actions: $0.actions) } }
      cell.press = { [weak self] in platformValue(mac: false, touch: self?.activateTouchRow(row) ?? false) }
    }
    list.onSelectionChanged = { [weak self] selected in
      guard let self, !updatingList else { return }
      settings?.model.selection = selected.first.flatMap { files.indices.contains($0) ? files[$0].path : nil }
    }
    list.onActivate = { [weak self] row, _ in if let self, !updatingList { _ = activateTouchRow(row) } }
    list.onKeyDown = { [weak self] key in
      switch key {
      case .up: self?.settings?.model.moveSelection(by: -1)
      case .down: self?.settings?.model.moveSelection(by: 1)
      default: return false
      }
      return true
    }
  }
  private func activateTouchRow(_ row: Int) -> Bool {
    guard files.indices.contains(row) else { return false }
    list.requestFocus()
    list.setSelection([row])
    settings?.model.selection = files[row].path
    return true
  }
  override func attached(_ visible: Bool) {
    self.visible = visible
    if visible { refresh() } else {
      load.cancel()
      listed = nil
    }
  }
  func show(_ settings: ChangedFilesList) {
    self.settings = settings
    let model = settings.model
    if visible { load.update(settings.sandbox, model: model) { resumed in if resumed || model.state.failure?.kind == .runnerOffline || model.state == .idle { await model.reload() } } }
    choosing = model.features.branchPoint || model.choice != .automatic
    display([picker, divider], when: choosing)
    if choosing { picker.show(model, context: context) }
    hasFallback = choosing && model.fallback != nil
    if let reason = model.fallback { fallback.show("Showing uncommitted changes. " + reason, symbol: "info.circle") }
    display(fallback, when: hasFallback)
    let state = model.state
    if settings.sandbox.showsHint(loaded: state.value != nil, failure: state.failure) { status.sandbox(settings.sandbox) }
    else {
      switch state {
      case .idle, .loading: status.loading("Loading changes")
      case .failed(let failure): status.failure(failure) { Task { await model.reload() } }
      case .loaded(let list):
        if !list.files.isEmpty || list.hasMore {
          show(list, settings: settings)
          return
        }
        status.show("No Changes", symbol: "checkmark.circle", detail: "Files the agent creates, edits or deletes appear here.")
      }
    }
    listed = nil
    display(status, when: true)
    remove([summary, summaryDivider, more, list])
  }
  private func show(_ changes: ChangesList, settings: ChangedFilesList) {
    let model = settings.model, selectionChanged = selection != model.selection
    let (openSelected, moved) = (listed === model && selectionChanged, !hasUpdated || selectionChanged)
    (listed, selection, hasMore, hasUpdated) = (model, model.selection, changes.hasMore, true)
    status.removeFromSuperview()
    display([summary, summaryDivider, list], when: true)
    summary.show(changes.totals, context: context)
    if changes.hasMore { more.show(model.snapshot == nil ? "The server listed the first \(changes.files.count)." : "Some file names could not be displayed.", symbol: "ellipsis") }
    display(more, when: changes.hasMore)
    updatingList = true
    defer { updatingList = false }
    let old = files
    let heightsChanged = old != changes.files && old.count == changes.files.count && !zip(old, changes.files).allSatisfy { $0.path == $1.path || $0.path.contains("/") == $1.path.contains("/") }
    files = changes.files
    list.apply(sections: files.isEmpty ? [] : [NativeListSection(id: 0, rows: Array(files.indices))])
    if heightsChanged { list.invalidateRowHeights() }
    list.syncSelection(selection.flatMap { path in files.firstIndex { $0.path == path } }, moved: moved)
    if visible, openSelected, let file = files.first(where: { $0.path == selection }) { settings.onOpen(file) }
  }
  override func placeContents() {
    let width = bounds.width
    var top: CGFloat = 0
    if choosing {
      stackRow(picker, top: &top, width: width, height: picker.height)
      if hasFallback { stackRow(fallback, top: &top, width: width, height: fallback.height(for: width)) }
      stackRow(divider, top: &top, width: width, height: 1)
    }
    if listed == nil {
      status.place(x: 0, y: top, width: width, height: bounds.height - top)
      return
    }
    stackRow(summary, top: &top, width: width, height: summary.measuredHeight(width: width))
    stackRow(summaryDivider, top: &top, width: width, height: 1)
    let foot: CGFloat = hasMore ? more.height(for: width) : 0
    stackRow(list, top: &top, width: width, height: max(0, bounds.height - top - foot))
    if hasMore { stackRow(more, top: &top, width: width, height: foot) }
  }
}
private final class ChangeSummary: WorkspaceMeasuredSurface {
  private let title = WorkspaceLabel(style: .small, secondary: true, lines: 1)
  private let added = WorkspaceLabel(style: .caption, lines: 1), removed = WorkspaceLabel(style: .caption, lines: 1)
  private let badges = ["plus.square", "pencil.line", "minus.square"].map { (NativeIcon(symbol: $0), WorkspaceLabel(style: .caption, secondary: true, lines: 1)) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    let countFont = platformValue(mac: NativeFont.monospaced(size: 11), touch: WorkspaceTextStyle.caption.font)
    (added.textColor, removed.textColor, added.font, removed.font, title.font) = (
      .systemGreen, .systemRed, countFont, countFont, platformValue(mac: .systemFont(ofSize: 12, weight: .semibold), touch: .preferredFont(forTextStyle: .subheadline)))
    addSubviews([title, added, removed])
  }
  func show(_ totals: ChangeTotals, context: NativeViewContext) {
    use(context)
    (title.value, added.value, removed.value) = ("\(totals.files) changed", "+\(totals.linesAdded)", "-\(totals.linesRemoved)")
    for (badge, (value, name)) in zip(badges, [(totals.created, "created"), (totals.modified, "modified"), (totals.deleted, "deleted")]) {
      badge.1.value = value == 0 ? "" : String(value)
      badge.1.identify(nil, label: "\(value) \(name)")
      display([badge.0, badge.1], when: value > 0)
    }
  }
  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let (height, end) = (max(16, ceil(title.intrinsicContentSize.height)), width - 10)
    var (leading, top): (CGFloat, CGFloat) = (10, 6)
    func fit(_ size: CGFloat) { if leading > 10, leading + size > end { (top, leading) = (top + height + 4, 10) } }
    func put(_ child: NativeView, _ span: CGFloat, gap: CGFloat = 0) {
      if place { position(child, leading: leading, top: top, width: min(end - leading, span), height: height) }
      leading += span + gap
    }
    put(title, title.lineWidth, gap: 10)
    for (icon, label) in badges where !label.value.isEmpty {
      let size = label.lineWidth
      fit(18 + size)
      put(icon, 14, gap: 4)
      put(label, size, gap: 10)
    }
    let (plus, minus) = (added.lineWidth, removed.lineWidth)
    fit(plus + minus + 4)
    leading = max(leading, end - plus - minus - 4)
    put(added, plus, gap: 4)
    put(removed, minus)
    return CGSize(width: width, height: top + height + 6)
  }
}
private final class ChangedFileRowView: WorkspaceInteractiveRow {
  private let badge = WorkspaceLabel(lines: 1), name = WorkspaceLabel(lines: 1)
  private let folder = WorkspaceLabel(secondary: true, lines: 1), counts = WorkspaceLabel(lines: 1)
  let downloadButton = WorkspaceButton("", symbol: "arrow.down.circle", iconOnly: true)
  private(set) var file: ChangedFile?
  private var download: ((String) -> Void)?
  var pathMenu: ((ChangedFile) -> PathMenu?)?, press: (() -> Bool)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    badge.align(.center)
    badge.enableClipping()
    (badge.font, name.font, folder.font, folder.lineBreakMode, counts.font) = (
      .caption2Scaled(.monospaced(size: 10, weight: .bold)), platformValue(mac: .systemFont(ofSize: 12), touch: .preferredFont(forTextStyle: .caption1)),
      .caption2Scaled(.systemFont(ofSize: 10)), .byTruncatingHead, .caption2Scaled(.monospaced(size: 11)))
    onAppearanceChange { [weak self] in self?.updateBadge() }
    setMobileAccessibilityActions { [weak self] in self?.file.flatMap { self?.pathMenu?($0)?.menuItems } ?? [] }
    addHiddenChildren([badge, name, folder, counts])
    addSubview(downloadButton)
    downloadButton.invoke = { [weak self] in if let file = self?.file, file.status != .deleted { self?.download?(file.path) } }
    configureAccessibility(role: .group, isElement: true)
  }
  func show(_ file: ChangedFile, download: ((String) -> Void)?, isSelected: Bool) {
    self.download = download
    let hidesDownload = file.status == .deleted || download == nil
    if downloadButton.isHidden != hidesDownload {
      downloadButton.isHidden = hidesDownload
      requestLayout()
    }
    configureAccessibility(selected: isSelected)
    guard self.file != file else { return }
    self.file = file
    let title = WorkspacePaths.name(of: file.path)
    badge.value = file.status.badge
    updateBadge()
    var attrs: [NSAttributedString.Key: Any] = [.font: name.font ?? NativeFont.systemFont(ofSize: 12)]
    if file.status == .deleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    name.attributedText = NSAttributedString(string: title, attributes: attrs)
    folder.value = WorkspacePaths.directory(of: file.path)
    folder.isHidden = folder.value.isEmpty
    let changes = diffCountsText(added: file.linesAdded, removed: file.linesRemoved, font: counts.font ?? .monospaced(size: 11))
    counts.attributedText = changes
    configureAccessibility(id: "workspace.changes.row." + file.path, label: "\(file.status.label) \(file.path)", value: changes.string, selected: isSelected)
    let downloadTitle = "Download " + title
    downloadButton.identify("workspace.row.download." + file.path, label: downloadTitle)
    downloadButton.setToolTip(downloadTitle)
    requestLayout()
  }
  override func performAccessibilityActivate() -> Bool { press?() ?? false }
  private func updateBadge() {
    guard let file else { return }
    let color = WorkspaceTheme.statusColor(file.status)
    badge.textColor = color
    badge.setSurface(background: color.withAlphaComponent(0.14), cornerRadius: 4)
  }
  override func arrange(in rect: CGRect) {
    let badgeSide = max(16, badge.lineHeight(minimum: 13) + 3), nameStart = 16 + badgeSide
    placeCentered(badge, leading: 8, width: badgeSide, height: badgeSide, in: rect)
    var trailing = rect.width - 8
    if !downloadButton.isHidden {
      trailing -= 20
      placeCentered(downloadButton, leading: trailing, width: 20, height: 20, in: rect)
      trailing -= 4
    }
    let countWidth = min(counts.lineWidth, max(0, trailing - nameStart))
    placeCentered(counts, leading: trailing - countWidth, width: countWidth, height: counts.lineHeight(minimum: 16), in: rect)
    let (textWidth, nameHeight) = (max(0, trailing - countWidth - 4 - nameStart), name.lineHeight(minimum: 16))
    let folderHeight = folder.isHidden ? 0 : folder.lineHeight(minimum: 12), top = (rect.height - nameHeight - folderHeight) / 2
    placeLeading(name, leading: nameStart, top: top, width: textWidth, height: nameHeight, in: rect)
    if !folder.isHidden { placeLeading(folder, leading: nameStart, top: top + nameHeight, width: textWidth, height: folderHeight, in: rect) }
  }
}
