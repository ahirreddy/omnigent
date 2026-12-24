public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The session's changed files with their status and line counts. Selecting one opens its diff.
public struct ChangedFilesList: WorkspaceScreen {
  fileprivate let model: ChangesModel
  fileprivate let source: any WorkspaceDataSource
  fileprivate let actions: WorkspaceActions
  fileprivate let sandbox: WorkspaceListSandbox
  fileprivate let onOpen: (ChangedFile) -> Void

  /// Creates a changed-files list screen.
  public init(
    model: ChangesModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
    sandbox: WorkspaceListSandbox = .available, onOpen: @escaping (ChangedFile) -> Void
  ) {
    self.model = model
    self.source = source
    self.actions = actions
    self.sandbox = sandbox
    self.onOpen = onOpen
  }

  /// Creates the native changed-files list.
  public func makeView() -> NativeView { makeBoundView(ChangedFilesPane(frame: .zero)) }

  /// Updates an existing changed-files list in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    updateBoundView(view, as: ChangedFilesPane.self, context: context) { $0.show(self) }
  }
}

private final class ChangedFilesPane: WorkspaceSurface {
  private let picker = WorkspaceComparisonPicker(frame: .zero)
  private let fallback = WorkspaceNotice(frame: .zero)
  private let status = WorkspaceStatus(frame: .zero)
  private let summary = ChangeSummary(frame: .zero)
  private let more = WorkspaceNotice(frame: .zero)
  private let load = WorkspaceListLoader()
  private var visible = false
  private var choosing = false
  private var hasFallback = false
  private var hasMore = false
  private weak var listed: ChangesModel?
  private var selection: String?
  private let table = ChangedFilesTable(frame: .zero)
  private let divider = NativeRule()
  private let summaryDivider = NativeRule()

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.changes")
  }

  override func attached(_ visible: Bool) {
    self.visible = visible
    if visible {
      refresh()
    } else {
      load.cancel()
      listed = nil
    }
  }

  func show(_ settings: ChangedFilesList) {
    let model = settings.model
    if visible {
      load.update(settings.sandbox, model: model) { resumed in
        if resumed || model.state.failure?.kind == .runnerOffline {
          await model.reload()
        } else if case .idle = model.state {
          await model.reload()
        }
      }
    }
    choosing = model.features.branchPoint || model.choice != .automatic
    display(picker, when: choosing)
    display(divider, when: choosing)
    if choosing { picker.show(model, context: context) }
    hasFallback = choosing && model.fallback != nil
    if let reason = model.fallback {
      fallback.show("Showing uncommitted changes. " + reason, symbol: "info.circle")
    }
    display(fallback, when: hasFallback)
    let state = model.state
    if settings.sandbox.showsHint(loaded: state.value != nil, failure: state.failure) {
      status.sandbox(settings.sandbox)
    } else {
      switch state {
      case .idle, .loading: status.loading("Loading changes")
      case .failed(let failure): status.failure(failure) { Task { await model.reload() } }
      case .loaded(let list):
        if !list.files.isEmpty || list.hasMore {
          show(list, settings: settings)
          return
        }
        status.show(
          "No Changes", symbol: "checkmark.circle",
          detail: "Files the agent creates, edits or deletes appear here.")
      }
    }
    listed = nil
    display(status, when: true)
    summary.removeFromSuperview()
    summaryDivider.removeFromSuperview()
    more.removeFromSuperview()
    table.removeFromSuperview()
  }

  private func show(_ list: ChangesList, settings: ChangedFilesList) {
    let model = settings.model
    let changed = listed === model && selection != model.selection
    listed = model
    selection = model.selection
    status.removeFromSuperview()
    display(summary, when: true)
    summary.show(list.totals, context: context)
    display(summaryDivider, when: true)
    hasMore = list.hasMore
    if list.hasMore {
      let note =
        model.snapshot == nil
        ? "The server listed the first \(list.files.count)."
        : "Some file names could not be displayed."
      more.show(note, symbol: "ellipsis")
    }
    display(more, when: list.hasMore)
    display(table, when: true)
    table.update(
      .init(
        files: list.files, selection: selection, select: { model.selection = $0 },
        move: model.moveSelection(by:), source: settings.source, actions: settings.actions),
      minimumHeight: 44)
    if visible, changed, let file = list.files.first(where: { $0.path == selection }) {
      settings.onOpen(file)
    }
  }

  override func placeContents() {
    let width = bounds.width
    var top: CGFloat = 0
    func place(_ child: NativeView, _ height: CGFloat) {
      child.place(x: 0, y: top, width: width, height: height)
      top += height
    }
    if choosing {
      place(picker, picker.height)
      if hasFallback { place(fallback, fallback.height(for: width)) }
      place(divider, 1)
    }
    if listed == nil {
      place(status, bounds.height - top)
      return
    }
    place(summary, summary.height(for: width))
    place(summaryDivider, 1)
    let foot: CGFloat = hasMore ? more.height(for: width) : 0
    let remaining = max(0, bounds.height - top - foot)
    place(table, remaining)
    if hasMore { place(more, foot) }
  }
}

