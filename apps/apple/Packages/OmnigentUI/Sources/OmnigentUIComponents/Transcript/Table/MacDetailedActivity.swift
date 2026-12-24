#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// Recorded activity and compaction share a lazily mounted detail body.
  final class MacDetailedActivity: NSView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let disclosures: TranscriptDisclosures
    private let title = NSTextField(wrappingLabelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let progress = NSImageView()
    private let chevron = NSImageView()
    let toggle = TranscriptMessageActionButton()
    private var row: Row?
    private var key = ""
    private var width: CGFloat = 0
    private var serial = -1
    private var body: Body?
    private var observingWrap = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      setAccessibilityElement(true)
      title.cell?.truncatesLastVisibleLine = true
      title.maximumNumberOfLines = 2
      subtitle.lineBreakMode = .byTruncatingTail
      status.lineBreakMode = .byTruncatingTail
      chevron.image = TranscriptTableFoldButton.chevronImage
      chevron.contentTintColor = .tertiaryLabelColor
      chevron.wantsLayer = true
      for view in [title, subtitle, status, progress, icon, chevron] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      toggle.title = ""
      toggle.isBordered = false
      toggle.target = self
      toggle.action = #selector(disclose)
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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
      if self.row?.id != row.id || !expanded {
        body?.removeFromSuperview()
        body = nil
      }
      self.row = row
      self.key = key
      self.width = width
      serial = style.serial
      if refresh {
        configure(activity, row: row, values: values, expanded: expanded)
        setAccessibilityIdentifier(key)
        toggle.isHidden = !enabled
        toggle.isEnabled = enabled && values.isEnabled
        toggle.hoverColor = compaction ? nil : style.palette?.hover
        toggle.setAccessibilityIdentifier(enabled ? "\(prefix)-toggle-\(row.id)" : "")
        toggle.setAccessibilityLabel(activity.title)
        toggle.setAccessibilityExpanded(expanded)
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        toggle.setAccessibilityHelp(String(localized: "Shows details", locale: values.locale))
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
      let font = compact ? Theme.Typography.section : Theme.Typography.label
      let rtl = values.layoutDirection == .rightToLeft
      title.font = font
      title.stringValue = activity.title
      subtitle.stringValue = expanded || activity.details.isEmpty ? activity.summary : ""
      subtitle.isHidden = compact || subtitle.stringValue.isEmpty
      let subtitleFont = activity.kind == .command ? Theme.codeFont : values.font(.caption1)
      subtitle.font = subtitleFont
      let statusFont = values.font(.caption1, weight: unsupported ? .medium : nil)
      status.font = statusFont
      status.stringValue =
        activity.status?.replacingOccurrences(of: "_", with: " ").capitalized ?? ""
      status.isHidden = compact || activity.isFailure || status.stringValue.isEmpty
      for label in [title, subtitle, status] {
        label.textColor = .secondaryLabelColor
        label.alignment = rtl ? .right : .left
      }
      icon.image = NSImage(
        systemSymbolName: activity.kind.systemImage, accessibilityDescription: nil)
      icon.contentTintColor = tint(activity, values: values)
      let state = ActivityStatusView(isRunning: row.isStreaming, isFailure: activity.isFailure)
        .state
      progress.isHidden = compact || unsupported || !(row.isStreaming || activity.isFailure)
      progress.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
      progress.contentTintColor =
        state == .failed ? Theme.failure.resolve(in: values) : .secondaryLabelColor
      chevron.isHidden = compact || activity.details.isEmpty
      chevron.frameCenterRotation = expanded ? -90 : (rtl ? 180 : 0)
      setAccessibilityRole(compact || !activity.details.isEmpty ? .group : .staticText)
      var spoken = [title, subtitle, status].filter { !$0.isHidden }.map(\.stringValue)
      if !progress.isHidden {
        var label = state.label
        label.locale = values.locale
        spoken.append(String(localized: label))
      }
      setAccessibilityLabel(
        compact || !activity.details.isEmpty ? nil : spoken.joined(separator: ", "))
    }

    private func tint(_ activity: Activity, values: NativeViewContext) -> NSColor {
      if activity.kind == .compaction { return .secondaryLabelColor }
      if activity.isFailure { return Theme.failure.resolve(in: values) }
      switch activity.kind {
      case .policy: return Theme.warning.resolve(in: values)
      case .routing: return .systemPurple
      default: return .secondaryLabelColor
      }
    }

    @objc private func disclose() {
      guard toggle.isEnabled, let row else { return }
      disclosures.choice(key).isExpanded = body == nil
      show(row, width: width)
      changed?()
    }

    private func showBody(_ row: Row, activity: Activity, values: NativeViewContext) {
      let content = body ?? Body()
      if body == nil {
        addSubview(content)
        body = content
        content.changed = { [weak self] in self?.refresh() }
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
      needsDisplay = true
    }

    private func header(rtl: Bool) -> CGFloat {
      let gap = min(Theme.Spacing.small, width / 15)
      let side = min(Theme.Control.icon, width / 9)
      let top = Theme.Spacing.small
      let line = max(side, ceil(title.cell?.cellSize.height ?? 0))
      func place(
        _ view: NSView, _ start: CGFloat, _ length: CGFloat, _ offset: CGFloat, _ size: CGFloat
      ) {
        view.frame = CGRect(
          x: rtl ? width - start - length : start, y: offset, width: length, height: size)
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
      icon.frame = CGRect(x: rtl ? width - left - side : left, y: 0, width: side, height: height)
      title.frame = CGRect(x: rtl ? left : left + side + gap, y: 0, width: label, height: height)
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
    private final class Body: NSView {
      private let sections = MacToolRawSections()
      private var note: MacRecordedActivityNote?
      private var files: (any TranscriptTableAccessorySurface)?
      private var placing = false
      var changed: (() -> Void)?
      override var isFlipped: Bool { true }

      override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(sections)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(
        _ row: Row, activity: Activity, style: TranscriptTableTextStyle, values: NativeViewContext
      ) {
        let compact = activity.kind == .compaction
        wantsLayer = compact
        if compact {
          layer?.cornerRadius = Theme.Radius.medium
          layer?.cornerCurve = .continuous
          layer?.backgroundColor = ThemeColor.surface.resolve(in: values).cgColor
          layer?.borderColor = ThemeColor.border.resolve(in: values).cgColor
          layer?.borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
        }
        if activity.kind == .browser || activity.kind == .clientTask {
          if note == nil {
            let message = MacRecordedActivityNote()
            addSubview(message, positioned: .below, relativeTo: sections)
            note = message
          }
        } else {
          note?.removeFromSuperview()
          note = nil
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
              locale: values.locale),
            font: .caption1, width: available, values: values)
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

  // MARK: - MacWorkedReasoning

  /// A thought in a Worked fold keeps its button while its selectable Markdown opens and resizes.
  final class MacWorkedReasoning: NSView {
    private let style: TranscriptTableTextStyle
    private var state: TranscriptReasoningState
    let toggle = TranscriptMessageActionButton()
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let chevron = NSImageView()
    private var live: LoopingLayerHost?
    private let liveProse: TranscriptSecondaryProse
    private var prose: MacWorkedProse?
    private var detail: TranscriptTablePieceView<TranscriptReasoningDetail>?
    private(set) var height: CGFloat = 0
    private var width: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      liveProse = TranscriptSecondaryProse(style: style)
      state = TranscriptReasoningState(disclosures: disclosures)
      super.init(frame: .zero)
      setAccessibilityRole(.group)
      toggle.title = ""
      toggle.isBordered = false
      toggle.target = self
      toggle.action = #selector(disclose)
      chevron.image = TranscriptTableFoldButton.chevronImage
      chevron.wantsLayer = true
      icon.image = NSImage(systemSymbolName: "brain", accessibilityDescription: nil)
      for image in [icon, chevron] {
        image.imageScaling = .scaleProportionallyDown
        image.contentTintColor = .secondaryLabelColor
      }
      for view in [icon, title, chevron] as [NSView] {
        addSubview(view)
        view.setAccessibilityElement(false)
      }
      title.textColor = .secondaryLabelColor
      title.lineBreakMode = .byTruncatingTail
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: Row, width: CGFloat) {
      state.show(row)
      self.width = width
      render()
    }

    @objc private func disclose() {
      guard toggle.isEnabled else { return }
      state.toggle()
      resized()
    }

    private func resized() {
      let previous = height
      render()
      if previous != height { changed?() }
    }

    private func render() {
      guard let row = state.row, let activity = row.activity, let values = style.environment.values
      else { return }
      let source = ReasoningText.text(activity)
      let enabled = source != nil || row.isStreaming
      let open = enabled && state.isExpanded
      configureHeader(row, activity: activity, values: values, enabled: enabled, open: open)
      let header = layoutHeader(streaming: row.isStreaming, enabled: enabled)
      height =
        header + detailHeight(open: open, source: source, streaming: row.isStreaming, top: header)
    }

    private func configureHeader(
      _ row: Row, activity: Activity, values: NativeViewContext, enabled: Bool, open: Bool
    ) {
      let preview = ReasoningText.preview(activity, isStreaming: row.isStreaming)
      let heading =
        preview ?? ReasoningRowView.title(isStreaming: row.isStreaming, duration: state.duration)
      let font = Theme.Typography.label
      let label = NSMutableAttributedString()
      if preview != nil {
        label.append(
          NSAttributedString(
            string: "Thinking: ",
            attributes: [
              .font: NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
            ]))
      }
      label.append(NSAttributedString(string: heading, attributes: [.font: font]))
      if title.attributedStringValue != label { title.attributedStringValue = label }
      title.maximumNumberOfLines = preview == nil ? 2 : 1
      toggle.isEnabled = enabled && values.isEnabled
      toggle.hoverColor = style.palette?.hover
      toggle.setAccessibilityRole(enabled ? .button : .staticText)
      toggle.setAccessibilityLabel(label.string)
      toggle.setAccessibilityValue(enabled ? (open ? "Expanded" : "Collapsed") : nil)
      toggle.setAccessibilityHelp(enabled ? String(localized: "Shows details") : nil)
      toggle.setAccessibilityIdentifier(enabled ? "reasoning-toggle-\(row.id)" : "")
      setAccessibilityIdentifier("reasoning-\(row.id)")
      configureLive(row.isStreaming, values: values)
      chevron.isHidden = !enabled
      chevron.frameCenterRotation = open ? -90 : 0
    }

    private func layoutHeader(streaming: Bool, enabled: Bool) -> CGFloat {
      let inset = Theme.Spacing.small
      let chevronWidth = enabled ? ceil(NSFont.preferredFont(forTextStyle: .caption1).pointSize) : 0
      let textX = inset * 2 + Theme.Control.icon
      let available = max(
        0,
        width - textX - 2 * inset - (enabled ? chevronWidth + inset : 0)
          - (streaming ? LiveIndicator.size.width + inset : 0))
      let labelHeight = ceil(
        title.cell?.cellSize(
          forBounds: CGRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)
        ).height ?? 0)
      let header = 2 * inset + max(labelHeight, Theme.Control.icon)
      title.frame = CGRect(x: textX, y: inset, width: available, height: labelHeight)
      icon.frame = CGRect(x: inset, y: inset, width: Theme.Control.icon, height: Theme.Control.icon)
      chevron.frame = CGRect(
        x: width - inset - chevronWidth, y: inset, width: chevronWidth, height: Theme.Control.icon)
      live?.frame = CGRect(
        x: chevron.frame.minX - inset - LiveIndicator.size.width,
        y: inset + (Theme.Control.icon - LiveIndicator.size.height) / 2,
        width: LiveIndicator.size.width, height: LiveIndicator.size.height)
      toggle.frame = CGRect(x: 0, y: 0, width: width, height: header)
      return header
    }

    private func configureLive(_ streaming: Bool, values: NativeViewContext) {
      guard streaming else {
        live?.removeFromSuperview()
        live = nil
        return
      }
      let indicator = live ?? LoopingLayerHost()
      if live == nil {
        live = indicator
        indicator.setAccessibilityElement(false)
        addSubview(indicator, positioned: .below, relativeTo: toggle)
      }
      indicator.configure(
        shape: LiveIndicator.shape, motion: LiveIndicator.motion,
        colors: LoopingColors(.secondary, for: LiveIndicator.shape, in: values),
        isAnimating: !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive)
    }

    private func detailHeight(open: Bool, source: String?, streaming: Bool, top: CGFloat) -> CGFloat
    {
      guard open else {
        liveProse.close()
        removeHostedDetail()
        prose?.removeFromSuperview()
        prose = nil
        return 0
      }
      let detailWidth = max(0, width - Theme.Spacing.section - Theme.Spacing.small)
      let live = streaming && detailWidth >= MessageTextContentView.minimumWidth
      if let height = liveProse.show(
        live ? source : nil, streaming: true, in: self,
        at: CGPoint(x: Theme.Spacing.section, y: top),
        width: detailWidth)
      {
        removeHostedDetail()
        prose?.removeFromSuperview()
        prose = nil
        return height + Theme.Spacing.small
      }
      if !streaming, let source, let palette = style.palette, style.isEnabled,
        style.environment.values?.markdownOutputRendering == .rich,
        detailWidth >= MessageTextContentView.minimumWidth
      {
        if prose?.source != source || prose?.style != palette.style {
          prose?.removeFromSuperview()
          prose = MacWorkedProse(source, palette: palette, environment: style.environment)
          if let prose { addSubview(prose) }
        }
        if let prose {
          removeHostedDetail()
          return prose.place(width: detailWidth, top: top) + Theme.Spacing.small
        }
      }
      prose?.removeFromSuperview()
      prose = nil
      return hostedHeight(source: source ?? "", streaming: streaming, width: detailWidth, top: top)
    }

    private func removeHostedDetail() {
      detail?.sizeChanged = nil
      detail?.removeFromSuperview()
      detail = nil
    }

    private func hostedHeight(source: String, streaming: Bool, width: CGFloat, top: CGFloat)
      -> CGFloat
    {
      let content = TranscriptReasoningDetail(
        source: source, streaming: streaming, environment: style.environment, width: width)
      let host = detail ?? TranscriptTablePieceView(rootView: content)
      if detail == nil {
        detail = host
        host.sizeChanged = { [weak self] in self?.resized() }
        addSubview(host)
      } else if host.rootView.width != content.width
        || host.rootView.source != source
        || host.rootView.streaming != streaming
      {
        host.present(content)
      }
      let height = host.idealHeight
      host.frame = CGRect(x: Theme.Spacing.section, y: top, width: content.width, height: height)
      return height + Theme.Spacing.small
    }

  }

  // MARK: - MacWorkedProse

  /// A thinking paragraph has the same selectable field, line height and link handling as the chat.
  final class MacWorkedProse: NSView, MacMarkdownLinkOwner {
    let source: String
    let style: MessageTextStyle
    let openURL: ((URL) -> Void)?
    private var paragraphs: [(field: MacMarkdownLinkField, gap: CGFloat)] = []
    private var lastWidth: CGFloat?
    private var height: CGFloat = 0
    override var isFlipped: Bool { true }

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
          attributedString: builder.inline(
            text, size: ramp.body, color: palette.secondary))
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

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func place(width: CGFloat, top: CGFloat) -> CGFloat {
      if lastWidth != width {
        lastWidth = width
        height = 0
        for (field, gap) in paragraphs {
          height += gap
          let insets = field.alignmentRectInsets
          let fieldWidth = width + insets.left + insets.right
          let bounds = NSRect(x: 0, y: 0, width: fieldWidth, height: .greatestFiniteMagnitude)
          let row = field.cell?.cellSize(forBounds: bounds).height ?? 0
          field.frame = NSRect(x: -insets.left, y: height, width: fieldWidth, height: row)
          height += row
        }
        // Match the streaming text view by rounding once across all paragraphs.
        height = ceil(height)
      }
      frame = CGRect(x: Theme.Spacing.section, y: top, width: width, height: height)
      return height
    }
  }

  // MARK: - MacMessageAnnotation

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
