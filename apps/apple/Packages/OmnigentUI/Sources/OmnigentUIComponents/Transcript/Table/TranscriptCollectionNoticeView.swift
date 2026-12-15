import OmnigentPlatform

#if os(iOS) || os(macOS)
  extension TranscriptTableRow {
    var systemNotice: Activity? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        !row.isStreaming, let activity = row.activity, activity.kind == .systemNotice
      else { return nil }
      return activity
    }
  }
#endif

#if os(iOS)
  import UIKit

  /// A centered runtime notice. Only an open notice needs a selectable text view.
  final class TranscriptCollectionNoticeView: UIView, TranscriptCollectionFlashRow {
    let style: TranscriptCollectionTextStyle
    private let disclosures: TranscriptDisclosures
    private let header = TouchPrimaryActionButton(type: .custom)
    private let symbol = UIImageView()
    private let title = UILabel()
    private let chevron = UIImageView()
    private var detail: UITextView?
    private var body: String?
    private var expanded = false
    private var styleSerial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.activity) }
    var rowView: UIView { self }
    var sizeChanged: ((TranscriptCollectionNoticeView) -> Void)?
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private(set) var flashFrame = CGRect.zero

    init(style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      title.numberOfLines = 0
      title.textColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      chevron.contentMode = .scaleAspectFit
      for view in [symbol, title, chevron] {
        view.isAccessibilityElement = false
        view.tintColor = .secondaryLabel
        header.addSubview(view)
      }
      header.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
      addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let open = disclosures.madeChoice(TranscriptMarker.noticeKey(row.id)) == true
      guard shown != next || styleSerial != style.serial || expanded != (open && body != nil)
      else { return }
      if shown?.id != next.id || shown?.version != version || styleSerial != style.serial {
        guard let notice = row.systemNotice else { return }
        if shown?.id != next.id { removeDetail() }
        body = TranscriptMarker.noticeBody(notice)
        configureHeader(notice, id: row.id)
      }
      shown = next
      styleSerial = style.serial
      expanded = open && body != nil
      layoutNotice()
      showFlash(style.environment.unobservedValues?.transcriptFocus?.flashedRowID)
    }

    private var font: UIFont {
      let size = style.environment.unobservedValues?.dynamicTypeSize ?? .large
      return .preferredFont(
        forTextStyle: .callout,
        compatibleWith: UITraitCollection(preferredContentSizeCategory: size.category)
      )
    }

    private func configureHeader(_ notice: Activity, id: String) {
      let font = font
      semanticContentAttribute =
        style.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let text = NSMutableAttributedString(
        string: String(localized: "System:", locale: style.locale),
        attributes: [.font: UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)])
      text.append(NSAttributedString(string: " " + notice.title, attributes: [.font: font]))
      title.attributedText = text
      symbol.image = UIImage(
        systemName: TranscriptMarker.noticeSymbol(notice.status),
        withConfiguration: UIImage.SymbolConfiguration(font: font))
      header.isEnabled = body != nil
      header.isPointerInteractionEnabled = body != nil
      header.isAccessibilityElement = body != nil
      header.accessibilityIdentifier = body == nil ? nil : "system-notice-toggle-\(id)"
      header.accessibilityHint = body == nil ? nil : String(localized: "Shows details")
      header.accessibilityLabel = text.string
      isAccessibilityElement = body == nil
      accessibilityTraits = .staticText
      accessibilityLabel = body == nil ? text.string : nil
      accessibilityIdentifier = "system-notice-\(id)"
    }

    @objc private func toggle() {
      guard let shown, body != nil else { return }
      expanded.toggle()
      disclosures.choice(TranscriptMarker.noticeKey(shown.id)).isExpanded = expanded
      disclosures.changed()
      layoutNotice()
      sizeChanged?(self)
    }

    private func layoutNotice() {
      guard let shown else { return }
      let column = style.metrics(width: shown.width)
      let width = column.columnWidth
      chevron.isHidden = body == nil
      if body != nil {
        chevron.image = UIImage(
          systemName: expanded ? "chevron.down" : "chevron.forward",
          withConfiguration: UIImage.SymbolConfiguration(
            pointSize: style.captionFont.pointSize, weight: .semibold))
        header.accessibilityValue =
          expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      } else {
        header.accessibilityValue = nil
      }
      placeHeader(width: width, origin: column.columnX)
      var bottom = header.frame.maxY
      if expanded, let body {
        let detail = displayDetail(body)
        let height = ceil(
          detail.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        detail.frame = CGRect(
          x: column.columnX, y: bottom + Theme.Spacing.extraSmall, width: width, height: height)
        bottom = detail.frame.maxY
      } else {
        removeDetail()
      }
      flashFrame = CGRect(x: column.columnX, y: 0, width: width, height: bottom)
      flashView?.frame = flashFrame
    }

    private func placeHeader(width: CGFloat, origin: CGFloat) {
      let gap = min(Theme.Spacing.small, width / 8)
      func symbolSize(_ view: UIImageView) -> CGSize {
        guard !view.isHidden, let size = view.image?.size else { return .zero }
        return CGSize(width: min(width / 5, size.width), height: size.height)
      }
      let icon = symbolSize(symbol)
      let arrow = symbolSize(chevron)
      let leading = gap + icon.width + gap
      let trailing = gap + (chevron.isHidden ? 0 : arrow.width + gap)
      let available = max(1, width - leading - trailing)
      let size = title.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
      let textWidth = min(available, ceil(size.width))
      let total = leading + textWidth + trailing
      let height = max(
        body == nil ? 0 : Theme.Control.target,
        ceil(max(icon.height, size.height, arrow.height) + 2 * Theme.Spacing.tiny))
      header.frame = CGRect(x: origin + (width - total) / 2, y: 0, width: total, height: height)
      let rtl = style.layoutDirection == .rightToLeft
      func frame(_ start: CGFloat, _ size: CGSize) -> CGRect {
        CGRect(
          x: rtl ? total - start - size.width : start, y: (height - size.height) / 2,
          width: size.width, height: size.height)
      }
      symbol.frame = frame(gap, icon)
      title.frame = frame(leading, CGSize(width: textWidth, height: ceil(size.height)))
      chevron.frame = frame(total - gap - arrow.width, arrow)
    }

    private func displayDetail(_ body: String) -> UITextView {
      let view = detail ?? UITextView(usingTextLayoutManager: false)
      if detail == nil {
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
        view.textContainer.lineBreakMode = .byTruncatingTail
        let horizontal = Theme.Spacing.medium
        let vertical = Theme.Spacing.small
        view.textContainerInset = UIEdgeInsets(
          top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        view.layer.cornerRadius = Theme.Radius.medium
        view.layer.cornerCurve = .continuous
        view.backgroundColor = .quaternarySystemFill
        view.textColor = .secondaryLabel
        addSubview(view)
        detail = view
      }
      let font = font
      if view.font != font { view.font = font }
      if view.text != body { view.text = body }
      return view
    }

    private func removeDetail() {
      detail?.removeFromSuperview()
      detail = nil
    }

    func idealHeight(at width: CGFloat) -> CGFloat { flashFrame.height + Theme.Spacing.row }
    func didLeaveScreen() { endFlash() }
  }
#endif
