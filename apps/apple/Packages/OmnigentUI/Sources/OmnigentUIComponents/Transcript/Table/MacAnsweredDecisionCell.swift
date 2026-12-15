import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// A settled question or plan in the ordinary chat transcript.
  final class MacAnsweredDecisionCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let card = FlippedView()
    private var header: NativeStack?
    private var details: [MacAnsweredDecisionDetail] = []
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    private(set) var idealHeight: CGFloat = 0
    var kind: TranscriptTableCellKind? { .native(.activity) }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect { card.frame }
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      addSubview(card)
      card.wantsLayer = true
      card.layer?.cornerRadius = Theme.Radius.medium
      card.layer?.cornerCurve = .continuous
      card.setAccessibilityElement(true)
      card.setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.answeredDecision, let activity = entry.activity,
        let values = style.environment.values
      else { return }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let restyle = serial != style.serial
      guard shown != next || restyle else { return }
      if shown?.id != next.id || shown?.version != version || restyle {
        let reuse = shown?.id == next.id
        header?.removeFromSuperview()
        let line = AnsweredDecisionRow(row: entry, activity: activity).makeHeader(in: values)
        header = line
        card.addSubview(line, positioned: .below, relativeTo: nil)
        card.layer?.backgroundColor = ThemeColor.surface.resolve(in: values).cgColor
        card.layer?.borderColor = ThemeColor.border.resolve(in: values).cgColor
        card.layer?.borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
        card.setAccessibilityIdentifier("answered-decision-\(entry.id)")
        while details.count > activity.details.count { details.removeLast().removeFromSuperview() }
        for (index, detail) in activity.details.enumerated() {
          if index == details.count {
            let view = MacAnsweredDecisionDetail(environment: style.environment, folds: folds)
            details.append(view)
            card.addSubview(view)
            view.sizeChanged = { [weak self] in self?.detailChanged() }
          }
          details[index].show(detail, rowID: entry.id, reusing: reuse, restyle: restyle)
        }
      }
      serial = style.serial
      shown = next
      place()
      showFlash(values.transcriptFocus?.flashedRowID)
    }

    private func detailChanged() {
      let old = idealHeight
      place()
      if old != idealHeight { idealSizeChanged?(self) }
    }

    private func place() {
      guard let shown, let header else { return }
      let metrics = style.metrics(width: shown.width)
      let inset = Theme.Spacing.medium
      let gap = Theme.Spacing.small
      let inner = max(0, metrics.columnWidth - 2 * inset)
      let height = header.contentSizeThatFits(width: inner).height
      header.place(in: CGRect(x: inset, y: inset, width: inner, height: height))
      var bottom = header.frame.maxY
      for detail in details {
        bottom += gap
        let height = detail.fit(width: inner)
        detail.frame = CGRect(x: inset, y: bottom, width: inner, height: height)
        bottom += height
      }
      card.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth, height: ceil(bottom + inset))
      idealHeight = card.frame.height + Theme.Spacing.row
    }

    func settle() {}
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
  }

  extension TranscriptTableRow {
    var answeredDecision: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        !row.isStreaming, row.activity?.kind == .answeredDecision
      else { return nil }
      return row
    }
  }
#endif
