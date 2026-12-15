#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A runtime notice keeps its header while the selectable details open or close.
  final class MacSystemNoticeCell: NSView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let chevron = NSImageView()
    private let toggle = TranscriptMessageActionButton()
    private var detail: NSTextField?
    private var body: String?
    private var expanded = false
    private var serial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .systemNotice }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var idealHeight: CGFloat { flashFrame.height + Theme.Spacing.row }
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private(set) var flashFrame = CGRect.zero
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      setAccessibilityElement(true)
      title.isSelectable = false
      for image in [icon, chevron] {
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = .secondaryLabelColor
      }
      for view in [icon, title, chevron] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      toggle.title = ""
      toggle.isBordered = false
      toggle.setAccessibilityElement(true)
      toggle.setAccessibilityRole(.button)
      toggle.target = self
      toggle.action = #selector(disclose)
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let open = folds.isExpanded(TranscriptMarker.noticeKey(row.id), isLive: false)
      guard shown != next || serial != style.serial || expanded != (body != nil && open),
        let notice = row.systemNotice, let values = style.environment.values
      else { return }
      let changed = shown?.id != row.id || shown?.version != version || serial != style.serial
      if changed {
        if shown?.id != row.id { removeDetail() }
        body = TranscriptMarker.noticeBody(notice)
        configure(notice, id: row.id, values: values)
      }
      serial = style.serial
      shown = next
      if changed || expanded != (body != nil && open) {
        expanded = body != nil && open
        updateDisclosure(values)
      }
      place(values)
      showFlash(values.transcriptFocus?.flashedRowID)
    }

    private func configure(_ notice: Activity, id: String, values: NativeViewContext) {
      let context = values
      let font = context.font(.callout)
      let bold = context.font(.callout, weight: .semibold)
      let prefix = String(localized: "System:", locale: values.locale)
      let label = NSMutableAttributedString(
        attributedString: RoutingText.fragment(prefix, font: bold, secondary: true))
      label.append(RoutingText.fragment(" " + notice.title, font: font, secondary: true))
      title.attributedStringValue = label
      title.alignment = values.layoutDirection == .rightToLeft ? .right : .left
      icon.image = NSImage(
        systemSymbolName: TranscriptMarker.noticeSymbol(notice.status),
        accessibilityDescription: nil
      )?.withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular))
      setAccessibilityIdentifier("system-notice-\(id)")
      setAccessibilityRole(body == nil ? .staticText : .group)
      setAccessibilityLabel(body == nil ? label.string : nil)
      chevron.isHidden = body == nil
      toggle.isHidden = body == nil
      toggle.isEnabled = body != nil && values.isEnabled
      toggle.hoverColor = style.palette?.hover
      toggle.setAccessibilityLabel(label.string)
      toggle.setAccessibilityIdentifier(body == nil ? "" : "system-notice-toggle-\(id)")
      toggle.setAccessibilityHelp(String(localized: "Shows details", locale: values.locale))
    }

    @objc private func disclose() {
      guard let shown, toggle.isEnabled, let values = style.environment.values else { return }
      expanded.toggle()
      folds.setExpanded(expanded, for: TranscriptMarker.noticeKey(shown.id))
      updateDisclosure(values)
      place(values)
      idealSizeChanged?(self)
    }

    private func updateDisclosure(_ values: NativeViewContext) {
      let rtl = values.layoutDirection == .rightToLeft
      if body != nil {
        var state: LocalizedStringResource = expanded ? "Expanded" : "Collapsed"
        state.locale = values.locale
        toggle.setAccessibilityValue(String(localized: state))
        toggle.setAccessibilityExpanded(expanded)
        let font = values.font(.caption1)
        chevron.image = NSImage(
          systemSymbolName: expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
          accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))
      }
    }

    private func place(_ values: NativeViewContext) {
      guard let shown else { return }
      let column = style.metrics(width: shown.width)
      let rtl = values.layoutDirection == .rightToLeft
      placeHeader(column, rtl: rtl)
      var bottom = toggle.frame.maxY
      if expanded, let body {
        let field = detail ?? makeDetail()
        detail = field
        let font = values.font(.callout)
        if field.font != font { field.font = font }
        if field.stringValue != body { field.stringValue = body }
        let alignment: NSTextAlignment = rtl ? .right : .left
        if field.alignment != alignment { field.alignment = alignment }
        let inset = Theme.Spacing.medium - TranscriptTableFoldButton.labelInset
        let width = max(0, column.columnWidth - 2 * inset)
        let height = RoutingText.height(field, width: width)
        bottom += Theme.Spacing.extraSmall + Theme.Spacing.small
        field.frame = CGRect(x: column.columnX + inset, y: bottom, width: width, height: height)
        bottom = field.frame.maxY + Theme.Spacing.small
      } else {
        removeDetail()
      }
      flashFrame = CGRect(x: column.columnX, y: 0, width: column.columnWidth, height: bottom)
      flashView?.frame = flashFrame
      needsDisplay = true
    }

    private func placeHeader(_ column: TranscriptTableTextMetrics, rtl: Bool) {
      let width = column.columnWidth
      let gap = min(Theme.Spacing.small, width / 8)
      let iconWidth = min(width / 5, icon.image?.size.width ?? 0)
      let arrowWidth = chevron.isHidden ? 0 : min(width / 5, chevron.image?.size.width ?? 0)
      let leading = 2 * gap + iconWidth
      let trailing = gap + (chevron.isHidden ? 0 : arrowWidth + gap)
      let available = max(0, width - leading - trailing)
      let textWidth = min(available, ceil(title.attributedStringValue.size().width))
      let inset = TranscriptTableFoldButton.labelInset
      let labelHeight = RoutingText.height(title, width: textWidth + 2 * inset)
      let height = ceil(max(labelHeight, icon.image?.size.height ?? 0) + 2 * Theme.Spacing.tiny)
      let total = leading + textWidth + trailing
      let left = column.columnX + (width - total) / 2
      func frame(_ start: CGFloat, _ length: CGFloat) -> CGRect {
        let offset = rtl ? total - start - length : start
        return CGRect(x: left + offset, y: 0, width: length, height: height)
      }
      icon.frame = frame(gap, iconWidth)
      chevron.frame = frame(total - gap - arrowWidth, arrowWidth)
      title.frame = frame(leading, textWidth).insetBy(dx: -inset, dy: (height - labelHeight) / 2)
      toggle.frame = frame(0, total)
    }

    private func makeDetail() -> NSTextField {
      let field = RoutingText.paragraph()
      field.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
      field.cell?.truncatesLastVisibleLine = true
      addSubview(field)
      return field
    }

    private func removeDetail() {
      detail?.abortEditing()
      detail?.removeFromSuperview()
      detail = nil
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let detail else { return }
      let frame = CGRect(
        x: flashFrame.minX, y: detail.frame.minY - Theme.Spacing.small,
        width: flashFrame.width, height: detail.frame.height + 2 * Theme.Spacing.small)
      NSColor.quinaryLabelColor.setFill()
      NSBezierPath(roundedRect: frame, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
        .fill()
    }

    func settle() {}
  }
#endif
