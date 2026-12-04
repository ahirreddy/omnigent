#if os(macOS)
  import AppKit
  import SwiftUI

  /// Which rows the table transcript draws in AppKit beyond settled messages:
  /// `omnigent:transcript-cells`. `native` (the default) draws Worked folds, shell executions, the history header
  /// and an empty footer in AppKit cells; `hosted` keeps them SwiftUI's, as the stack draws them.
  nonisolated enum TranscriptTableCellStyle: String, Sendable {
    case native
    case hosted

    static let key = "omnigent:transcript-cells"

    /// The style this launch's defaults choose.
    static let launchValue = Self(defaults: .standard)

    init(defaults: UserDefaults) {
      self = defaults.string(forKey: Self.key).flatMap(Self.init(rawValue:)) ?? .native
    }

    /// Whether a row can be drawn with a native table cell.
    func drawsNatively(_ row: TranscriptTableRow) -> Bool {
      guard self == .native else { return false }
      switch row.content {
      case .segment(let entry):
        if case .worked = entry.segment { return true }
        return row.nativeToolKind != nil
      case .header(let header):
        return header.historyControl != nil
      case .footer(let footer):
        return footer.usesNativeWorkingLine
      case .block:
        return false
      }
    }
  }

  /// The Worked folds and long prompts the reader opened or closed, kept in the transcript's
  /// ``TranscriptDisclosures``: a fold under ``WorkedFold``'s key, which a fold SwiftUI draws
  /// reads too, and a prompt under its row's id. A row's cell shows other rows once it scrolls
  /// away, so the choice lives with the table.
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

  /// A Worked fold drawn in AppKit, as ``WorkedFold`` draws it: its title ("4 steps") and
  /// chevron as a plain button with a hover highlight, the hairline under it, and, while open,
  /// its items. A closed fold's height is known without a SwiftUI pass.
  final class TranscriptTableFoldCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    let style: TranscriptTableTextStyle
    let folds: TranscriptTableFolds
    let button = TranscriptTableFoldButton()
    let divider = TranscriptTableRuleView()
    /// The open fold's items.
    var itemsView: NSView? { toolItems ?? mixedItems as NSView? ?? hostedItems as NSView? }
    private var mixedItems: TranscriptWorkedContent?
    private var toolItems: TranscriptTableFoldToolGroup?
    private var hostedItems: TranscriptTableFoldItemsView?
    private var fold: Fold?
    private var styleSerial = -1
    private var width: CGFloat = 0
    private var height: CGFloat = 0

    /// A hairline as wide as the column, as SwiftUI's `Divider` draws one.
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
        removeHostedItems()
      }
      return (bottom + Theme.Spacing.row).rounded(.up)
    }

    private func showItems(_ fold: Fold, width: CGFloat) -> (NSView, CGFloat) {
      if style.usesNativeTableGrid, let row = TranscriptTableRow.toolGroup(in: fold.items),
        let shown
      {
        removeMixedItems()
        removeHostedItems()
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
      if style.usesNativeTableGrid, fold.items.count > 1 || fold.items.first?.isReasoning == true,
        let shown
      {
        let view =
          mixedItems ?? TranscriptWorkedContent(style: style, disclosures: folds.disclosures)
        if view.show(fold.items, id: fold.id, version: shown.version, width: width) {
          removeToolItems()
          removeHostedItems()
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
      let view = hostedItems ?? TranscriptTableFoldItemsView.make(environment: style.environment)
      if hostedItems == nil {
        hostedItems = view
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

    private func removeHostedItems() {
      hostedItems?.sizeChanged = nil
      hostedItems?.removeFromSuperview()
      hostedItems = nil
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

  /// The hosting view for an open fold's items.
  final class TranscriptTableFoldItemsView: TranscriptTablePieceView<TranscriptTableFoldItemsRoot> {
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableFoldItemsView {
      let view = TranscriptTableFoldItemsView(
        rootView: TranscriptTableFoldItemsRoot(
          id: nil, items: [], decorations: [:], width: 0, environment: environment))
      view.configure()
      return view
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
