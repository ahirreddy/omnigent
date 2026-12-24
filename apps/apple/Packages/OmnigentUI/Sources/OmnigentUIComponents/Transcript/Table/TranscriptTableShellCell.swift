#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// A standalone tool call in live or historical chat. The expanded body is retained across disclosure changes.
  final class TranscriptTableShellCell: NSView, TranscriptTableFlashCell {
    let header = TranscriptTableShellHeader()
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    private(set) var idealHeight: CGFloat = 0
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect {
      let content = CGRect(
        x: header.frame.minX, y: 0, width: header.frame.width,
        height: max(0, idealHeight - Theme.Spacing.row))
      return content.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
    let style: TranscriptTableTextStyle
    private let folds: TranscriptTableFolds
    private let grouped: Bool
    private var entry: ToolEntry?
    private var presentation: TranscriptShellPresentation?
    private var diff: (summary: DiffSummary, isInput: Bool)?
    private var styleSerial = -1
    private var nativeDetails: MacToolDetails?
    private var ticking: Task<Void, Never>?

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds, grouped: Bool = false) {
      self.style = style
      self.grouped = grouped
      self.folds = folds
      super.init(frame: .zero)
      setAccessibilityRole(.group)
      header.toggle.target = self
      header.toggle.action = #selector(toggleDetails)
      addSubview(header)
      let menu = NSMenu()
      menu.autoenablesItems = false
      for (label, action) in [
        ("Copy Input", #selector(copyInput)), ("Copy Output", #selector(copyOutput)),
      ] {
        menu.addItem(withTitle: label, action: action, keyEquivalent: "").target = self
      }
      self.menu = menu
      header.toggle.menu = menu
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let entry = row.toolExecution else { return }
      show(entry, as: .init(id: row.id, version: version, width: width))
    }

    func show(_ entry: ToolEntry, as next: TranscriptTableShown) {
      let expanded = folds.isExpanded(entry.disclosureKey, isLive: false)
      guard shown != next || styleSerial != style.serial || expanded != header.expanded else {
        return
      }
      if shown?.id != next.id
        || (shown?.version != next.version && (!grouped || self.entry != entry))
      {
        diff = entry.cardDiff
        presentation = TranscriptShellPresentation(entry, diff: diff?.summary)
      }
      guard let presentation else { return }
      if self.entry?.id != entry.id {
        nativeDetails?.removeFromSuperview()
        nativeDetails = nil
      }
      self.entry = entry
      shown = next
      kind = .native(.tools)
      styleSerial = style.serial
      setAccessibilityIdentifier("tool-\(entry.id)")
      menu?.items.first?.isEnabled = entry.call != nil
      menu?.items.last?.isEnabled = entry.result != nil
      header.fileIdentifier = "tool-file-\(entry.id)"
      header.show(
        presentation, style: style, expanded: expanded, identifier: "tool-toggle-\(entry.id)",
        tooltip: entry.primary?.activity?.title)
      updateTime()
      updateDetails()
      if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
      updateClock()
    }

    func settle() {}

    @objc private func toggleDetails() {
      guard let entry else { return }
      folds.setExpanded(!header.expanded, for: entry.disclosureKey)
      header.expanded.toggle()
      updateDetails()
      idealSizeChanged?(self)
    }

    @objc private func copyInput() {
      guard let input = entry?.inputToCopy else { return }
      Pasteboard.copy(input)
    }

    @objc private func copyOutput() {
      guard let output = entry?.outputToCopy else { return }
      Pasteboard.copy(output)
    }

    private func updateDetails() {
      guard let entry, let shown else { return }
      if header.expanded {
        let view = nativeDetails ?? MacToolDetails(style: style, disclosures: folds.disclosures)
        if nativeDetails == nil {
          nativeDetails = view
          view.sizeChanged = { [weak self] in self?.resizeDetails() }
        }
        if unsafe view.superview == nil { addSubview(view) }
        view.show(
          entry, diff: diff,
          width: style.toolCardMetrics(width: shown.width, grouped: grouped).columnWidth,
          styleSerial: style.serial)
      } else {
        nativeDetails?.removeFromSuperview()
      }
      placeContent()
    }

    private func resizeDetails() {
      let previous = idealHeight
      placeContent()
      if abs(idealHeight - previous) >= 0.5 { idealSizeChanged?(self) }
    }

    private func placeContent() {
      guard let shown else { return }
      let metrics = style.toolCardMetrics(width: shown.width, grouped: grouped)
      header.frame = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth,
        height: header.idealHeight + (grouped ? Theme.Spacing.tiny : 0))
      var bottom = header.frame.maxY
      if header.expanded, let nativeDetails {
        nativeDetails.frame = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth,
          height: nativeDetails.idealHeight)
        bottom = nativeDetails.frame.maxY
      }
      idealHeight = ceil(bottom + (grouped ? 0 : Theme.Spacing.row))
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil, !header.expanded { nativeDetails = nil }
      updateClock()
    }

    private func updateTime() {
      guard let entry else { return }
      header.setDuration(entry.executionTime(at: Date()))
    }

    private func updateClock() {
      let attached = unsafe window != nil
      guard attached, let entry, entry.isRunning, entry.call?.createdAt != nil else {
        ticking?.cancel()
        ticking = nil
        return
      }
      guard ticking == nil else { return }
      updateTime()
      ticking = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          guard let self else { return }
          updateTime()
        }
      }
    }
  }

  // MARK: - TranscriptTableShellHeader

  /// The timed tool disclosure and its independently actionable file operand.
  final class TranscriptTableShellHeader: NSView {
    private var operand: TranscriptToolFileButton?
    var fileIdentifier: String? {
      didSet { operand?.setAccessibilityIdentifier(fileIdentifier) }
    }
    var fileButton: TranscriptToolFileButton {
      if let operand { return operand }
      let button = TranscriptToolFileButton(frame: .zero)
      button.setAccessibilityIdentifier(fileIdentifier)
      button.menu = toggle.menu
      addSubview(button)
      operand = button
      return button
    }
    private var rtl = false
    let toggle = TranscriptMessageActionButton()
    let command = TranscriptToolHeaderLabel(textCell: "")
    let elapsed = TranscriptToolHeaderLabel(textCell: "")
    private let icon = TranscriptToolHeaderSymbol(imageCell: nil)
    private let status = TranscriptToolHeaderSymbol(imageCell: nil)
    private let chevron = TranscriptToolHeaderSymbol(imageCell: nil)
    private var suffix: TranscriptToolHeaderLabel?
    private var added: TranscriptToolHeaderLabel?
    private var removed: TranscriptToolHeaderLabel?
    private var subtitle: TranscriptToolHeaderLabel?
    private var subtitleText = ""
    private var subtitleFont: NSFont = .systemFont(ofSize: 12)
    private var stateLabel = ""

    var expanded = false {
      didSet {
        subtitle = field(expanded ? subtitleText : "", reusing: subtitle, font: subtitleFont)
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        chevron.show(
          expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
          tint: .tertiaryLabelColor)
        needsDisplay = true
        needsLayout = true
      }
    }

    init() {
      super.init(frame: .zero)
      for field in [command, elapsed] {
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
      }
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      elapsed.font = .monospacedDigitSystemFont(ofSize: caption, weight: .regular)
      toggle.title = ""
      toggle.isBordered = false
      addSubview(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    private func field(_ text: String, reusing existing: TranscriptToolHeaderLabel?, font: NSFont)
      -> TranscriptToolHeaderLabel?
    {
      guard !text.isEmpty else {
        existing?.stringValue = ""
        existing?.isHidden = true
        return existing
      }
      let field = existing ?? TranscriptToolHeaderLabel(textCell: "")
      if existing == nil {
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.textColor = .secondaryLabelColor
      }
      field.isHidden = false
      field.stringValue = text
      field.font = font
      return field
    }

    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptTableTextStyle,
      expanded: Bool, identifier: String, tooltip: String?
    ) {
      let title = presentation.title
      let code = style.style?.code ?? MessageCodeFont()
      let codeFont = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
      command.font =
        title.body.hasPrefix("$ ")
        ? codeFont
        : .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
      subtitleFont = codeFont
      subtitleText = presentation.subtitle
      let caption = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      let digits = NSFont.monospacedDigitSystemFont(ofSize: caption, weight: .medium)
      suffix = field(
        title.lineCountLabel ?? "", reusing: suffix, font: .systemFont(ofSize: caption))
      added = field(presentation.added, reusing: added, font: digits)
      removed = field(
        presentation.failureCount ?? presentation.removed, reusing: removed, font: digits)
      let values = style.environment.values ?? NativeViewContext()
      showStatus(presentation, values: values)
      rtl = values.layoutDirection == .rightToLeft
      self.expanded = expanded
      toggle.hoverColor = style.palette?.hover
      toggle.toolTip = tooltip
      toggle.setAccessibilityIdentifier(identifier)
      let display: (ToolFileAction?) -> Void = { [weak self] file in
        guard let self else { return }
        command.stringValue = file?.verb ?? title.body
        toggle.setAccessibilityLabel(file.map { "\($0.verb) \($0.path)" } ?? title.label)
        needsLayout = true
        needsDisplay = true
      }
      if operand != nil || (title.file != nil && values.workspaceFileLinks != nil) {
        fileButton.show(
          title, links: values.workspaceFileLinks, font: command.font ?? .systemFont(ofSize: 12),
          changed: display)
      } else {
        display(nil)
      }
    }

    private func showStatus(_ presentation: TranscriptShellPresentation, values: NativeViewContext)
    {
      func color(_ color: ThemeColor) -> NSColor {
        color.resolve(in: values)
      }
      let state = presentation.status
      stateLabel = presentation.failureCount == nil ? String(localized: state.label) : ""
      icon.show(
        presentation.symbol, tint: state == .failed ? color(Theme.failure) : .secondaryLabelColor)
      status.isHidden = presentation.failureCount != nil
      status.show(
        state.symbol,
        tint: state == .failed
          ? color(Theme.failure)
          : (state == .completed ? .tertiaryLabelColor : .secondaryLabelColor))
      added?.textColor = color(.diffAdded)
      removed?.textColor = color(presentation.failureCount == nil ? .diffRemoved : Theme.failure)
    }

    func setDuration(_ duration: String?) {
      let text = duration ?? ""
      if elapsed.stringValue != text {
        elapsed.stringValue = text
        needsLayout = true
        needsDisplay = true
      }
      toggle.setAccessibilityHelp(
        (["Shows details", stateLabel, text, added?.stringValue ?? "", removed?.stringValue ?? ""])
          .filter {
            !$0.isEmpty
          }.joined(separator: ", "))
    }

    private var lineHeight: CGFloat {
      ceil(
        max(
          command.cellSize.height, elapsed.cellSize.height,
          Theme.Control.icon))
    }

    private var showsSubtitle: Bool { expanded && !subtitleText.isEmpty }

    var idealHeight: CGFloat {
      lineHeight + 2 * Theme.Spacing.small
        + (showsSubtitle
          ? Theme.Spacing.tiny + ceil(subtitle?.cellSize.height ?? 0) : 0)
    }

    override func layout() {
      super.layout()
      toggle.frame = bounds
      let gap = Theme.Spacing.small
      let top = gap
      let height = lineHeight
      let iconWidth = Theme.Control.icon
      let leading = iconWidth + 2 * gap
      icon.frame = CGRect(x: gap, y: top, width: iconWidth, height: height)
      var right = max(leading, bounds.width - gap)
      func trailing(width: CGFloat) -> CGRect {
        let fitted = min(width, max(0, right - leading))
        let frame = CGRect(x: right - fitted, y: top, width: fitted, height: height)
        right -= fitted + gap
        return frame
      }
      chevron.frame = trailing(width: 10)
      if !status.isHidden { status.frame = trailing(width: 14) }
      elapsed.isHidden = elapsed.stringValue.isEmpty
      for label in [removed, added, elapsed].compactMap({ $0 }) where !label.isHidden {
        label.frame = trailing(width: ceil(label.cellSize.width))
      }
      let available = max(0, right - leading)
      let suffixWidth =
        suffix.flatMap { $0.isHidden ? nil : min(available, ceil($0.cellSize.width)) }
        ?? 0
      let commandWidth = min(
        max(0, available - suffixWidth - (suffixWidth == 0 ? 0 : gap)),
        ceil(command.cellSize.width))
      command.frame = CGRect(x: leading, y: top, width: commandWidth, height: height)
      suffix?.frame = CGRect(
        x: command.frame.maxX + gap, y: top, width: suffixWidth, height: height)
      if let fileButton = operand, !fileButton.isHidden {
        let start = command.frame.maxX + gap
        let fileWidth = min(max(0, right - start), ceil(fileButton.intrinsicContentSize.width))
        fileButton.frame = CGRect(x: start, y: top, width: fileWidth, height: height)
      }
      if showsSubtitle, let subtitle {
        subtitle.frame = CGRect(
          x: leading, y: top + height + Theme.Spacing.tiny, width: available,
          height: ceil(subtitle.cellSize.height))
      }
      if rtl { mirrorFrames() }
      needsDisplay = true
    }

    private func mirrorFrames() {
      for field in labels where !field.isHidden {
        field.frame.origin.x = bounds.width - field.frame.maxX
      }
      for item in [icon, status, chevron] { item.frame.origin.x = bounds.width - item.frame.maxX }
      if let operand, !operand.isHidden {
        operand.frame.origin.x = bounds.width - operand.frame.maxX
      }
    }

    private var labels: [TranscriptToolHeaderLabel] {
      [command, elapsed, suffix, added, removed, subtitle].compactMap { $0 }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      for field in labels where !field.isHidden && dirtyRect.intersects(field.frame) {
        field.paint(in: self)
      }
      for item in [icon, status, chevron] where !item.isHidden && dirtyRect.intersects(item.frame) {
        item.draw(withFrame: item.frame, in: self)
      }
    }
  }

  // MARK: - TranscriptTableSessionOrigin

  /// The sender link and independent disclosure in an incoming session message.
  final class TranscriptTableSessionOrigin: NSView, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    let sender: MacPressButton = TranscriptLinkButton()
    let disclosure: MacPressButton = TranscriptLinkButton()
    private var geometry: Geometry?
    private var rowID: String?
    override var isFlipped: Bool { true }
    private let style: TranscriptTableTextStyle
    private var offeredWidth: CGFloat = 0
    private var displayed: Content?
    private var displayedWidth: CGFloat = -1
    private var displayedStyle = -1
    private var watchingID: String?
    private var observation = 0
    private static let font = TranscriptTableCaptionLabel.font
    private static let tint = NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])
    private static let rightImage = TranscriptTableFoldButton.chevronImage?.withSymbolConfiguration(
      tint)
    private static let originImage = NSImage(
      systemSymbolName: "arrow.turn.down.right", accessibilityDescription: nil
    )?.withSymbolConfiguration(
      .init(pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .regular))?
      .withSymbolConfiguration(tint)
    private static let upImage = NSImage(
      systemSymbolName: "chevron.up", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))?
      .withSymbolConfiguration(tint)

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      for button in [sender, disclosure] {
        button.isBordered = false
        button.title = ""
        button.target = self
        button.setAccessibilityElement(true)
        button.cell?.setAccessibilityElement(false)
        addSubview(button)
      }
      sender.alignment = .left
      sender.cell?.lineBreakMode = .byTruncatingTail
      sender.action = #selector(open)
      disclosure.action = #selector(toggle)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private struct Content: Equatable {
      let id: String
      let detail: String?
      let name: String?
      let title: String
      let canOpen: Bool
      let enabled: Bool
      let locale: Locale

      init?(_ accessory: TranscriptTableAccessory?, environment: TranscriptTableEnvironment) {
        switch accessory {
        case .origin(let sessionID): (id, detail) = (sessionID, nil)
        case .collapsedOrigin(let sessionID, let preview): (id, detail) = (sessionID, preview)
        default: return nil
        }
        let values = environment.values
        let actions = values?.conversationActions
        name = SessionOrigin.name(actions?.sessionTitle?(id))
        locale = values?.locale ?? .current
        title = name.map { "@\($0)" } ?? String(localized: "another session", locale: locale)
        enabled = values?.isEnabled ?? true
        canOpen = name != nil && actions?.openSession != nil
      }
    }

    /// The same caption geometry serves mounted rows and the history height cache.
    private struct Geometry {
      let icon, from, sender, preview, arrow, disclosure: CGRect
      let size: CGSize

      init(_ content: Content, width: CGFloat) {
        let font = TranscriptTableSessionOrigin.font
        func textWidth(_ text: String) -> CGFloat {
          ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
        }
        let tiny = Theme.Spacing.tiny
        let middle = content.detail == nil ? Theme.Spacing.medium : Theme.Spacing.small
        let image = content.detail == nil ? upImage : TranscriptTableFoldButton.chevronImage
        let height = TranscriptTableCaptionLabel.textHeight
        let iconWidth = originImage?.size.width ?? 0
        let arrowWidth = image?.size.width ?? 0
        let nameWidth = textWidth(content.title)
        let detailWidth = textWidth(content.detail ?? "")
        let previewGap = content.detail != nil ? tiny : 0
        let prefixWidth = iconWidth + 2 * tiny + textWidth("From")
        let available = max(0, width - prefixWidth - middle - previewGap - arrowWidth)
        // In a narrow split, give each action a line before its caption disappears.
        let stacked =
          width < prefixWidth + middle + arrowWidth + previewGap
          + min(nameWidth, 3 * font.pointSize) + min(detailWidth, 4 * font.pointSize)
        let name =
          stacked
          ? min(nameWidth, max(0, width - prefixWidth))
          : min(nameWidth, max(available / 2, available - detailWidth))
        let start = stacked ? 0 : prefixWidth + name + middle
        let detail = min(detailWidth, max(0, width - start - previewGap - arrowWidth))
        let limit = max(0, width)
        func rect(_ leading: CGFloat, _ length: CGFloat, top: CGFloat = 0) -> CGRect {
          CGRect(
            x: min(leading, limit), y: top, width: max(0, min(length, limit - leading)),
            height: height)
        }
        icon = rect(0, iconWidth)
        from = rect(iconWidth + tiny, prefixWidth - iconWidth - 2 * tiny)
        sender = rect(prefixWidth, name)
        let top = stacked ? height + tiny : 0
        preview = rect(start, detail, top: top)
        arrow = rect(start + detail + previewGap, arrowWidth, top: top)
        disclosure = rect(start, detail + previewGap + arrowWidth, top: top)
        size = CGSize(width: max(sender.maxX, arrow.maxX), height: top + height)
      }
    }

    static func measure(
      _ accessory: TranscriptTableAccessory, width: CGFloat, environment: TranscriptTableEnvironment
    ) -> CGSize {
      guard let content = Content(accessory, environment: environment) else { return .zero }
      return Geometry(content, width: width).size
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      if self.rowID != rowID || self.accessory != accessory {
        sender.cancelPress()
        disclosure.cancelPress()
      }
      self.rowID = rowID
      self.accessory = accessory
      offeredWidth = width
      refresh()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      watchingID = nil
      observation += 1
      if unsafe window != nil { refresh() }
    }

    private func refresh() {
      let id: String
      switch accessory {
      case .origin(let sessionID), .collapsedOrigin(let sessionID, _): id = sessionID
      default: return
      }
      let content: Content?
      if unsafe window != nil && watchingID != id {
        watchingID = id
        observation += 1
        let token = observation
        content = withObservationTracking {
          Content(accessory, environment: style.environment)
        } onChange: { [weak self] in
          MainRunLoop.perform {
            MainActor.assumeIsolated {
              guard let self, self.observation == token else { return }
              self.watchingID = nil
              let previous = self.idealSize
              self.refresh()
              if previous != self.idealSize { self.sizeChanged?() }
            }
          }
        }
      } else {
        content = Content(accessory, environment: style.environment)
      }
      guard let content,
        displayed != content || displayedWidth != offeredWidth || displayedStyle != style.serial
      else { return }
      displayed = content
      displayedWidth = offeredWidth
      displayedStyle = style.serial
      render(content)
    }

    private func render(_ content: Content) {
      let values = style.environment.values ?? NativeViewContext()
      let link = Theme.link.resolve(in: values)
      sender.attributedTitle = NSAttributedString(
        string: content.title,
        attributes: [
          .font: Self.font, .foregroundColor: content.canOpen ? link : NSColor.secondaryLabelColor,
        ])
      sender.isEnabled = content.enabled && content.canOpen
      sender.setAccessibilityRole(content.canOpen ? .button : .staticText)
      sender.setAccessibilityLabel("From \(content.title)")
      sender.setAccessibilityIdentifier(content.canOpen ? "message-origin-open-\(content.id)" : nil)
      sender.toolTip = content.canOpen ? content.name.map { "Open \($0)" } : nil
      let collapsed = content.detail != nil
      disclosure.isEnabled = content.enabled
      disclosure.setAccessibilityLabel(
        collapsed
          ? String(localized: "Show message", locale: content.locale)
          : String(localized: "Collapse message", locale: content.locale))
      disclosure.setAccessibilityValue(content.detail)
      disclosure.setAccessibilityIdentifier(
        collapsed ? "expand-session-message" : "collapse-session-message")
      setAccessibilityIdentifier(collapsed ? "collapsed-session-message" : "message-origin")
      let geometry = Geometry(content, width: offeredWidth)
      self.geometry = geometry
      sender.frame = geometry.sender
      disclosure.frame = geometry.disclosure
      idealSize = geometry.size
      needsDisplay = true
    }

    private static let captionAttributes: [NSAttributedString.Key: Any] = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      return [
        .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
      ]
    }()

    override func draw(_ dirtyRect: NSRect) {
      guard let geometry, let displayed else { return }
      func drawSymbol(_ image: NSImage?, in frame: CGRect) {
        guard let image, frame.width > 0 else { return }
        let rect = CGRect(
          x: frame.minX, y: frame.midY - image.size.height / 2, width: frame.width,
          height: image.size.height)
        image.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
          hints: nil)
      }
      drawSymbol(Self.originImage, in: geometry.icon)
      "From".draw(in: geometry.from, withAttributes: Self.captionAttributes)
      displayed.detail?.draw(in: geometry.preview, withAttributes: Self.captionAttributes)
      drawSymbol(
        displayed.detail == nil ? Self.upImage : Self.rightImage,
        in: geometry.arrow)
    }

    @objc private func open() {
      guard let id = displayed?.id, let values = style.environment.values, values.isEnabled,
        values.conversationActions.sessionTitle?(id) != nil
      else { return }
      values.conversationActions.openSession?(id)
    }

    @objc private func toggle() {
      if style.environment.values?.isEnabled != false { onToggle?() }
    }
  }

  /// A focused transcript action consumes Space before the table treats it as Page Down.
  final class TranscriptLinkButton: MacPressButton {
    private func activates(_ event: NSEvent) -> Bool {
      guard event.keyCode == 49,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        unsafe window?.firstResponder === self, isEnabled
      else { return false }
      if !event.isARepeat { _ = accessibilityPerformPress() }
      return true
    }

    override func keyDown(with event: NSEvent) {
      if !activates(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      activates(event) || super.performKeyEquivalent(with: event)
    }
  }
#endif
