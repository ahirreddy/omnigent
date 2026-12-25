#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class MacDetailedActivity: TranscriptFlippedView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let disclosures: TranscriptDisclosures
    private let title = NativeLabel("", secondary: true, lines: 2)
    private let subtitle = NativeLabel("", secondary: true, lines: 1)
    private let status = NativeLabel("", secondary: true, lines: 1)
    private let icon = NativeIcon()
    private let progress = NativeIcon()
    private let chevron = NativeIcon(tintColor: .tertiaryLabel)
    let toggle = TranscriptOverlayToggle.makeOverlayToggle()
    private var row: Row?
    private var key = ""
    private var width: CGFloat = 0
    private var serial = -1
    private var body: Body?
    private var observingWrap = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, self.disclosures) = (style, disclosures)
      super.init(frame: .zero)
      configureAccessibility(isElement: true)
      title.cell?.truncatesLastVisibleLine = true
      chevron.image = TranscriptTableFoldButton.chevronImage
      chevron.wantsLayer = true
      for view in [title, subtitle, status, progress, icon, chevron] as [NSView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
      toggle.setPrimaryAction(target: self, action: #selector(disclose))
      addSubview(toggle)
    }
    required init?(coder: NSCoder) { nil }
    private var unsupported: Bool { row?.activity?.kind == .unknown }
    func show(_ source: Row, width: CGFloat) {
      guard let values = style.environment.values else { return }
      let row = supportedPresentation(source)
      guard let activity = row.activity else { return }
      let compaction = activity.kind == .compaction
      let prefix = compaction ? "compaction" : (activity.kind == .unknown ? "unknown" : "activity")
      let key = "\(prefix)-\(row.id)"
      let enabled = compaction || !activity.details.isEmpty
      let expanded = enabled && disclosures.madeChoice(key) == true
      let refresh = self.row != row || serial != style.serial || expanded != (body != nil)
      guard refresh || self.width != width else { return }
      if self.row?.id != row.id || !expanded { detachView(&body) }
      (self.row, self.key, self.width, serial) = (row, key, width, style.serial)
      if refresh {
        configure(activity, row: row, values: values, expanded: expanded)
        identify(key)
        toggle.isHidden = !enabled
        toggle.isEnabled = enabled && values.isEnabled
        toggle.hoverColor = compaction ? nil : style.palette?.hover
        toggle.configureAccessibility(
          id: enabled ? "\(prefix)-toggle-\(row.id)" : "", label: activity.title,
          value: expanded ? "Expanded" : "Collapsed",
          help: String(localized: "Shows details", locale: values.locale))
        toggle.setAccessibilityExpanded(expanded)
        if expanded { showBody(row, activity: activity, values: values) }
      }
      place()
    }
    private func supportedPresentation(_ row: Row) -> Row {
      if let activity = row.activity, activity.kind != .unknown { return row }
      var presented = row
      let raw = row.activity ?? Activity(kind: .unknown, title: "Activity", summary: row.text)
      presented.activity = Activity(
        kind: .unknown, title: raw.title.isEmpty ? "Unsupported item" : raw.title,
        summary: raw.summary.isEmpty
          ? "This item type is not supported in the app yet." : raw.summary,
        status: "Unsupported", details: raw.details)
      return presented
    }
    private func configure(
      _ activity: Activity, row: Row, values: NativeViewContext, expanded: Bool
    ) {
      let compact = activity.kind == .compaction
      let rtl = values.layoutDirection == .rightToLeft
      title.font = compact ? Theme.Typography.section : Theme.Typography.label
      title.value = activity.title
      subtitle.value = expanded || activity.details.isEmpty ? activity.summary : ""
      subtitle.isHidden = compact || subtitle.value.isEmpty
      subtitle.font = activity.kind == .command ? Theme.codeFont : values.font(.caption1)
      status.font = values.font(.caption1, weight: unsupported ? .medium : nil)
      status.value = activity.status?.replacingOccurrences(of: "_", with: " ").capitalized ?? ""
      status.isHidden = compact || activity.isFailure || status.value.isEmpty
      for label in [title, subtitle, status] { label.align(rtl ? .right : .left) }
      icon.image = NativeImage.symbol(activity.kind.systemImage)
      icon.contentTintColor = tint(activity, values: values)
      let state = ActivityStatusView(isRunning: row.isStreaming, isFailure: activity.isFailure)
        .state
      progress.isHidden = compact || unsupported || !(row.isStreaming || activity.isFailure)
      progress.image = NativeImage.symbol(state.symbol)
      progress.contentTintColor =
        state == .failed ? Theme.failure.resolve(in: values) : .secondaryLabel
      chevron.isHidden = compact || activity.details.isEmpty
      chevron.frameCenterRotation = expanded ? -90 : (rtl ? 180 : 0)
      let isGroup = compact || !activity.details.isEmpty
      configureAccessibility(role: isGroup ? .group : .staticText)
      var spoken = [title, subtitle, status].filter { !$0.isHidden }.map(\.value)
      if !progress.isHidden {
        var label = state.label
        label.locale = values.locale
        spoken.append(String(localized: label))
      }
      setAccessibilityLabelOptional(isGroup ? nil : spoken.joined(separator: ", "))
    }
    private func tint(_ activity: Activity, values: NativeViewContext) -> NSColor {
      if activity.kind == .compaction { return .secondaryLabel }
      if activity.isFailure { return Theme.failure.resolve(in: values) }
      switch activity.kind {
      case .policy: return Theme.warning.resolve(in: values)
      case .routing: return .systemPurple
      default: return .secondaryLabel
      }
    }
    @objc private func disclose() {
      guard toggle.isEnabled, let row else { return }
      disclosures.choice(key).isExpanded = body == nil
      show(row, width: width)
      changed?()
    }
    private func showBody(_ row: Row, activity: Activity, values: NativeViewContext) {
      let content = mount(&body) {
        let view = Body()
        view.changed = { [weak self] in self?.refresh() }
        return view
      }
      content.show(row, activity: activity, style: style, values: values)
      if !observingWrap && activity.details.contains(where: \.isCode) {
        observingWrap = true
        style.environment.onNextCodeWrapChange { [weak self] in
          guard let self else { return }
          observingWrap = false
          guard body != nil, let current = self.row, let next = current.activity,
            let values = self.style.environment.values
          else { return }
          self.showBody(current, activity: next, values: values)
          refresh()
        }
      }
    }
    private func refresh() {
      let previous = height
      place()
      if previous != height { changed?() }
    }
  }

  extension MacDetailedActivity {
    private func place() {
      let rtl = style.environment.values?.layoutDirection == .rightToLeft
      let compact = row?.activity?.kind == .compaction
      height = compact ? compactionHeader(rtl: rtl) : header(rtl: rtl)
      toggle.frame = CGRect(x: 0, y: 0, width: width, height: height)
      if let body, let row {
        if compact { height += Theme.Spacing.small }
        let size = body.place(row: row, width: width, style: style)
        body.frame = CGRect(x: 0, y: height, width: width, height: size)
        height += size
      }
      setNeedsRedraw()
    }
    private func header(rtl: Bool) -> CGFloat {
      let gap = min(Theme.Spacing.small, width / 15)
      let side = min(Theme.Control.icon, width / 9)
      let top = Theme.Spacing.small
      let line = max(side, ceil(title.cell?.cellSize.height ?? 0))
      func place(
        _ view: NSView, _ start: CGFloat, _ length: CGFloat, _ offset: CGFloat, _ size: CGFloat
      ) {
        view.frame = CGRect.rtl(
          leading: start, top: offset, width: length, height: size, in: width, rtl: rtl)
      }
      place(icon, gap, side, top + (line - side) / 2, side)
      var trailing = width - gap
      for view in [chevron, progress, status] as [NSView] where !view.isHidden {
        let natural = view.intrinsicContentSize
        let padding = unsupported && view === status ? min(7, width / 30) : 0
        let length = min(view === status ? width / 4 : side, ceil(natural.width))
        trailing -= length + padding
        place(view, trailing, length, top + (line - natural.height) / 2, natural.height)
        trailing -= gap + padding
      }
      let leading = 2 * gap + side
      let available = max(0, trailing - leading)
      let titleHeight = MacToolDetailStyle.height(title, width: available)
      place(title, leading, available, top, titleHeight)
      if subtitle.isHidden { return top * 2 + max(line, titleHeight) }
      place(
        subtitle, leading, available, title.frame.maxY + Theme.Spacing.tiny,
        ceil(subtitle.intrinsicContentSize.height))
      return subtitle.frame.maxY + top
    }
    private func compactionHeader(rtl: Bool) -> CGFloat {
      let side = min(Theme.Control.icon, width / 3)
      let gap = min(Theme.Spacing.small, width / 6)
      let label = min(width - side - gap, ceil(title.cell?.cellSize.width ?? 0))
      let height = max(side, MacToolDetailStyle.height(title, width: label))
      let left = (width - side - gap - label) / 2
      icon.frame = CGRect.rtl(
        leading: left, top: 0, width: side, height: height, in: width, rtl: rtl)
      title.frame = CGRect.rtl(
        leading: left + side + gap, top: 0, width: label, height: height, in: width, rtl: rtl)
      return height
    }
    private func drawUnsupported() {
      let badge = status.frame.insetBy(dx: -min(7, width / 30), dy: -2.5)
      let radius = badge.height / 2
      NSColor.secondaryLabelColor.withAlphaComponent(0.12).setFill()
      NSBezierPath(roundedRect: badge, xRadius: radius, yRadius: radius).fill()
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      context.saveGState()
      context.setLineDash(phase: 0, lengths: [4, 3])
      context.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
      context.addPath(
        NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
          xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium
        ).cgPath)
      context.strokePath()
      context.restoreGState()
    }
    override func draw(_ dirtyRect: NSRect) {
      if unsupported { drawUnsupported() }
      guard row?.activity?.kind == .compaction else { return }
      let length = min(icon.frame.minX, title.frame.minX) - Theme.Spacing.medium
      guard length > 0 else { return }
      NSColor.separatorColor.setFill()
      for start in [0, width - length] {
        CGRect(x: start, y: floor(toggle.frame.midY), width: length, height: 0.5).fill()
      }
    }
  }

  extension MacDetailedActivity {
    private final class Body: TranscriptFlippedView {
      private let sections = MacToolRawSections()
      private var note: MacRecordedActivityNote?
      private var files: (any TranscriptTableAccessorySurface)?
      private var placing = false
      var changed: (() -> Void)?
      override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(sections)
      }
      required init?(coder: NSCoder) { nil }
      func show(
        _ row: Row, activity: Activity, style: TranscriptTableTextStyle, values: NativeViewContext
      ) {
        let compact = activity.kind == .compaction
        if compact { applyCardSurface(in: values) } else { wantsLayer = false }
        if activity.kind == .browser || activity.kind == .clientTask {
          if note == nil {
            let message = MacRecordedActivityNote()
            insert(message, below: sections)
            note = message
          }
        } else {
          detachView(&note)
        }
        sections.show(
          activity.details, row: row.id,
          style: MacToolDetailStyle(values, wrap: style.environment.toolCodeWrapBinding))
      }
      func place(row: Row, width: CGFloat, style: TranscriptTableTextStyle) -> CGFloat {
        placing = true
        defer { placing = false }
        let inset = min(Theme.Spacing.medium, width / 4)
        let available = width - 2 * inset
        let compact = row.activity?.kind == .compaction
        var top = compact ? Theme.Spacing.medium : 0
        if let note, let values = style.environment.values {
          let size = note.show(
            String(
              localized: "Recorded activity only. Nothing runs on this device.",
              locale: values.locale), font: .caption1, width: available, values: values)
          note.frame = CGRect(x: inset, y: top, width: available, height: size)
          top += size + Theme.Spacing.small
        }
        let height = sections.place(width: available)
        sections.frame = CGRect(x: inset, y: top, width: available, height: height)
        top += height
        if compact || row.activity?.kind == .unknown || row.attachments.isEmpty {
          files?.removeFromSuperview()
          files = nil
        } else {
          let attachments = TranscriptTableAccessory.attachments(row.attachments)
          let renderer = TranscriptTableAccessoryRenderer(
            attachments, style: style, width: available)
          let cards = renderer.surface(keeping: files, in: self, style: style) { [weak self] in
            guard let self, !placing else { return }
            changed?()
          }
          files = cards
          cards.show(attachments, rowID: row.id, width: available)
          cards.frame = CGRect(
            origin: CGPoint(x: inset, y: top + Theme.Spacing.small),
            size: cards.idealSize)
          top = cards.frame.maxY
        }
        return top + Theme.Spacing.medium
      }
    }
  }

  final class MacWorkedProse: TranscriptFlippedView, MacMarkdownLinkOwner {
    let source: String
    let style: MessageTextStyle
    let openURL: ((URL) -> Void)?
    private var paragraphs: [(field: MacMarkdownLinkField, gap: CGFloat)] = []
    private var lastWidth: CGFloat?
    private var height: CGFloat = 0
    init?(_ source: String, palette: MessageTextPalette, environment: TranscriptTableEnvironment) {
      let ramp = palette.style.ramp
      let split = MessageTextSplits.shared.split(source, ramp: ramp)
      guard split.cited.isEmpty, split.pieces.count == 1, let piece = split.pieces.first,
        piece.inlineMath.isEmpty, case .text(let blocks) = piece.content
      else { return nil }
      let texts = blocks.compactMap { block -> AttributedString? in
        guard case .paragraph(let text) = block, !text.isQuestionReplyQuote else { return nil }
        return text
      }
      guard texts.count == blocks.count else { return nil }
      self.source = source
      style = palette.style
      openURL = { [weak environment] url in
        guard let values = environment?.values else { return }
        TranscriptTableTextCell.openURL(in: values)(url)
      }
      super.init(frame: .zero)
      let builder = MessageTextBuilder(palette: palette)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byWordWrapping
      paragraph.minimumLineHeight = ramp.bodyLineHeight
      paragraph.maximumLineHeight = ramp.bodyLineHeight
      for (index, text) in texts.enumerated() {
        let content = NSMutableAttributedString(
          attributedString: builder.inline(text, size: ramp.body, color: palette.secondary))
        content.addAttribute(
          .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: content.length))
        for link in MessageTextDocument.links(in: content) {
          content.addAttributes(
            [.foregroundColor: palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue],
            range: link.range)
        }
        let field = MacMarkdownLinkField(wrappingLabelWithString: "")
        field.linkOwner = self
        field.isSelectable = true
        field.allowsEditingTextAttributes = true
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.attributedStringValue = content
        addSubview(field)
        let gap = ramp.spacing(above: blocks[index], after: index > 0 ? blocks[index - 1] : nil)
        paragraphs.append((field, gap))
      }
    }
    required init?(coder: NSCoder) { nil }
    func place(width: CGFloat, top: CGFloat) -> CGFloat {
      if lastWidth != width {
        (lastWidth, height) = (width, 0)
        for (field, gap) in paragraphs {
          height += gap
          let insets = field.alignmentRectInsets
          let fieldWidth = width + insets.left + insets.right
          let bounds = NSRect(x: 0, y: 0, width: fieldWidth, height: .greatestFiniteMagnitude)
          let row = field.cell?.cellSize(forBounds: bounds).height ?? 0
          field.frame = NSRect(x: -insets.left, y: height, width: fieldWidth, height: row)
          height += row
        }
        height = ceil(height)
      }
      frame = CGRect(x: Theme.Spacing.section, y: top, width: width, height: height)
      return height
    }
  }

  final class MacMessageAnnotation: TranscriptFlippedView, TranscriptTableAccessorySurface {
    private let style: TranscriptTableTextStyle
    private let icon = NativeIcon(tintColor: .secondaryLabel)
    private let title = NativeLabel("", secondary: true)
    private let note = NativeLabel("", secondary: true)
    private let arrow = NativeIcon(tintColor: .secondaryLabel)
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
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      configureAccessibility(isElement: true)
      for image in [icon, arrow] { image.imageScaling = .scaleProportionallyDown }
      for view in [icon, title, arrow, note] as [NSView] {
        view.configureAccessibility(isElement: false)
        addSubview(view)
      }
      toggle.title = ""
      toggle.isBordered = false
      toggle.configureAccessibility(isElement: true)
      toggle.cell?.setAccessibilityElement(false)
      toggle.setPrimaryAction(target: self, action: #selector(disclose))
      addSubview(toggle)
    }
    required init?(coder: NSCoder) { nil }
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
      (self.accessory, self.rowID, serial, offeredWidth) = (
        accessory, rowID, style.serial, max(0, width)
      )
      if changed || expanded != (details != nil) { configure(values, expanded: expanded) }
      place()
    }
    private func configure(_ values: NativeViewContext, expanded: Bool) {
      rightToLeft = values.layoutDirection == .rightToLeft
      for field in [title, note] { field.align(rightToLeft ? .right : .left) }
      toggle.isHidden = key == nil
      let image: String
      let font: NSFont
      switch accessory {
      case .designSubject(let request):
        toggle.isEnabled = false
        toggle.identify(nil)
        arrow.isHidden = true
        image = request.kind == .element ? "cursorarrow.click.2" : "pencil.and.scribble"
        font = values.font(.callout)
        title.value = request.subject
        note.isHidden = !request.noScreenshot
        note.font = values.font(.caption1)
        note.value = request.noScreenshot ? DesignRequest.noScreenshotNote : ""
        configureAccessibility(
          id: "design-request-subject",
          label: [title.value, note.value].filter { !$0.isEmpty }.joined(separator: ", "),
          role: .staticText)
      case .unsupported(let activity):
        note.isHidden = true
        note.value = ""
        image = "eye.slash"
        font = values.font(.footnote)
        title.value = UnsupportedContentView.title(activity.title)
        configureAccessibility(role: .group)
        identify(nil)
        setAccessibilityLabelOptional(nil)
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
      var state: LocalizedStringResource = expanded ? "Expanded" : "Collapsed"
      state.locale = values.locale
      toggle.configureAccessibility(
        id: "unsupported-content-\(rowID)", label: title.value,
        value: canExpand ? String(localized: state) : "")
      toggle.setAccessibilityExpanded(expanded)
      arrow.isHidden = !canExpand
      arrow.showSymbol(
        TranscriptChevron.symbol(expanded: expanded, rtl: rightToLeft),
        pointSize: values.font(.caption2).pointSize, weight: .semibold)
      guard expanded else {
        removeDetails()
        return
      }
      let body = mount(&details) { MacToolRawSections() }
      body.show(
        activity.details, row: rowID,
        style: MacToolDetailStyle(values, wrap: style.environment.toolCodeWrapBinding))
      if activity.details.contains(where: \.isCode) { observeWrap() }
    }
    private func removeDetails() { detachView(&details) }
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
      let arrowWidth = arrow.isHidden ? 0 : min(arrow.symbolSize.width, offeredWidth / 5)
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
        CGRect.rtl(
          leading: offset, top: top, width: span, height: length, in: width, rtl: rightToLeft)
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
      requestLayout()
    }
    override func layout() {
      super.layout()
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
