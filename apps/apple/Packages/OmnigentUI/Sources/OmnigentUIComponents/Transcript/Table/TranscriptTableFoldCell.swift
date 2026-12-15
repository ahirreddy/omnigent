#if os(macOS)
  import AppKit

  extension TranscriptTableRow {
    /// Rows with a dedicated cell when no text or activity renderer handled them.
    nonisolated var usesNativeCell: Bool {
      switch content {
      case .segment(let entry):
        if case .worked = entry.segment { return true }
        return nativeToolKind != nil
      case .header(let header):
        return header.usesNativeHistoryCell
      case .footer(let footer):
        return footer.usesNativeWorkingLine
      case .block:
        return false
      }
    }
  }

  /// Reader choices live with the table so they follow a row when its cell is reused.
  /// Both fold renderers share the same disclosure key, and prompts use their row id.
  @MainActor
  final class TranscriptTableFolds {
    let disclosures: TranscriptDisclosures

    init(disclosures: TranscriptDisclosures = TranscriptDisclosures()) {
      self.disclosures = disclosures
    }

    /// Whether fold `key` is open: as the reader left it, else open while its turn is live.
    func isExpanded(_ key: String, isLive: Bool) -> Bool {
      disclosures.madeChoice(key) ?? isLive
    }

    func setExpanded(_ isExpanded: Bool, for key: String) {
      disclosures.choice(key).isExpanded = isExpanded
    }
  }

  /// A closed fold only needs the button and divider. Its rows mount on demand.
  final class TranscriptTableFoldCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    let style: TranscriptTableTextStyle
    let folds: TranscriptTableFolds
    let button = TranscriptTableFoldButton()
    let divider = TranscriptTableRuleView()
    /// The open fold's items.
    var itemsView: NSView? { toolItems ?? mixedItems as NSView? ?? fittedItems as NSView? }
    private var mixedItems: TranscriptWorkedContent?
    private var toolItems: TranscriptTableFoldToolGroup?
    private var fittedItems: TranscriptTableFoldItemsView?
    private var fold: Fold?
    private var styleSerial = -1
    private var width: CGFloat = 0
    private var height: CGFloat = 0

    /// A hairline spanning the column.
    static let dividerHeight: CGFloat = 1

    private struct Fold {
      var id: String
      var items: [TranscriptItem]
      var decorations: [String: MessageDecoration]
      var isLive: Bool

      /// Where the reader's choice is kept.
      var key: String { WorkedFold.disclosureKey(items: items) }
    }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      addSubview(button)
      addSubview(divider)
      button.toggled = { [weak self] in self?.toggle() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Whether the fold it shows is open.
    var isExpanded: Bool {
      guard let fold else { return false }
      return folds.isExpanded(fold.key, isLive: fold.isLive)
    }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      if next == shown, styleSerial == style.serial {
        // A separate fitting cell may still hold the height from before the reader opened a child.
        if toolItems != nil || mixedItems != nil || button.isExpanded != isExpanded {
          height = layOut()
        }
        return
      }
      guard case .segment(let entry) = row.content,
        case .worked(_, _, let items, let isLive) = entry.segment
      else { return }
      let isRestyle = next == shown
      shown = next
      kind = .native(row.kind)
      styleSerial = style.serial
      self.width = width
      fold = Fold(id: row.id, items: items, decorations: entry.decorations, isLive: isLive)
      button.show(
        title: WorkedFold.title(items: items), identifier: items.first?.id ?? "empty",
        tooltip: entry.duration.map(TurnElapsed.worked), size: style.labelSize,
        hover: style.palette?.hover)
      let previous = height
      height = layOut()
      if isRestyle, abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    var idealHeight: CGFloat { height }

    /// Its height is known at show; an open fold's items report their own changes.
    func settle() {}

    /// Places the button, the hairline and an open fold's items; returns the row's height.
    private func layOut() -> CGFloat {
      guard let fold else { return 0 }
      let metrics = style.metrics(width: width)
      let isExpanded = folds.isExpanded(fold.key, isLive: fold.isLive)
      button.isExpanded = isExpanded
      let size = button.fittingSize
      button.frame = CGRect(x: metrics.columnX, y: 0, width: size.width, height: size.height)
      var bottom = size.height + Theme.Spacing.small
      divider.frame = CGRect(
        x: metrics.columnX, y: bottom, width: metrics.columnWidth, height: Self.dividerHeight)
      bottom += Self.dividerHeight
      if isExpanded {
        let (view, itemsHeight) = showItems(fold, width: metrics.columnWidth)
        bottom += Theme.Spacing.small
        view.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth, height: itemsHeight)
        bottom += itemsHeight
      } else {
        removeMixedItems()
        removeToolItems()
        removeFittedItems()
      }
      return (bottom + Theme.Spacing.row).rounded(.up)
    }

    private func showItems(_ fold: Fold, width: CGFloat) -> (NSView, CGFloat) {
      if style.usesNativeTableGrid, let row = TranscriptTableRow.toolGroup(in: fold.items),
        let shown
      {
        removeMixedItems()
        removeFittedItems()
        let view =
          toolItems ?? TranscriptTableFoldToolGroup(style: style, disclosures: folds.disclosures)
        if toolItems == nil {
          toolItems = view
          view.group.idealSizeChanged = { [weak self] _ in self?.itemsSizeChanged() }
          addSubview(view)
        }
        view.show(row, version: shown.version, width: width)
        return (view, view.group.idealHeight)
      }
      if style.usesNativeTableGrid, let shown {
        let view =
          mixedItems ?? TranscriptWorkedContent(style: style, disclosures: folds.disclosures)
        if view.show(fold.items, id: fold.id, version: shown.version, width: width) {
          removeToolItems()
          removeFittedItems()
          if mixedItems == nil {
            mixedItems = view
            view.changed = { [weak self] in self?.itemsSizeChanged() }
            addSubview(view)
          }
          return (view, view.height)
        }
      }
      removeMixedItems()
      removeToolItems()
      let view = fittedItems ?? TranscriptTableFoldItemsView.make(environment: style.environment)
      if fittedItems == nil {
        fittedItems = view
        view.sizeChanged = { [weak self] in self?.itemsSizeChanged() }
        addSubview(view)
      }
      view.show(id: fold.id, items: fold.items, decorations: fold.decorations, width: width)
      return (view, view.idealHeight)
    }

    private func removeMixedItems() {
      mixedItems?.changed = nil
      mixedItems?.removeFromSuperview()
      mixedItems = nil
    }

    private func removeFittedItems() {
      fittedItems?.sizeChanged = nil
      fittedItems?.removeFromSuperview()
      fittedItems = nil
    }

    private func removeToolItems() {
      toolItems?.group.idealSizeChanged = nil
      toolItems?.removeFromSuperview()
      toolItems = nil
    }

    /// An open fold's items took another height: the cell lays out again and tells the table.
    private func itemsSizeChanged() {
      let previous = height
      height = layOut()
      if abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    /// The reader opened or closed the fold.
    private func toggle() {
      guard let fold else { return }
      folds.setExpanded(!isExpanded, for: fold.key)
      let previous = height
      height = layOut()
      if let itemsView { button.reveal(itemsView) }
      if abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }
  }

  /// The fitted contents of an open fold.
  final class TranscriptTableFoldItemsView: TranscriptTablePieceView<TranscriptTableFoldItemsRoot> {
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableFoldItemsView {
      TranscriptTableFoldItemsView(
        rootView: TranscriptTableFoldItemsRoot(
          id: nil, items: [], decorations: [:], width: 0, environment: environment))
    }

    /// Shows fold `id`'s items at `width`, unless it shows them already.
    func show(
      id: String, items: [TranscriptItem], decorations: [String: MessageDecoration],
      width: CGFloat
    ) {
      let root = rootView
      guard
        id != root.id || items != root.items || decorations != root.decorations
          || width != root.width
      else { return }
      present(
        TranscriptTableFoldItemsRoot(
          id: id, items: items, decorations: decorations, width: width,
          environment: root.environment))
    }
  }
#endif