struct ChangedFilesContent {
  let files: [ChangedFile]
  let selection: String?
  let select: (String?) -> Void
  let move: (Int) -> Void
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
}

final class ChangedFilesTable: NativeLayoutView {
  let list = NativeListView<Int, Int>(style: .plain, scrolls: true)
  private var files: [ChangedFile] = []
  private var currentSelection: String?
  private var hasUpdated = false
  private var updating = false
  private var select: ((String?) -> Void)?
  private var move: ((Int) -> Void)?
  private var source: (any WorkspaceDataSource)?
  private var actions = WorkspaceActions.none

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.selectionMode = .single(allowsEmpty: true)
    list.allowsInnerControlFocus = true
    list.preserveScrollAnchor = true
    list.reuseID = { _ in "changed-file" }
    list.tableView.configureAccessibility(
      id: "workspace.changes.list", label: String(localized: "Changed files"))
    list.contextMenu = { [weak self] row in
      guard let self, files.indices.contains(row), let source else { return [] }
      return PathMenu(file: files[row], source: source, actions: actions).listActions
    }
    list.makeRow = { _ in ChangedFileRowView(frame: .zero) }
    list.configureRow = { [weak self] view, row, state in
      guard let self, let cell = view as? ChangedFileRowView, files.indices.contains(row) else {
        return
      }
      cell.show(files[row], download: actions.download, isSelected: state.isSelected)
      cell.pathMenu = { [weak self] file in self?.pathMenu(for: file) }
      cell.press = { [weak self] in self?.activateTouchRow(row) ?? false }
    }
    list.onSelectionChanged = { [weak self] selected in
      guard let self, !updating else { return }
      let path = selected.first.flatMap { files.indices.contains($0) ? files[$0].path : nil }
      select?(path)
    }
    list.onKeyDown = { [weak self] key in
      switch key {
      case .up:
        self?.move?(-1)
        return true
      case .down:
        self?.move?(1)
        return true
      default: return false
      }
    }
    configurePlatformList()
  }

  func update(_ next: ChangedFilesContent, minimumHeight: CGFloat = 44) {
    updating = true
    defer { updating = false }
    let old = files
    let moved = !hasUpdated || currentSelection != next.selection
    let changed = old != next.files
    hasUpdated = true
    currentSelection = next.selection
    select = next.select
    move = next.move
    source = next.source
    actions = next.actions
    updateMinimumHeight(minimumHeight)

    let heightsChanged =
      changed && old.count == next.files.count
      && !zip(old, next.files).allSatisfy {
        $0.path == $1.path || $0.path.contains("/") == $1.path.contains("/")
      }

    files = next.files
    let sections = files.isEmpty ? [] : [NativeListSection(id: 0, rows: Array(files.indices))]
    list.apply(sections: sections)
    if heightsChanged { list.invalidateRowHeights() }

    let targetRow = next.selection.flatMap { path in files.firstIndex { $0.path == path } }
    list.setSelection(targetRow.map { [$0] } ?? [])
    if moved, let targetRow { list.reveal(targetRow, position: .nearest) }
  }

  override func arrange(in rect: CGRect) { list.place(in: rect) }

  private func pathMenu(for file: ChangedFile) -> PathMenu? {
    guard let source else { return nil }
    return PathMenu(file: file, source: source, actions: actions)
  }

  #if os(macOS)
    private func configurePlatformList() {
      list.rowHeight = .measured(estimated: 30) { [weak self] row, _ in
        guard let self, files.indices.contains(row) else { return 30 }
        return files[row].path.contains("/") ? 34 : 26
      }
    }
    private func updateMinimumHeight(_ height: CGFloat) {}
    private func activateTouchRow(_ row: Int) -> Bool { false }
  #else
    private var minimumHeight: CGFloat = 44
    private var baseRowHeight: CGFloat = 44
    private var nestedRowHeight: CGFloat = 60

    private func configurePlatformList() {
      list.showsSeparators = true
      list.activationPolicy = .singleClick
      list.tableView.estimatedRowHeight = 0
      list.tableView.sectionHeaderHeight = 0
      list.tableView.sectionFooterHeight = 0
      list.rowHeight = .measured(estimated: 44) { [weak self] row, _ in
        guard let self, files.indices.contains(row) else { return 44 }
        return files[row].path.contains("/") ? nestedRowHeight : baseRowHeight
      }
      list.onActivate = { [weak self] row, _ in
        guard let self, !updating else { return }
        _ = activateTouchRow(row)
      }
      onAppearanceChange { [weak self] in
        self?.updateTouchHeights()
        self?.list.invalidateRowHeights()
      }
      updateTouchHeights()
    }

    private func updateMinimumHeight(_ height: CGFloat) {
      guard minimumHeight != height else { return }
      minimumHeight = height
      updateTouchHeights()
    }

    private func activateTouchRow(_ row: Int) -> Bool {
      guard files.indices.contains(row) else { return false }
      list.requestFocus()
      list.setSelection([row])
      select?(files[row].path)
      return true
    }

    private func updateTouchHeights() {
      let nameHeight = UIFont.preferredFont(
        forTextStyle: .caption1, compatibleWith: traitCollection
      ).lineHeight
      let smallHeight = UIFontMetrics(forTextStyle: .caption2)
        .scaledFont(for: .systemFont(ofSize: 10), compatibleWith: traitCollection).lineHeight
      let badgeHeight = max(16, ceil(smallHeight) + 3)
      let scale = max(1, traitCollection.displayScale)
      func rowHeight(_ textHeight: CGFloat) -> CGFloat {
        max(minimumHeight, ceil((max(badgeHeight, textHeight) + 34) * scale) / scale)
      }
      baseRowHeight = rowHeight(nameHeight)
      nestedRowHeight = rowHeight(nameHeight + smallHeight)
    }
  #endif
}

