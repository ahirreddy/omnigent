#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The subject below a design request or the disclosure for a message part the app can't show.
  final class MacMessageAnnotation: NSView, TranscriptTableAccessorySurface {
    private let style: TranscriptTableTextStyle
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private let arrow = NSImageView()
    private let toggle = TranscriptLinkButton()
    private var details: MacToolRawSections?
    private var observingWrap = false
    private var rightToLeft = false
    private var symbol: TranscriptTableCaptionLabel?
    private var key: String?
    private var rowID = ""
    private var offeredWidth: CGFloat = 0
    private var serial = -1
    private(set) var accessory: TranscriptTableAccessory?
    private(set) var idealSize = CGSize.zero
    override var intrinsicContentSize: CGSize { idealSize }
    override var isFlipped: Bool { true }
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      setAccessibilityElement(true)
      for field in [title, note] {
        field.isSelectable = false
        field.textColor = .secondaryLabelColor
      }
      for image in [icon, arrow] {
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = .secondaryLabelColor
      }
      for view in [icon, title, arrow, note] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      toggle.title = ""
      toggle.isBordered = false
      toggle.setAccessibilityElement(true)
      toggle.cell?.setAccessibilityElement(false)
      toggle.target = self
      toggle.action = #selector(disclose)
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let changed = self.accessory != accessory || self.rowID != rowID || serial != style.serial
      let previousKey = key
      let values = style.environment.values ?? NativeViewContext()
      let expanded: Bool
      switch accessory {
      case .designSubject:
        key = nil
        expanded = false
      case .unsupported(let activity):
        let next = "unsupported-\(rowID)-\(activity.title)"
        key = next
        let open =
          values.transcriptDisclosures.map { $0.madeChoice(next) == true }
          ?? (previousKey == next && details != nil)
        expanded = open && !activity.details.isEmpty
      default: return
      }
      if previousKey != key {
        toggle.cancelPress()
        removeDetails()
      }
      self.accessory = accessory
      self.rowID = rowID
      serial = style.serial
      offeredWidth = max(0, width)
      if changed || expanded != (details != nil) { configure(values, expanded: expanded) }
      place()
    }

    private func configure(_ values: NativeViewContext, expanded: Bool) {
      let context = values
      rightToLeft = values.layoutDirection == .rightToLeft
      for field in [title, note] { field.alignment = rightToLeft ? .right : .left }
      toggle.isHidden = key == nil
      let image: String
      let font: NSFont
      switch accessory {
      case .designSubject(let request):
        toggle.isEnabled = false
        toggle.setAccessibilityIdentifier(nil)
        arrow.isHidden = true
        image = request.kind == .element ? "cursorarrow.click.2" : "pencil.and.scribble"
        font = context.font(.callout)
        title.stringValue = request.subject
        note.isHidden = !request.noScreenshot
        note.font = context.font(.caption1)
        note.stringValue = request.noScreenshot ? DesignRequest.noScreenshotNote : ""
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("design-request-subject")
        setAccessibilityLabel(
          [title.stringValue, note.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
      case .unsupported(let activity):
        note.isHidden = true
        note.stringValue = ""
        image = "eye.slash"
        font = context.font(.footnote)
        title.stringValue = UnsupportedContentView.title(activity.title)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier(nil)
        setAccessibilityLabel(nil)
        configureDisclosure(activity, values: values, expanded: expanded)
      default: return
      }
      title.font = font
      symbol = TranscriptTableCaptionLabel(symbol: image, font: font)
      icon.image = symbol?.image
    }

    private func configureDisclosure(
      _ activity: Activity, values: NativeViewContext, expanded: Bool
    ) {
      let canExpand = !activity.details.isEmpty
      toggle.isEnabled = values.isEnabled && canExpand
      toggle.setAccessibilityIdentifier("unsupported-content-\(rowID)")
      toggle.setAccessibilityLabel(title.stringValue)
      toggle.setAccessibilityExpanded(expanded)
      var state: LocalizedStringResource = expanded ? "Expanded" : "Collapsed"
      state.locale = values.locale
      toggle.setAccessibilityValue(canExpand ? String(localized: state) : "")
      arrow.isHidden = !canExpand
      let font = values.font(.caption2)
      arrow.image = NSImage(
        systemSymbolName: expanded
          ? "chevron.down" : (rightToLeft ? "chevron.left" : "chevron.right"),
        accessibilityDescription: nil)?.withSymbolConfiguration(
          .init(pointSize: font.pointSize, weight: .semibold))
      guard expanded else {
        removeDetails()
        return
      }
      let body = details ?? MacToolRawSections()
      if details == nil {
        details = body
        addSubview(body)
      }
      body.show(
        activity.details, row: rowID,
        style: MacToolDetailStyle(values, wrap: style.environment.toolCodeWrapBinding))
      if activity.details.contains(where: \.isCode) { observeWrap() }
    }

    private func removeDetails() {
      details?.removeFromSuperview()
      details = nil
    }

    private func observeWrap() {
      guard !observingWrap else { return }
      observingWrap = true
      style.environment.onNextCodeWrapChange { [weak self] in
        guard let self else { return }
        self.observingWrap = false
        if self.details != nil { self.refresh(expanded: true) }
      }
    }

    @objc private func disclose() {
      guard toggle.isEnabled, let key else { return }
      let expanded = details == nil
      let store = style.environment.values?.transcriptDisclosures
      store?.choice(key).isExpanded = expanded
      refresh(expanded: expanded)
      store?.changed()
    }

    private func refresh(expanded: Bool) {
      guard let values = style.environment.values else { return }
      let previous = idealSize
      configure(values, expanded: expanded)
      place()
      if previous != idealSize { sizeChanged?() }
    }
  }

  extension MacMessageAnnotation {
    private func place() {
      guard let symbol else { return }
      let spacing = key == nil ? Theme.Spacing.small : Theme.Spacing.extraSmall
      let gap = min(spacing, offeredWidth / 8)
      let iconWidth = min(symbol.imageFrame.width, offeredWidth / 4)
      let arrowWidth = arrow.isHidden ? 0 : min(arrow.image?.size.width ?? 0, offeredWidth / 5)
      let leading = iconWidth + gap
      let trailing = arrow.isHidden ? 0 : arrowWidth + gap
      let titleWidth = min(
        ceil(title.attributedStringValue.size().width), offeredWidth - leading - trailing)
      let headerWidth = leading + titleWidth + trailing
      let noteWidth =
        note.isHidden ? 0 : min(offeredWidth, ceil(note.attributedStringValue.size().width))
      let width = details == nil ? max(headerWidth, noteWidth) : offeredWidth
      let inset = TranscriptTableFoldButton.labelInset
      let textHeight = RoutingText.height(title, width: titleWidth + 2 * inset)
      let height =
        key == nil
        ? ceil(max(symbol.height, symbol.textTop + textHeight))
        : max(textHeight, symbol.imageFrame.height)
      func frame(_ offset: CGFloat, _ span: CGFloat, _ top: CGFloat, _ length: CGFloat) -> CGRect {
        CGRect(x: rightToLeft ? width - offset - span : offset, y: top, width: span, height: length)
      }
      let textTop = key == nil ? symbol.textTop : (height - textHeight) / 2
      title.frame = frame(leading, titleWidth, textTop, textHeight).insetBy(dx: -inset, dy: 0)
      icon.frame =
        key == nil
        ? frame(0, iconWidth, symbol.imageFrame.minY, symbol.imageFrame.height)
        : frame(0, iconWidth, 0, height)
      arrow.frame = frame(headerWidth - arrowWidth, arrowWidth, 0, height)
      toggle.frame = frame(0, width, 0, height)
      var bottom = height
      if !note.isHidden {
        let length = RoutingText.height(note, width: noteWidth + 2 * inset)
        note.frame = frame(0, noteWidth, height + Theme.Spacing.tiny, length).insetBy(
          dx: -inset, dy: 0)
        bottom = note.frame.maxY
      }
      if let details {
        let length = details.place(width: width)
        details.frame = frame(0, width, height + Theme.Spacing.small, length)
        bottom = details.frame.maxY
      }
      idealSize = CGSize(width: width, height: bottom)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      // Assistant messages offer the entire text column, even to a short disclosure.
      toggle.frame = CGRect(x: 0, y: 0, width: bounds.width, height: toggle.frame.height)
      if rightToLeft && bounds.width > 0 {
        let offset = bounds.width - icon.frame.maxX
        if offset != 0 {
          for view in [icon, title, arrow, note] as [NSView] {
            view.frame = view.frame.offsetBy(dx: offset, dy: 0)
          }
        }
      }
    }
  }
#endif
