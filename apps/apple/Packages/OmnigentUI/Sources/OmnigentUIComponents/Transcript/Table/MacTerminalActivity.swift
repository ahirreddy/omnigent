#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// A read-only transcript of a recorded command. TextKit output is created only while open.
  final class MacTerminalActivity: NSView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let disclosures: TranscriptDisclosures
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    let toggle = TranscriptMessageActionButton()
    private var spinner: NSProgressIndicator?
    private var detail: Output?
    private var row: Row?
    private var expanded = false
    private var serial = -1
    private var width: CGFloat = 0
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      setAccessibilityElement(true)
      icon.image = NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: nil)
      icon.contentTintColor = .systemGreen
      chevron.image = TranscriptTableFoldButton.chevronImage
      chevron.contentTintColor = .tertiaryLabelColor
      chevron.wantsLayer = true
      title.lineBreakMode = .byTruncatingTail
      for view in [icon, title, chevron] as [NSView] {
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
            .font: NativeFont.monospacedSystemFont(ofSize: Theme.codeFont.pointSize, weight: .bold),
            .foregroundColor: NSColor.systemGreen,
          ])
        command.append(NSAttributedString(string: " " + input, attributes: [.font: font]))
        title.attributedStringValue = command
      } else {
        title.attributedStringValue = NSAttributedString(
          string: hasOutput ? "Terminal output" : "Terminal (no output)",
          attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
      }
      title.alignment = values.layoutDirection == .rightToLeft ? .right : .left
      toggle.isEnabled = hasOutput && values.isEnabled
      toggle.isHidden = !hasOutput
      toggle.hoverColor = style.palette?.hover
      toggle.setAccessibilityIdentifier(hasOutput ? "terminal-toggle-\(row.id)" : "")
      toggle.setAccessibilityLabel(input.map { "Terminal command \($0)" } ?? "Terminal output")
      chevron.isHidden = !hasOutput
      setAccessibilityIdentifier("terminal-\(row.id)")
      setAccessibilityRole(hasOutput ? .group : .staticText)
      setAccessibilityLabel(hasOutput ? nil : title.stringValue)
      updateSpinner()
    }

    private func updateMenu(_ activity: Activity, values: NativeViewContext) {
      let menu = NSMenu()
      menu.autoenablesItems = false
      for (key, label) in [("input", "Copy Command"), ("stdout", "Copy Output")] {
        guard let text = activity.detail(key) else { continue }
        let item = menu.addItem(
          withTitle: label, action: #selector(copyPart(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = text
        item.isEnabled = values.isEnabled
        item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
      }
      self.menu = menu.items.isEmpty ? nil : menu
      toggle.menu = self.menu
    }

    @objc private func copyPart(_ item: NSMenuItem) {
      if let text = item.representedObject as? String { Pasteboard.copy(text) }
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

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateSpinner()
    }

    private func updateSpinner() {
      guard row?.isStreaming == true else {
        spinner?.stopAnimation(nil)
        spinner?.removeFromSuperview()
        spinner = nil
        return
      }
      if spinner == nil {
        let progress = NSProgressIndicator()
        progress.style = .spinning
        progress.controlSize = .small
        progress.setAccessibilityElement(false)
        addSubview(progress, positioned: .below, relativeTo: toggle)
        spinner = progress
      }
      if unsafe window != nil { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
    }

    private func render(_ activity: Activity, values: NativeViewContext) {
      let rtl = values.layoutDirection == .rightToLeft
      toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      chevron.frameCenterRotation = expanded ? -90 : (rtl ? 180 : 0)
      height = placeHeader(rtl: rtl)
      if expanded, let palette = style.palette {
        let output = detail ?? Output()
        if detail == nil {
          detail = output
          addSubview(output)
        }
        let inset = min(Theme.Spacing.medium, width / 4)
        let available = width - 2 * inset
        let size = output.show(
          activity, width: available, values: values, palette: palette, menu: menu)
        output.frame = CGRect(x: inset, y: height, width: available, height: size)
        height += size + Theme.Spacing.medium
      } else {
        removeOutput()
      }
      needsDisplay = true
    }

    private func removeOutput() {
      detail?.removeFromSuperview()
      detail = nil
    }

    private func placeHeader(rtl: Bool) -> CGFloat {
      let inset = min(Theme.Spacing.medium, width / 10)
      let gap = min(Theme.Spacing.small, width / 12)
      let side = min(Theme.Control.icon, width / 7)
      let labelHeight = ceil(title.intrinsicContentSize.height)
      let height = max(side, labelHeight, spinner?.intrinsicContentSize.height ?? 0) + 14
      func place(_ view: NSView, start: CGFloat, length: CGFloat, tall: CGFloat) {
        view.frame = CGRect(
          x: rtl ? width - start - length : start, y: floor((height - tall) / 2),
          width: length, height: tall)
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
      NSColor.labelColor.withAlphaComponent(0.04).setFill()
      path.fill()
      NSColor.separatorColor.withAlphaComponent(0.5).setStroke()
      path.stroke()
    }
  }

  extension MacTerminalActivity {
    private final class Output: NSView {
      private let note = MacRecordedActivityNote()
      private var streams: [String: Stream] = [:]
      override var isFlipped: Bool { true }

      override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(note)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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
            addSubview(stream, positioned: .below, relativeTo: note)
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
        setAccessibilityChildrenInNavigationOrder(
          ["stdout", "stderr"].compactMap { streams[$0] as NSView? } + [note])
        return note.frame.maxY
      }
    }

    /// Each output scrolls horizontally while vertical navigation stays with the transcript.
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

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(_ source: String, font: NSFont, error: Bool, width: CGFloat) -> CGFloat {
        guard let manager = text.textLayoutManager else { return 0 }
        if text.string != source || self.font != font {
          let selection = text.selectedRange()
          let value = NSAttributedString(
            string: source,
            attributes: [
              .font: font, .foregroundColor: error ? NSColor.systemRed : NSColor.labelColor,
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

  // MARK: - MacSideQuestionActivity

  /// A side question stays visible as work folds around it. Its answer uses the delivery card's
  /// selectable Markdown runs, with a separate renderer for rich embeds.
  final class MacSideQuestionActivity: NSView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let symbol = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let question = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let openTab = MacPressButton(frame: .zero)
    private var answer: MacSentMessageBody?
    private var rich: TranscriptTablePieceView<RichAnswer>?
    private var row: Row?
    private var width: CGFloat = 0
    private var serial = -1
    private var observing = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      symbol.setAccessibilityElement(false)
      symbol.contentTintColor = .secondaryLabelColor
      title.textColor = .secondaryLabelColor
      title.isSelectable = false
      question.isSelectable = true
      summary.isSelectable = false
      summary.textColor = .secondaryLabelColor
      openTab.cell = MacPressButton.AccessibleCell()
      openTab.isBordered = false
      openTab.image = NSImage(
        systemSymbolName: "rectangle.portrait.and.arrow.right", accessibilityDescription: nil)
      openTab.imagePosition = .imageOnly
      openTab.contentTintColor = .controlAccentColor
      openTab.target = self
      openTab.action = #selector(open)
      for view in [symbol, title, openTab, question, summary] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private var inset: CGFloat { min(Theme.Spacing.medium, width / 5) }
    private var inner: CGFloat { width - 2 * inset }

    func show(_ row: Row, width: CGFloat) {
      guard let activity = row.activity, let values = style.environment.values else { return }
      let hidden = values.conversationActions.openSideChat == nil
      let refresh = self.row != row || serial != style.serial || openTab.isHidden != hidden
      guard refresh || width != self.width else { return }
      if self.row?.id != row.id {
        question.abortEditing()
        openTab.cancelPress()
        clearAnswer()
      }
      self.row = row
      self.width = width
      serial = style.serial
      let source = activity.detail("answer")
      if refresh {
        setAccessibilityIdentifier("sidechat-\(row.id)")
        configureHeader(row, values: values, hidden: hidden)
        let prompt = activity.detail("question")
        question.isHidden = prompt == nil
        if question.stringValue != prompt { question.stringValue = prompt ?? "" }
        question.font =
          Theme.Typography.label
        summary.isHidden = source != nil || activity.summary.isEmpty
        summary.stringValue = summary.isHidden ? "" : activity.summary
        summary.font = values.font(.callout)
        for label in [title, question, summary] {
          label.alignment = values.layoutDirection == .rightToLeft ? .right : .left
        }
      }
      if let source { showAnswer(source) } else { clearAnswer() }
      place()
      needsDisplay = true
    }

    private func configureHeader(_ row: Row, values: NativeViewContext, hidden: Bool) {
      let font =
        values.font(.caption1, weight: .semibold)
      title.font = font
      title.stringValue = String(localized: "Side question", locale: values.locale)
      symbol.image = NSImage(
        systemSymbolName: ActivityKind.sidechat.systemImage, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))
      openTab.isHidden = hidden
      openTab.isEnabled = !hidden && values.isEnabled
      openTab.toolTip = String(
        localized: "Open this side question in its own tab", locale: values.locale)
      openTab.setAccessibilityIdentifier("sidechat-open-tab-\(row.id)")
      openTab.setAccessibilityLabel(String(localized: "Open in Tab", locale: values.locale))
      openTab.setAccessibilityHelp(openTab.toolTip)
    }

    @objc private func open() {
      guard openTab.isEnabled, let row else { return }
      style.environment.values?.conversationActions.openSideChat?(row)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observeHost()
    }

    private func observeHost() {
      guard !observing, unsafe window != nil else { return }
      observing = true
      let hidden = withObservationTracking {
        style.environment.values?.conversationActions.openSideChat == nil
      } onChange: { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.observing = false
          self.observeHost()
        }
      }
      if let row, hidden != openTab.isHidden {
        let previous = height
        show(row, width: width)
        if height != previous { changed?() }
      }
    }

    private func showAnswer(_ source: String) {
      if inner >= MessageTextContentView.minimumWidth,
        let split = MacSentMessageBody.split(for: source, style: style)
      {
        if rich != nil { clearAnswer() }
        let body = answer ?? MacSentMessageBody(frame: .zero)
        if answer == nil {
          answer = body
          body.sizeChanged = { [weak self] in self?.resized() }
          addSubview(body)
        }
        body.show(source, pieces: split.pieces, style: style, width: inner)
      } else {
        if answer != nil { clearAnswer() }
        let root = RichAnswer(source: source, width: inner, environment: style.environment)
        let host = rich ?? TranscriptTablePieceView(rootView: root)
        if rich == nil {
          rich = host
          host.sizeChanged = { [weak self] in self?.resized() }
          addSubview(host)
          host.present(root)
        } else if host.rootView.source != source || host.rootView.width != inner {
          host.present(root)
        }
      }
    }

    private func clearAnswer() {
      answer?.close()
      answer?.removeFromSuperview()
      answer = nil
      rich?.sizeChanged = nil
      rich?.removeFromSuperview()
      rich = nil
    }

    private func resized() {
      let previous = height
      place()
      if height != previous { changed?() }
    }

    private func place() {
      let rtl = style.environment.values?.layoutDirection == .rightToLeft
      let gap = min(Theme.Spacing.small, inner / 8)
      let side = min(symbol.intrinsicContentSize.width, inner / 5)
      let action = openTab.isHidden ? 0 : min(Theme.Control.target, inner / 3)
      let available = inner - side - gap - action
      let labelHeight = MacToolDetailStyle.height(title, width: available)
      let header = max(labelHeight, symbol.intrinsicContentSize.height, action)
      symbol.frame = CGRect(
        x: rtl ? width - inset - side : inset, y: inset, width: side, height: header)
      title.frame = CGRect(
        x: inset + (rtl ? action : side + gap),
        y: inset + floor((header - labelHeight) / 2), width: available, height: labelHeight)
      openTab.frame = CGRect(
        x: rtl ? inset : width - inset - action, y: inset,
        width: action, height: header)
      var top = inset + header
      for label in [question, summary] where !label.isHidden {
        label.frame = CGRect(
          x: inset, y: top + Theme.Spacing.small, width: inner,
          height: MacToolDetailStyle.height(label, width: inner))
        top = label.frame.maxY
      }
      if let view: NSView = answer ?? (rich as NSView?) {
        let size = answer?.fit(width: inner) ?? rich?.idealHeight ?? 0
        view.frame = CGRect(x: inset, y: top + Theme.Spacing.small, width: inner, height: size)
        top = view.frame.maxY
      }
      height = ceil(top + inset)
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let values = style.environment.values else { return }
      let thickness = values.colorSchemeContrast == .increased ? 1.5 : 0.5
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: thickness / 2, dy: thickness / 2),
        xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
      ThemeColor.surface.resolve(in: values).setFill()
      shape.fill()
      let border = ThemeColor.border.resolve(in: values)
      border.setStroke()
      shape.lineWidth = thickness
      shape.stroke()
      border.setFill()
      let line = min(3, width)
      CGRect(
        x: values.layoutDirection == .rightToLeft ? width - line : 0,
        y: 0, width: line, height: bounds.height
      ).fill()
    }

    private struct RichAnswer: TranscriptTablePieceContent {
      let source: String
      let width: CGFloat
      let environment: TranscriptTableEnvironment

      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        return MarkdownView(source).reusing(previous, in: context)
      }
    }
  }
#endif
