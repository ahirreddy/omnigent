import OmnigentPlatform

#if os(macOS)
  import AppKit

  extension TranscriptTableRow {
    var retryActivity: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        row.activity?.kind == .retry
      else { return nil }
      return row
    }
  }

  /// Retried steps appear inside Worked while the turn is live and on their own in history.
  final class MacRetryCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let grouped: Bool
    private let symbol = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private var spinner: NSProgressIndicator?
    private var animating = false
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .retry }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var idealHeight: CGFloat { flashFrame.height + (grouped ? 0 : Theme.Spacing.row) }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private(set) var flashFrame = CGRect.zero
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, grouped: Bool = false) {
      self.style = style
      self.grouped = grouped
      super.init(frame: .zero)
      for field in [title, summary] { field.isSelectable = false }
      summary.textColor = .secondaryLabelColor
      for view in [symbol, title, summary] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != serial, let step = row.retryActivity,
        let activity = step.activity, let values = style.environment.values
      else { return }
      if shown?.id != next.id || shown?.version != version || style.serial != serial {
        let context = values
        title.font = Theme.Typography.label
        title.stringValue = activity.title
        summary.font = context.font(.caption1)
        summary.stringValue = activity.summary
        summary.isHidden = activity.summary.isEmpty
        symbol.isHidden = step.isStreaming
        if step.isStreaming {
          if spinner == nil { spinner = makeSpinner() }
        } else {
          symbol.image = NSImage(
            systemSymbolName: activity.kind.systemImage, accessibilityDescription: nil)
          symbol.contentTintColor = Theme.warning.resolve(in: values)
        }
        spinner?.isHidden = !step.isStreaming
        updateAnimation()
        setAccessibilityIdentifier("retry-\(row.id)")
        setAccessibilityLabel(
          [activity.title, activity.summary].filter { !$0.isEmpty }.joined(separator: ", "))
      }
      shown = next
      serial = style.serial
      place(width: width, rtl: values.layoutDirection == .rightToLeft)
      if !grouped { showFlash(values.transcriptFocus?.flashedRowID) }
    }

    private func place(width: CGFloat, rtl: Bool) {
      let column = style.toolCardMetrics(width: width, grouped: grouped)
      let gap = min(Theme.Spacing.small, column.columnWidth / 5)
      let icon = min(Theme.Control.icon, max(0, column.columnWidth - gap * 3))
      let left = column.columnX + gap
      let iconX = rtl ? column.columnX + column.columnWidth - gap - icon : left
      let inset = TranscriptTableFoldButton.labelInset
      let fieldX = left + (rtl ? 0 : icon + gap) - inset
      let fieldWidth = column.columnWidth - gap * 3 - icon + 2 * inset
      title.alignment = rtl ? .right : .left
      summary.alignment = title.alignment
      let height = RoutingText.height(title, width: fieldWidth)
      title.frame = CGRect(x: fieldX, y: 0, width: fieldWidth, height: height)
      let top = max(0, floor((title.firstBaselineOffsetFromTop - icon) / 2))
      symbol.frame = CGRect(x: iconX, y: top, width: icon, height: icon)
      spinner?.frame = symbol.frame
      var bottom = max(height, symbol.frame.maxY)
      if !summary.isHidden {
        summary.frame = CGRect(
          x: fieldX, y: bottom + Theme.Spacing.tiny, width: fieldWidth,
          height: RoutingText.height(summary, width: fieldWidth))
        bottom = summary.frame.maxY
      }
      flashFrame = CGRect(
        x: column.columnX, y: 0, width: column.columnWidth, height: ceil(bottom))
      flashView?.frame = flashFrame
    }

    private func makeSpinner() -> NSProgressIndicator {
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      spinner.isDisplayedWhenStopped = true
      spinner.setAccessibilityElement(false)
      addSubview(spinner)
      return spinner
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateAnimation()
    }

    private func updateAnimation() {
      let active = unsafe spinner?.isHidden == false && window != nil
      guard active != animating else { return }
      animating = active
      if active { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
    }

    func settle() {}
  }
#endif
