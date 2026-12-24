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

  /// A list.
  /// - Parameters:
  ///   - model: The changes state.
  ///   - source: Used for absolute paths.
  ///   - actions: Host hooks.
  ///   - sandbox: Whether the session sandbox can serve reads.
  ///   - onOpen: Opens a file's diff.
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
  public func makeView() -> NativeView {
    let pane = ChangedFilesPane(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing changed-files list in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? ChangedFilesPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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

// MARK: - Table

struct ChangedFilesContent {
  let files: [ChangedFile]
  let selection: String?
  let select: (String?) -> Void
  let move: (Int) -> Void
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
}

/// Cross-platform changed-files table backed by ``NativeListView``.
final class ChangedFilesTable: NativeLayoutView {
  let list: NativeListView<Int, Int>
  private var files: [ChangedFile] = []
  private var currentSelection: String?
  private var hasUpdated = false
  private var updating = false
  private var select: ((String?) -> Void)?
  private var move: ((Int) -> Void)?
  private var source: (any WorkspaceDataSource)?
  private var actions = WorkspaceActions.none
  #if os(iOS)
    private var minimumHeight: CGFloat = 44
    private var baseRowHeight: CGFloat = 44
    private var nestedRowHeight: CGFloat = 60
    private var reveal = WorkspaceTableReveal()
  #endif

  override init(frame: CGRect) {
    list = NativeListView<Int, Int>(style: .plain, scrolls: true)
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.selectionMode = .single(allowsEmpty: true)
    list.contextMenu = { [weak self] row in
      guard let self, files.indices.contains(row), let source else { return [] }
      return PathMenu(file: files[row], source: source, actions: actions).listActions
    }
    #if os(macOS)
      list.reuseID = { _ in "changed-file" }
      list.rowHeight = .measured(estimated: 30) { [weak self] row, _ in
        guard let self, files.indices.contains(row) else { return 30 }
        return files[row].path.contains("/") ? 34 : 26
      }
      list.makeRow = { _ in MacChangedFileCell() }
      list.configureRow = { [weak self] view, row, _ in
        guard let self, let cell = view as? MacChangedFileCell, files.indices.contains(row) else {
          return
        }
        cell.show(files[row], download: actions.download)
      }
      list.onSelectionChanged = { [weak self] selected in
        guard let self, !updating else { return }
        let path = selected.first.flatMap { files.indices.contains($0) ? files[$0].path : nil }
        select?(path)
      }
      list.tableView.setAccessibilityLabel("Changed files")
    #else
      list.showsSeparators = true
      list.reuseID = { _ in "file" }
      list.activationPolicy = .singleClick
      list.rowHeight = .measured(estimated: 44) { [weak self] row, _ in
        guard let self, files.indices.contains(row) else { return 44 }
        return files[row].path.contains("/") ? nestedRowHeight : baseRowHeight
      }
      list.tableView.estimatedRowHeight = 0
      list.tableView.sectionHeaderHeight = 0
      list.tableView.sectionFooterHeight = 0
      list.tableView.accessibilityLabel = String(localized: "Changed files")
      list.tableView.accessibilityIdentifier = "workspace.changes.list"
      list.makeUIKitCell = { _, id in MobileChangedFileCell(style: .default, reuseIdentifier: id) }
      list.configureUIKitCell = { [weak self] cell, row, _ in
        guard let self, let cell = cell as? MobileChangedFileCell, files.indices.contains(row)
        else { return }
        cell.show(files[row])
        cell.menu = { [weak self] file in self?.pathMenu(for: file) }
        cell.press = { [weak self, weak cell] in
          guard let self, let cell, let index = list.tableView.indexPath(for: cell) else {
            return false
          }
          activateRow(index.row)
          return true
        }
      }
      list.onActivate = { [weak self] row, _ in
        guard let self, !updating else { return }
        activateRow(row)
      }
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(handleContentSizeChange))
      updateTouchHeights()
    #endif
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

    #if os(iOS)
      if self.minimumHeight != minimumHeight {
        self.minimumHeight = minimumHeight
        updateTouchHeights()
      }
      let visible = changed ? list.tableView.indexPathsForVisibleRows ?? [] : []
      let anchor = visible.first.flatMap { index in
        old.indices.contains(index.row)
          ? (
            old[index.row].path,
            list.tableView.rectForRow(at: index).minY - list.tableView.contentOffset.y
          )
          : nil
      }
    #endif

    let heightsChanged =
      changed && old.count == next.files.count
      && !zip(old, next.files).allSatisfy {
        $0.path == $1.path || $0.path.contains("/") == $1.path.contains("/")
      }

    files = next.files
    let sections = files.isEmpty ? [] : [NativeListSection(id: 0, rows: Array(files.indices))]
    list.apply(sections: sections)
    if heightsChanged { list.invalidateRowHeights() }

    #if os(iOS)
      if changed, !moved, let (path, offset) = anchor, let first = visible.first,
        heightsChanged || !files.indices.contains(first.row) || files[first.row].path != path,
        let row = files.firstIndex(where: { $0.path == path })
      {
        restoreViewport(row: row, offset: offset)
      }
    #endif

    let targetRow = next.selection.flatMap { path in files.firstIndex { $0.path == path } }
    list.setSelection(targetRow.map { [$0] } ?? [])
    if moved, let targetRow {
      #if os(macOS)
        list.reveal(targetRow, position: .nearest)
      #else
        reveal.reveal(IndexPath(row: targetRow, section: 0), in: list.tableView)
        setNeedsLayout()
      #endif
    }
  }

  override func arrange(in rect: CGRect) {
    list.place(in: rect)
    #if os(iOS)
      list.tableView.layoutIfNeeded()
      reveal.didLayout(tableView: list.tableView)
    #endif
  }

  #if os(iOS)
    private func pathMenu(for file: ChangedFile) -> PathMenu? {
      guard let source else { return nil }
      return PathMenu(file: file, source: source, actions: actions)
    }

    private func activateRow(_ row: Int) {
      guard files.indices.contains(row) else { return }
      becomeFirstResponder()
      list.setSelection([row])
      select?(files[row].path)
    }

    @objc private func handleContentSizeChange() {
      updateTouchHeights()
      list.invalidateRowHeights()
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
        // Match the plain list's vertical insets plus the row's own padding.
        max(minimumHeight, ceil((max(badgeHeight, textHeight) + 34) * scale) / scale)
      }
      baseRowHeight = rowHeight(nameHeight)
      nestedRowHeight = rowHeight(nameHeight + smallHeight)
    }

    private func restoreViewport(row: Int, offset: CGFloat) {
      let tableView = list.tableView
      tableView.layoutIfNeeded()
      let proposedOffset = tableView.rectForRow(at: IndexPath(row: row, section: 0)).minY - offset
      let low = -tableView.adjustedContentInset.top
      let high = max(
        low,
        tableView.contentSize.height - tableView.bounds.height
          + tableView.adjustedContentInset.bottom)
      tableView.setContentOffset(
        CGPoint(x: 0, y: min(high, max(low, proposedOffset))), animated: false)
    }

    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand] {
      [
        (UIKeyCommand.inputUpArrow, #selector(previousFile)),
        (UIKeyCommand.inputDownArrow, #selector(nextFile)),
      ].map { input, action in
        let key = UIKeyCommand(input: input, modifierFlags: [], action: action)
        key.wantsPriorityOverSystemBehavior = true
        return key
      }
    }

    @objc private func previousFile() { move?(-1) }
    @objc private func nextFile() { move?(1) }
  #endif
}

#if os(iOS)
  /// Keeps the selected table row visible after deferred layout or keyboard viewport shrinkage.
  @MainActor
  struct WorkspaceTableReveal {
    private var viewportHeight: CGFloat = 0
    private var pendingReveal = false

    mutating func reveal(_ index: IndexPath, in tableView: UITableView, headerHeight: CGFloat = 0) {
      if viewportHeight > 0 {
        scrollIntoView(index, in: tableView, headerHeight: headerHeight)
      } else {
        pendingReveal = true
      }
    }

    mutating func didLayout(tableView: UITableView, headerHeight: CGFloat = 0) {
      let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
      let previousHeight = viewportHeight
      viewportHeight = viewport.height
      guard viewport.height > 0, let index = tableView.indexPathForSelectedRow else { return }
      // A newly presented keyboard can shrink the table after selection was already revealed.
      let row = tableView.rectForRow(at: index)
      let wasVisible = row.minY < viewport.minY + previousHeight && row.maxY > viewport.minY
      if pendingReveal || (viewport.height < previousHeight && wasVisible) {
        pendingReveal = false
        scrollIntoView(index, in: tableView, headerHeight: headerHeight)
      }
    }

    private func scrollIntoView(
      _ index: IndexPath, in tableView: UITableView, headerHeight: CGFloat
    ) {
      let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
      let row = tableView.rectForRow(at: index)
      if row.minY < viewport.minY + max(0, headerHeight) {
        tableView.scrollToRow(at: index, at: .top, animated: false)
      } else if row.maxY > viewport.maxY {
        tableView.scrollToRow(at: index, at: .bottom, animated: false)
      }
    }
  }
#endif

// MARK: - Summary

/// Keeps status counts together and wraps whole counts at narrow widths.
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
    #if os(macOS)
      title.font = .systemFont(ofSize: 12, weight: .semibold)
      added.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      removed.font = added.font
    #else
      title.font = .preferredFont(forTextStyle: .subheadline)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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
    place(title, title.workspaceLineWidth)
    leading += 10
    for (icon, label) in badges where !label.value.isEmpty {
      let size = label.workspaceLineWidth
      fit(18 + size)
      place(icon, 14)
      leading += 4
      place(label, size)
      leading += 10
    }
    let plus = added.workspaceLineWidth
    let minus = removed.workspaceLineWidth
    fit(plus + minus + 4)
    leading = max(leading, end - plus - minus - 4)
    place(added, plus)
    leading += 4
    place(removed, minus)
    return top + height + 6
  }
}