final class ChangeSummary: WorkspaceSurface {
  private let title = WorkspaceLabel(style: .small, secondary: true, lines: 1)
  private let badges = ["plus.square", "pencil.line", "minus.square"].map { symbol in
    let image = WorkspaceSymbol()
    image.show(symbol: symbol)
    return (image, WorkspaceLabel(style: .caption, secondary: true, lines: 1))
  }
  private let added = WorkspaceLabel(style: .caption, lines: 1)
  private let removed = WorkspaceLabel(style: .caption, lines: 1)

  override init(frame: CGRect) {
    super.init(frame: frame)
    added.textColor = .systemGreen
    removed.textColor = .systemRed
    for label in [title, added, removed] { addSubview(label) }
    title.font = platformValue(
      mac: .systemFont(ofSize: 12, weight: .semibold),
      touch: .preferredFont(forTextStyle: .subheadline))
    let countFont = platformValue(
      mac: NativeFont.monospaced(size: 11), touch: WorkspaceTextStyle.caption.font)
    added.font = countFont
    removed.font = countFont
  }

  func show(_ totals: ChangeTotals, context: NativeViewContext) {
    use(context)
    title.value = "\(totals.files) changed"
    let counts = [totals.created, totals.modified, totals.deleted]
    let names = ["created", "modified", "deleted"]
    for (index, pair) in badges.enumerated() {
      let value = counts[index]
      let (icon, label) = pair
      label.value = value == 0 ? "" : String(value)
      label.identify(nil, label: "\(value) \(names[index])")
      display(icon, when: value > 0)
      display(label, when: value > 0)
    }
    added.value = "+\(totals.linesAdded)"
    removed.value = "-\(totals.linesRemoved)"
  }

  func height(for width: CGFloat) -> CGFloat { arrange(width, placing: false) }

  override func placeContents() { _ = arrange(bounds.width, placing: true) }

  private func arrange(_ width: CGFloat, placing: Bool) -> CGFloat {
    let height = max(16, ceil(title.intrinsicContentSize.height))
    let end = width - 10
    var leading: CGFloat = 10
    var top: CGFloat = 6
    func fit(_ size: CGFloat) {
      if leading > 10, leading + size > end {
        top += height + 4
        leading = 10
      }
    }
    func place(_ child: NativeView, _ span: CGFloat) {
      if placing {
        position(child, leading: leading, top: top, width: min(end - leading, span), height: height)
      }
      leading += span
    }
    place(title, title.lineWidth)
    leading += 10
    for (icon, label) in badges where !label.value.isEmpty {
      let size = label.lineWidth
      fit(18 + size)
      place(icon, 14)
      leading += 4
      place(label, size)
      leading += 10
    }
    let plus = added.lineWidth
    let minus = removed.lineWidth
    fit(plus + minus + 4)
    leading = max(leading, end - plus - minus - 4)
    place(added, plus)
    leading += 4
    place(removed, minus)
    return top + height + 6
  }
}

