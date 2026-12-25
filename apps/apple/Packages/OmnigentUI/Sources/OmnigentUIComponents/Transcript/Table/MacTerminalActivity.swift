#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class MacTerminalActivity: TranscriptFlippedView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let disclosures: TranscriptDisclosures
    private let icon = NativeIcon(symbol: "apple.terminal", tintColor: .systemGreen)
    private let title = NativeLabel("", lines: 1)
    private let chevron = NativeIcon(tintColor: .tertiaryLabel)
    let toggle = TranscriptOverlayToggle.makeOverlayToggle()
    private var spinner: NativeSpinner?
    private var detail: Output?
    private var row: Row?
    private var expanded = false
    private var serial = -1
    private var width: CGFloat = 0
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, self.disclosures) = (style, disclosures)
      super.init(frame: .zero)
      configureAccessibility(isElement: true)
      chevron.image = TranscriptTableFoldButton.chevronImage
      chevron.wantsLayer = true
      title.configureAccessibility(isElement: false)
      for view in [icon, title, chevron] as [NSView] { addSubview(view) }
      toggle.setPrimaryAction(target: self, action: #selector(disclose))
      addSubview(toggle)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: Row, width: CGFloat) {
      guard let activity = row.activity, let values = style.environment.values else { return }
      let key = "terminal-\(row.id)"
      let open = disclosures.madeChoice(key) == true
      let refresh = self.row != row || serial != style.serial
      guard refresh || width != self.width || open != expanded else { return }
      if self.row?.id != row.id { removeOutput() }
      self.row = row
      serial = style.serial
      self.width = width
      if refresh {
        configureHeader(activity, row: row, values: values)
        updateMenu(activity, values: values)
      }
      expanded = !toggle.isHidden && open
      render(activity, values: values)
    }
    private func configureHeader(_ activity: Activity, row: Row, values: NativeViewContext) {
      let input = activity.detail("input")
      let hasOutput =
        activity.detail("stdout")?.isEmpty == false || activity.detail("stderr")?.isEmpty == false
      let font = Theme.codeFont
      if let input, !input.isEmpty {
        let command = NSMutableAttributedString(
          string: "$",
          attributes: [
            .font: NativeFont.monospaced(size: font.pointSize, weight: .bold),
            .foregroundColor: NSColor.systemGreen,
          ])
        command.append(NSAttributedString(string: " " + input, attributes: [.font: font]))
        title.attributedText = command
      } else {
        title.attributedText = NSAttributedString(
          string: hasOutput ? "Terminal output" : "Terminal (no output)",
          attributes: [.font: font, .foregroundColor: NSColor.secondaryLabel])
      }
      title.align(values.layoutDirection == .rightToLeft ? .right : .left)
      toggle.isEnabled = hasOutput && values.isEnabled
      toggle.isHidden = !hasOutput
      toggle.hoverColor = style.palette?.hover
      toggle.configureAccessibility(
        id: hasOutput ? "terminal-toggle-\(row.id)" : "",
        label: input.map { "Terminal command \($0)" } ?? "Terminal output")
      chevron.isHidden = !hasOutput
      configureAccessibility(id: "terminal-\(row.id)", role: hasOutput ? .group : .staticText)
      setAccessibilityLabelOptional(hasOutput ? nil : title.value)
      updateSpinner()
    }
    private func updateMenu(_ activity: Activity, values: NativeViewContext) {
      let entries = [("input", "Copy Command"), ("stdout", "Copy Output")].compactMap {
        key, label -> NativeMenuItem? in
        guard let text = activity.detail(key) else { return nil }
        return NativeMenuItem(
          title: label, symbol: "doc.on.doc", isEnabled: values.isEnabled
        ) { Pasteboard.copy(text) }
      }
      menu = entries.isEmpty ? nil : NativeMenu.makeNSMenu(entries)
      toggle.menu = menu
    }
    @objc private func disclose() {
      guard toggle.isEnabled, let row, let activity = row.activity,
        let values = style.environment.values
      else { return }
      expanded.toggle()
      disclosures.choice("terminal-\(row.id)").isExpanded = expanded
      render(activity, values: values)
      changed?()
    }
    private func updateSpinner() {
      guard row?.isStreaming == true else {
        spinner?.isSpinning = false
        detachView(&spinner)
        return
      }
      if spinner == nil {
        let progress = NativeSpinner(size: .small, spinning: true)
        progress.configureAccessibility(isElement: false)
        insert(progress, below: toggle)
        spinner = progress
      }
      spinner?.isSpinning = true
    }
    private func render(_ activity: Activity, values: NativeViewContext) {
      let rtl = values.layoutDirection == .rightToLeft
      toggle.configureAccessibility(value: expanded ? "Expanded" : "Collapsed")
      chevron.frameCenterRotation = expanded ? -90 : (rtl ? 180 : 0)
      height = placeHeader(rtl: rtl)
      if expanded, let palette = style.palette {
        let output = mount(&detail) { Output() }
        let inset = min(Theme.Spacing.medium, width / 4)
        let available = width - 2 * inset
        let size = output.show(
          activity, width: available, values: values, palette: palette, menu: menu)
        output.frame = CGRect(x: inset, y: height, width: available, height: size)
        height += size + Theme.Spacing.medium
      } else {
        removeOutput()
      }
      setNeedsRedraw()
    }
    private func removeOutput() { detachView(&detail) }
    private func placeHeader(rtl: Bool) -> CGFloat {
      let inset = min(Theme.Spacing.medium, width / 10)
      let gap = min(Theme.Spacing.small, width / 12)
      let side = min(Theme.Control.icon, width / 7)
      let labelHeight = ceil(title.intrinsicContentSize.height)
      let height = max(side, labelHeight, spinner?.intrinsicContentSize.height ?? 0) + 14
      func place(_ view: NSView, start: CGFloat, length: CGFloat, tall: CGFloat) {
        view.frame = CGRect.rtl(
          leading: start, top: floor((height - tall) / 2), width: length, height: tall,
          in: width, rtl: rtl)
      }
      place(icon, start: inset, length: side, tall: side)
      var trailing = width - inset
      for view in [chevron, spinner].compactMap({ $0 }) where !view.isHidden {
        let length = min(side, view.intrinsicContentSize.width)
        trailing -= length
        place(view, start: trailing, length: length, tall: view.intrinsicContentSize.height)
        trailing -= gap
      }
      let leading = inset + side + gap
      place(title, start: leading, length: max(0, trailing - leading), tall: labelHeight)
      toggle.frame = CGRect(x: 0, y: 0, width: width, height: height)
      return height
    }
    override func draw(_ dirtyRect: NSRect) {
      let radius = Theme.Radius.medium
      let path = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
      NSColor.primaryLabel.withAlphaComponent(0.04).setFill()
      path.fill()
      NSColor.separator.withAlphaComponent(0.5).setStroke()
      path.stroke()
    }

    private final class Output: TranscriptFlippedView {
      private let note = MacRecordedActivityNote()
      private var streams: [String: Stream] = [:]
      override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(note)
      }
      required init?(coder: NSCoder) { nil }
      func show(
        _ activity: Activity, width: CGFloat, values: NativeViewContext,
        palette: MessageTextPalette, menu: NSMenu?
      ) -> CGFloat {
        let font = Theme.codeFont
        var top: CGFloat = 0
        for key in ["stdout", "stderr"] {
          guard let text = activity.detail(key), !text.isEmpty else {
            streams.removeValue(forKey: key)?.removeFromSuperview()
            continue
          }
          let stream = streams[key] ?? Stream(palette: palette)
          if streams[key] == nil {
            streams[key] = stream
            insert(stream, below: note)
          }
          stream.menu = menu
          let height = stream.show(text, font: font, error: key == "stderr", width: width)
          stream.frame = CGRect(x: 0, y: top, width: width, height: height)
          top += height + Theme.Spacing.small
        }
        let noteHeight = note.show(
          String(localized: "Recorded output. Nothing runs on this device.", locale: values.locale),
          font: .caption2, width: width, values: values)
        note.frame = CGRect(x: 0, y: top, width: width, height: noteHeight)
        setAccessibleElements(["stdout", "stderr"].compactMap { streams[$0] as NSView? } + [note])
        return note.frame.maxY
      }
    }

    private final class Stream: InnerScrollView {
      private let text = MessageTextKitView(usingTextLayoutManager: true)
      private var size: MessageTextSize?
      private var font: NSFont?
      init(palette: MessageTextPalette) {
        super.init(frame: .zero)
        drawsBackground = false
        contentView.drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        verticalScrollElasticity = .none
        text.configureForMessage(palette: palette)
        if let container = text.textLayoutManager?.textContainer {
          container.lineFragmentPadding = 0
          container.widthTracksTextView = false
          container.heightTracksTextView = false
          container.size = CGSize(width: 100_000, height: MessageTextPreparedLayout.unlimitedHeight)
        }
        documentView = text
      }
      required init?(coder: NSCoder) { nil }
      func show(_ source: String, font: NSFont, error: Bool, width: CGFloat) -> CGFloat {
        guard let manager = text.textLayoutManager else { return 0 }
        if text.string != source || self.font != font {
          let selection = text.selectedRange()
          let value = NSAttributedString(
            string: source,
            attributes: [
              .font: font, .foregroundColor: error ? NSColor.systemRed : NSColor.primaryLabel,
            ])
          text.textContentStorage?.textStorage?.setAttributedString(value)
          if NSMaxRange(selection) <= value.length { text.setSelectedRange(selection) }
          self.font = font
          size = MessageTextSize.measure(manager, width: 100_000, topInset: 0)
        }
        guard let size else { return 0 }
        text.setFrameSize(CGSize(width: max(width, size.usedWidth), height: size.height))
        let legacy = scrollerStyle == .legacy && size.usedWidth > width
        return size.height
          + (legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
      }
    }
  }
#endif