#if os(macOS)
  // MARK: - macOS Cell

  final class MacChangedFileCell: NSTableCellView {
    private let badge = NSTextField(labelWithString: "")
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    let downloadButton = NSButton()
    private(set) var file: ChangedFile?
    private var download: ((String) -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      badge.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
      badge.alignment = .center
      badge.wantsLayer = true
      badge.layer?.cornerRadius = 4
      name.font = .systemFont(ofSize: 12)
      folder.font = .systemFont(ofSize: 10)
      folder.textColor = .secondaryLabelColor
      counts.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      for field in [badge, name, folder, counts] {
        field.maximumNumberOfLines = 1
        field.lineBreakMode = field === folder ? .byTruncatingHead : .byTruncatingTail
        field.setAccessibilityElement(false)
        addSubview(field)
      }
      downloadButton.image = NSImage(
        systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
      downloadButton.imagePosition = .imageOnly
      downloadButton.title = ""
      downloadButton.isBordered = false
      downloadButton.bezelStyle = .regularSquare
      downloadButton.target = self
      downloadButton.action = #selector(downloadFile)
      addSubview(downloadButton)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ file: ChangedFile, download: ((String) -> Void)?) {
      self.download = download
      let hidesDownload = file.status == .deleted || download == nil
      if downloadButton.isHidden != hidesDownload {
        downloadButton.isHidden = hidesDownload
        needsLayout = true
      }
      guard self.file != file else { return }
      self.file = file
      let title = WorkspacePaths.name(of: file.path)
      badge.stringValue = file.status.badge
      updateBadge()
      var attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
      if file.status == .deleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      name.attributedStringValue = NSAttributedString(string: title, attributes: attrs)
      folder.stringValue = WorkspacePaths.directory(of: file.path)
      folder.isHidden = folder.stringValue.isEmpty
      let changes = NSMutableAttributedString()
      if let added = file.linesAdded { appendCount("+\(added)", color: .systemGreen, to: changes) }
      if let removed = file.linesRemoved {
        appendCount("-\(removed)", color: .systemRed, to: changes)
      }
      counts.attributedStringValue = changes
      setAccessibilityLabel("\(file.status.label) \(file.path)")
      setAccessibilityValue(changes.string)
      downloadButton.toolTip = "Download " + title
      downloadButton.setAccessibilityLabel("Download " + title)
      downloadButton.setAccessibilityIdentifier("workspace.row.download." + file.path)
      needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBadge()
    }

    private func updateBadge() {
      guard let file else { return }
      let color = WorkspaceTheme.statusColor(file.status)
      badge.textColor = color
      effectiveAppearance.performAsCurrentDrawingAppearance {
        badge.layer?.backgroundColor = color.withAlphaComponent(0.14).cgColor
      }
    }

    private func appendCount(_ value: String, color: NSColor, to text: NSMutableAttributedString) {
      if text.length > 0 { text.append(NSAttributedString(string: " ")) }
      text.append(
        NSAttributedString(
          string: value,
          attributes: [
            .foregroundColor: color,
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
          ]))
    }

    @objc private func downloadFile() {
      if let file, file.status != .deleted { download?(file.path) }
    }

    override func layout() {
      super.layout()
      let start: CGFloat = 8
      let end = bounds.width - start
      let nameStart = start + 24
      func place(
        _ view: NSView, x leading: CGFloat, y bottom: CGFloat, width: CGFloat, height: CGFloat
      ) {
        view.frame = CGRect(
          x: userInterfaceLayoutDirection == .rightToLeft
            ? bounds.width - leading - width : leading,
          y: floor(bottom), width: max(0, width), height: height)
      }
      place(badge, x: start, y: (bounds.height - 16) / 2, width: 16, height: 16)
      var trailing = end
      if !downloadButton.isHidden {
        trailing -= 20
        place(downloadButton, x: trailing, y: (bounds.height - 20) / 2, width: 20, height: 20)
        trailing -= 4
      }
      let countWidth = min(counts.workspaceLineWidth, max(0, trailing - nameStart))
      place(
        counts, x: trailing - countWidth, y: (bounds.height - 16) / 2, width: countWidth, height: 16
      )
      let textWidth = max(0, trailing - countWidth - 4 - nameStart)
      let hasFolder = !folder.isHidden
      let top = hasFolder ? (bounds.height - 27) / 2 : (bounds.height - 16) / 2
      place(
        name, x: nameStart, y: isFlipped ? top : bounds.height - top - 16, width: textWidth,
        height: 16)
      if hasFolder {
        place(
          folder, x: nameStart, y: isFlipped ? top + 15 : bounds.height - top - 27,
          width: textWidth, height: 12)
      }
    }
  }
#endif

#if os(iOS)
  // MARK: - iOS Cell

  final class MobileChangedFileCell: UITableViewCell {
    private let badge = UILabel()
    private let name = UILabel()
    private let folder = UILabel()
    private let counts = UILabel()
    private var file: ChangedFile?
    var menu: ((ChangedFile) -> PathMenu?)?
    var press: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      for label in [badge, name, folder, counts] {
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        contentView.addSubview(label)
      }
      badge.textAlignment = .center
      badge.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedSystemFont(ofSize: 10, weight: .bold))
      badge.clipsToBounds = true
      badge.layer.cornerRadius = 4
      name.font = .preferredFont(forTextStyle: .caption1)
      folder.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10))
      folder.textColor = .secondaryLabel
      folder.lineBreakMode = .byTruncatingHead
      counts.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedSystemFont(ofSize: 11, weight: .regular))
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let file else { return [] }
        return menu?(file)?.mobileAccessibilityActions ?? []
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: ChangedFile) {
      guard file != next else { return }
      file = next
      let color = WorkspaceTheme.statusColor(next.status)
      badge.text = next.status.badge
      badge.textColor = color
      badge.backgroundColor = color.withAlphaComponent(0.14)
      let attributes: [NSAttributedString.Key: Any] =
        next.status == .deleted
        ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue] : [:]
      name.attributedText = NSAttributedString(
        string: WorkspacePaths.name(of: next.path), attributes: attributes)
      folder.text = WorkspacePaths.directory(of: next.path)
      folder.isHidden = folder.text?.isEmpty ?? true
      let changes = NSMutableAttributedString()
      if let added = next.linesAdded {
        changes.append(
          NSAttributedString(
            string: "+\(added)", attributes: [.foregroundColor: UIColor.systemGreen]))
      }
      if let removed = next.linesRemoved {
        if changes.length > 0 { changes.append(NSAttributedString(string: " ")) }
        changes.append(
          NSAttributedString(
            string: "-\(removed)", attributes: [.foregroundColor: UIColor.systemRed]))
      }
      counts.attributedText = changes
      accessibilityLabel = "\(next.status.label) \(next.path)"
      accessibilityValue = changes.length > 0 ? changes.string : nil
      accessibilityIdentifier = "workspace.changes.row." + next.path
      updateTraits()
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let leading = contentView.directionalLayoutMargins.leading
      let trailing = contentView.directionalLayoutMargins.trailing
      let badgeWidth = max(16, ceil(badge.font.lineHeight) + 3)
      let start = leading + badgeWidth + 8
      let available = max(0, bounds.width - start - trailing)
      let countWidth = min(available * 0.5, max(0, ceil(counts.intrinsicContentSize.width)))
      let textWidth = max(0, available - countWidth - (countWidth > 0 ? 8 : 0))
      let nameHeight = ceil(name.font.lineHeight)
      let folderHeight = folder.isHidden ? 0 : ceil(folder.font.lineHeight)
      let top = floor((bounds.height - nameHeight - folderHeight) / 2)
      func place(
        _ label: UILabel, at leadingEdge: CGFloat, y verticalOffset: CGFloat, width: CGFloat,
        height: CGFloat
      ) {
        let origin =
          effectiveUserInterfaceLayoutDirection == .rightToLeft
          ? bounds.width - leadingEdge - width : leadingEdge
        label.frame = CGRect(x: origin, y: verticalOffset, width: width, height: height)
      }
      place(
        badge, at: leading, y: floor((bounds.height - badgeWidth) / 2), width: badgeWidth,
        height: badgeWidth)
      place(name, at: start, y: top, width: textWidth, height: nameHeight)
      place(folder, at: start, y: top + nameHeight, width: textWidth, height: folderHeight)
      place(
        counts, at: bounds.width - trailing - countWidth, y: 0, width: countWidth,
        height: bounds.height)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
      super.setSelected(selected, animated: animated)
      updateTraits()
    }

    private func updateTraits() {
      accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }
#endif
