#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform

  /// The selectable elapsed line below the current CLI turn.
  final class TranscriptCLIWorkingCell: NSView, TranscriptTableCell {
    private let style: TranscriptTableCLIStyle
    private let caption = NSTextView()
    private let indicator = LoopingLayerHost()
    private var working: TranscriptTableFooter.Working?
    private var timer: Timer?
    private var observing = false
    private(set) var shown: TranscriptTableShown?
    private(set) var idealHeight: CGFloat = 0
    var kind: TranscriptTableCellKind? { .cliText(.footer) }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableCLIStyle) {
      self.style = style
      super.init(frame: .zero)
      caption.drawsBackground = false
      caption.isEditable = false
      caption.isSelectable = true
      caption.isVerticallyResizable = false
      caption.textContainerInset = .zero
      unsafe caption.textContainer?.lineFragmentPadding = 0
      unsafe caption.textContainer?.widthTracksTextView = false
      caption.setAccessibilityIdentifier(WorkingIndicator.identifier)
      indicator.setAccessibilityElement(false)
      addSubview(caption)
      addSubview(indicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .footer(let footer) = row.content, let working = footer.standaloneCLIWorking
      else { return }
      shown = .init(id: row.id, version: version, width: width)
      self.working = working
      refresh()
      updateClock()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window != nil { refresh() }
      updateClock()
    }

    private func updateClock() {
      guard unsafe window != nil, working?.startedAt != nil else {
        timer?.invalidate()
        timer = nil
        return
      }
      guard timer == nil else { return }
      let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshReportingHeight() }
      }
      clock.tolerance = 0.1
      RunLoop.main.add(clock, forMode: .common)
      timer = clock
    }

    private func refreshReportingHeight() {
      let previous = idealHeight
      refresh()
      if idealHeight != previous { idealSizeChanged?(self) }
    }

    private func refresh() {
      guard let working, let shown, let text = style.text else { return }
      let values: NativeViewContext?
      if unsafe window != nil, !observing {
        observing = true
        values = withObservationTracking {
          style.environment.values
        } onChange: { [weak self] in
          Task { @MainActor in
            guard let self else { return }
            self.observing = false
            if unsafe self.window != nil { self.refreshReportingHeight() }
          }
        }
      } else {
        values = style.environment.values
      }
      guard let values else { return }
      let line = CLIWorkingLine.line(
        isBlocked: false, startedAt: working.startedAt, now: Date(),
        layout: values.composerLayoutStyle, palette: text.palette)
      let shape = LoopingShape.glyph(CLIBullet.glyph, size: text.points)
      indicator.configure(
        shape: shape, motion: .fade(low: 0.25, duration: 0.6),
        colors: LoopingColors(.system(text.palette.marker.color), for: shape, in: values),
        isAnimating: !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive)
      configureCaption(line, style: text, column: style.column(width: shown.width))
    }

    private func configureCaption(
      _ line: CLILineText, style text: CLITextStyle, column: TranscriptTableCLIColumn
    ) {
      let metrics = text.metrics
      let value = NSMutableAttributedString(
        attributedString: CLITextBuilder(style: text).text(line))
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = metrics.textKitSpacing
      value.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))
      if let storage = unsafe caption.textStorage, !storage.isEqual(to: value) {
        let selection = caption.selectedRange()
        storage.setAttributedString(value)
        let start = min(selection.location, value.length)
        caption.setSelectedRange(
          NSRange(location: start, length: min(selection.length, value.length - start)))
      }
      guard let container = unsafe caption.textContainer, let layout = unsafe caption.layoutManager
      else { return }
      container.containerSize = CGSize(
        width: max(1, column.width), height: .greatestFiniteMagnitude)
      layout.ensureLayout(for: container)
      let lines = max(1, lineCount(in: layout))
      let height = metrics.ceiled(metrics.lineHeight + CGFloat(lines - 1) * metrics.pitch)
      caption.frame = CGRect(x: column.leading, y: 0, width: column.width, height: height)
      indicator.frame = CGRect(
        x: column.leading - metrics.character * CGFloat(CLIMetrics.markerColumns), y: 0,
        width: metrics.character, height: metrics.lineHeight)
      idealHeight = height + TranscriptTableFooterView.bottomPadding(isCLI: true, hasContent: true)
    }

    private func lineCount(in layout: NSLayoutManager) -> Int {
      var count = 0
      let range = NSRange(location: 0, length: layout.numberOfGlyphs)
      unsafe layout.enumerateLineFragments(forGlyphRange: range) { _, _, _, _, _ in count += 1 }
      return count
    }

    func settle() {}
  }
#endif