final class ChangedFileRowView: WorkspaceInteractiveRow {
  private let badge = WorkspaceLabel(lines: 1)
  private let name = WorkspaceLabel(lines: 1)
  private let folder = WorkspaceLabel(secondary: true, lines: 1)
  private let counts = WorkspaceLabel(lines: 1)
  let downloadButton = WorkspaceButton("", symbol: "arrow.down.circle", iconOnly: true)
  private(set) var file: ChangedFile?
  private var download: ((String) -> Void)?
  var pathMenu: ((ChangedFile) -> PathMenu?)?
  var press: (() -> Bool)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    badge.align(.center)
    badge.enableClipping()
    badge.font = .caption2Scaled(.monospaced(size: 10, weight: .bold))
    name.font = platformValue(
      mac: .systemFont(ofSize: 12), touch: .preferredFont(forTextStyle: .caption1))
    folder.font = .caption2Scaled(.systemFont(ofSize: 10))
    folder.lineBreakMode = .byTruncatingHead
    counts.font = .caption2Scaled(.monospaced(size: 11))
    onAppearanceChange { [weak self] in self?.updateBadge() }
    setMobileAccessibilityActions { [weak self] in
      guard let self, let file else { return [] }
      return pathMenu?(file)?.menuItems ?? []
    }
    for field in [badge, name, folder, counts] {
      field.configureAccessibility(isElement: false)
      addSubview(field)
    }
    downloadButton.invoke = { [weak self] in
      if let file = self?.file, file.status != .deleted { self?.download?(file.path) }
    }
    addSubview(downloadButton)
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
    var attrs: [NSAttributedString.Key: Any] = [
      .font: name.font ?? NativeFont.systemFont(ofSize: 12)
    ]
    if file.status == .deleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    name.attributedText = NSAttributedString(string: title, attributes: attrs)
    folder.value = WorkspacePaths.directory(of: file.path)
    folder.isHidden = folder.value.isEmpty
    let changes = diffCountsText(
      added: file.linesAdded, removed: file.linesRemoved,
      font: counts.font ?? .monospaced(size: 11))
    counts.attributedText = changes
    configureAccessibility(
      id: "workspace.changes.row." + file.path, label: "\(file.status.label) \(file.path)",
      value: changes.string, selected: isSelected)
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
    let rtl = isLayoutRightToLeft
    let start: CGFloat = 8
    let end = rect.width - start
    let badgeSide = max(16, ceil(badge.font?.lineHeight ?? 13) + 3)
    let nameStart = start + badgeSide + 8
    func place(_ view: NativeView, leading: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
      view.place(
        x: rtl ? rect.width - leading - width : leading, y: floor(y), width: max(0, width),
        height: height)
    }
    place(
      badge, leading: start, y: (rect.height - badgeSide) / 2, width: badgeSide, height: badgeSide)
    var trailing = end
    if !downloadButton.isHidden {
      trailing -= 20
      place(downloadButton, leading: trailing, y: (rect.height - 20) / 2, width: 20, height: 20)
      trailing -= 4
    }
    let countWidth = min(counts.lineWidth, max(0, trailing - nameStart))
    let countHeight = max(16, ceil(counts.font?.lineHeight ?? 16))
    place(
      counts, leading: trailing - countWidth, y: (rect.height - countHeight) / 2, width: countWidth,
      height: countHeight)
    let textWidth = max(0, trailing - countWidth - 4 - nameStart)
    let nameHeight = max(16, ceil(name.font?.lineHeight ?? 16))
    let folderHeight = folder.isHidden ? 0 : max(12, ceil(folder.font?.lineHeight ?? 12))
    let totalText = nameHeight + folderHeight
    let top = (rect.height - totalText) / 2
    place(name, leading: nameStart, y: top, width: textWidth, height: nameHeight)
    if !folder.isHidden {
      place(folder, leading: nameStart, y: top + nameHeight, width: textWidth, height: folderHeight)
    }
  }
}
