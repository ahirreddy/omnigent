#if os(macOS)
  import AppKit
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
#endif
