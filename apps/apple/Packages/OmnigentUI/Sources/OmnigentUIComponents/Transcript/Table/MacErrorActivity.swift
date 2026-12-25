#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class MacErrorActivity: TranscriptFlippedView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let disclosures: TranscriptDisclosures
    private let wrapWatcher = TranscriptCodeWrapWatcher()
    private let icon = NativeIcon()
    private let title = NativeLabel("")
    private let message = NativeLabel("")
    private let cause = NativeLabel("", secondary: true)
    private let command = NativeLabel("")
    private let copyError = MacToolCopyButton()
    private let retry = MacPressButton(frame: .zero)
    private let fork = MacPressButton(frame: .zero)
    private let copyCommand = MacToolCopyButton(showsLabel: true)
    private let signIn = MacPressButton(frame: .zero)
    private let copyCode = MacToolCopyButton(showsLabel: true)
    private let note = NativeLabel("", secondary: true)
    private let toggle = MacPressButton(frame: .zero)
    private var details: MacToolRawSections?
    private var fetching: Task<Void, Never>?
    private var code: String?
    private var feedback: String?
    private var row: Row?
    private var width: CGFloat = 0
    private var observingActions = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, self.disclosures) = (style, disclosures)
      super.init(frame: .zero)
      configureAccessibility(role: .group, isElement: true)
      for button in [retry, fork, signIn, toggle] {
        button.cell = MacPressButton.AccessibleCell()
        (button.bezelStyle, button.imagePosition) = (.rounded, .imageLeading)
        button.setPrimaryAction(target: self, action: #selector(performAction(_:)))
      }
      signIn.image = NativeImage.symbol("arrow.up.forward.square")
      (toggle.isBordered, toggle.imageHugsTitle) = (false, true)
      for field in [title, message, cause, command, note] {
        field.isSelectable = field === message || field === command
      }
      addSubviews([
        icon, title, message, cause, command, copyError, signIn, copyCode, note, retry, fork,
        copyCommand, toggle,
      ])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: Row, width: CGFloat) {
      guard let activity = row.activity, let values = style.environment.values else { return }
      if self.row?.id != row.id {
        clearSignIn()
        detachView(&details)
      }
      (self.row, self.width) = (row, width)
      let neutral = ErrorRowView.isNeutral(activity)
      icon.show(
        symbol: neutral ? "info.circle.fill" : "exclamationmark.octagon.fill",
        tintColor: neutral ? .secondaryLabel : Theme.failure.resolve(in: values))
      configureAccessibility(
        id: "error-\(row.id)", label: "\(neutral ? "Notice" : "Error"): \(activity.title)")
      let detailStyle = MacToolDetailStyle(style: style)
      label(
        title, activity.title, font: detailStyle.values.font(.callout, weight: .semibold),
        style: detailStyle)
      label(message, ErrorRowView.message(for: activity), style: detailStyle)
      label(cause, activity.detail("cause"), style: detailStyle)
      label(command, activity.detail("remediation"), font: Theme.codeFont, style: detailStyle)
      copyError.show(label: String(localized: "Copy error"), enabled: values.isEnabled) {
        row.text.isEmpty ? activity.summary : row.text
      }
      actions(row: row, activity: activity, style: detailStyle)
      diagnostics(row: row, activity: activity, style: detailStyle)
      place(rtl: values.layoutDirection == .rightToLeft)
      setNeedsRedraw()
    }
    private func label(
      _ field: NSTextField, _ text: String?, font: NSFont? = nil, style: MacToolDetailStyle
    ) {
      field.isHidden = text == nil
      style.label(field, text ?? "", font: font, secondary: field === cause || field === note)
    }
    private func actions(row: Row, activity: Activity, style: MacToolDetailStyle) {
      let values = style.values
      let hosts = values.conversationActions
      let failure = activity.detail("code")
      (retry.isHidden, retry.title) = (
        hosts.retryFailedTurn == nil || activity.recovery == nil, activity.recovery?.title ?? ""
      )
      retry.setToolTip(activity.recovery?.help)
      retry.identify("error-retry-\(row.id)")
      let forkTitle = ErrorRowView.forkLabel(code: failure)
      (fork.isHidden, fork.title, fork.image) = (
        hosts.forkToRecover == nil || forkTitle == nil, forkTitle ?? "",
        NativeImage.symbol(
          ErrorRowView.isWorkspaceMissing(activity) ? "folder" : "arrow.triangle.branch")
      )
      fork.identify("error-fork-\(row.id)")
      for button in [retry, fork] { button.isEnabled = values.isEnabled && !button.isHidden }
      let remediation = activity.detail("remediation")
      copyCommand.isHidden = remediation == nil
      copyCommand.show(
        label: String(localized: "Copy Recovery Command"),
        enabled: values.isEnabled && remediation != nil
      ) { remediation ?? "" }
      copyCommand.identify("error-copy-recovery-\(row.id)")
      signIn.isHidden =
        hosts.openSignIn == nil || !ErrorSignInActions.pendingCodes.contains(failure ?? "")
      if signIn.isHidden { clearSignIn() }
      (signIn.title, signIn.isEnabled) = (
        fetching == nil
          ? String(localized: "Open Sign-In Link") : String(localized: "Fetching Link…"),
        values.isEnabled && !signIn.isHidden && fetching == nil
      )
      signIn.identify("error-sign-in-\(row.id)")
      copyCode.isHidden = code == nil
      let current = code ?? ""
      copyCode.show(label: "Copy Code \(current)", enabled: values.isEnabled && code != nil) {
        current
      }
      copyCode.identify("error-sign-in-code-\(row.id)")
      label(note, feedback, style: style)
      note.identify("error-sign-in-note-\(row.id)")
      observeActions()
    }
    private func diagnostics(row: Row, activity: Activity, style: MacToolDetailStyle) {
      let sections = ErrorRowView.diagnostics(for: activity)
      let expanded = !sections.isEmpty && disclosures.madeChoice("error-\(row.id)") == true
      (toggle.isHidden, toggle.isEnabled, toggle.font, toggle.title) = (
        sections.isEmpty, !sections.isEmpty && style.values.isEnabled, style.values.font(.caption1),
        String(localized: "View Diagnostics")
      )
      toggle.image = NativeImage.symbol(
        TranscriptChevron.symbol(
          expanded: expanded, rtl: style.values.layoutDirection == .rightToLeft))
      toggle.setAccessibilityExpanded(expanded)
      toggle.configureAccessibility(
        id: "error-diagnostics-\(row.id)", value: expanded ? "Expanded" : "Collapsed")
      guard expanded else {
        detachView(&details)
        return
      }
      mount(&details) { MacToolRawSections() }.show(sections, row: row.id, style: style)
      wrapWatcher.watch(details: sections, in: self.style.environment) { [weak self] in
        if let self, details != nil { refresh() }
      }
    }
    private func refresh() {
      guard let row else { return }
      let previous = height
      show(row, width: width)
      if height != previous { changed?() }
    }
    @objc private func performAction(_ sender: MacPressButton) {
      guard sender.isEnabled, let row, let activity = row.activity,
        let hosts = style.environment.values?.conversationActions
      else { return }
      if sender === retry {
        hosts.retryFailedTurn?(row)
      } else if sender === fork {
        hosts.forkToRecover?(ErrorRowView.isWorkspaceMissing(activity))
      } else if sender === toggle {
        disclosures.choice("error-\(row.id)").isExpanded = details == nil
        refresh()
      } else if sender === signIn, fetching == nil, let open = hosts.openSignIn {
        feedback = nil
        fetching = Task { [weak self] in
          guard !Task.isCancelled else { return }
          let result = await open()
          guard !Task.isCancelled, let self else { return }
          fetching = nil
          (code, feedback) = ErrorSignInActions.display(result, previousCode: code)
          refresh()
        }
        refresh()
      }
    }
    private func clearSignIn() {
      fetching?.cancel()
      (fetching, code, feedback) = (nil, nil, nil)
    }
    override func attachmentChanged() { if isAttachedToWindow { refresh() } }
    private struct AvailableActions: Equatable, Sendable {
      let retry: Bool
      let fork: Bool
      let signIn: Bool
    }
    private var availableActions: AvailableActions {
      let actions = style.environment.values?.conversationActions
      return AvailableActions(
        retry: actions?.retryFailedTurn != nil, fork: actions?.forkToRecover != nil,
        signIn: actions?.openSignIn != nil)
    }
    private func observeActions() {
      guard !observingActions, isAttachedToWindow else { return }
      observingActions = true
      let previous = availableActions
      _ = withObservationTracking {
        availableActions
      } onChange: { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.observingActions = false
          guard self.isAttachedToWindow else { return }
          if self.availableActions != previous { self.refresh() } else { self.observeActions() }
        }
      }
    }
    override func draw(_ dirtyRect: NSRect) {
      guard let values = style.environment.values, let tint = icon.contentTintColor else { return }
      let contrast = values.colorSchemeContrast == .increased
      let thickness = contrast ? 1.5 : 0.5
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: thickness / 2, dy: thickness / 2),
        xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
      ThemeColor.surface.resolve(in: values).setFill()
      shape.fill()
      tint.withAlphaComponent(values.accessibilityReduceTransparency ? 0.04 : 0.05).setFill()
      shape.fill()
      (contrast ? ThemeColor.border.resolve(in: values) : tint.withAlphaComponent(0.35)).setStroke()
      shape.lineWidth = thickness
      shape.stroke()
    }
    private func place(rtl: Bool) {
      let inset = min(Theme.Spacing.medium, width / 8)
      let inner = width - 2 * inset
      let (gap, symbol, button) = (
        min(Theme.Spacing.small, inner / 10), min(Theme.Control.icon, inner / 6),
        min(Theme.Control.target, inner / 5)
      )
      let left = inset + gap + (rtl ? button : symbol)
      let available = inner - symbol - button - gap * 2
      icon.frame = CGRect.rtl(
        leading: inset, top: inset, width: symbol, height: symbol, in: width, rtl: rtl)
      copyError.frame = CGRect.rtl(
        leading: width - inset - button, top: inset, width: button, height: button, in: width,
        rtl: rtl)
      var top = inset
      for field in [title, message, cause, command] where !field.isHidden {
        if field !== title { top += Theme.Spacing.extraSmall }
        field.frame = CGRect(
          x: left, y: top, width: available, height: RoutingText.height(field, width: available))
        top = field.frame.maxY
      }
      top = max(top, copyError.frame.maxY, icon.frame.maxY)
      let indent = min(Theme.Spacing.large, inner / 6)
      let actions = inner - indent
      top = place([signIn, copyCode], below: top, width: actions, edge: inset + indent, rtl: rtl)
      if !note.isHidden {
        note.frame = CGRect(
          x: rtl ? inset : inset + indent, y: top + Theme.Spacing.small, width: actions,
          height: RoutingText.height(note, width: actions))
        top = note.frame.maxY
      }
      top = place(
        [retry, fork, copyCommand], below: top, width: actions, edge: inset + indent, rtl: rtl)
      top = place([toggle], below: top, width: inner, edge: inset, rtl: rtl)
      if let details {
        details.frame = CGRect(
          x: inset, y: top + Theme.Spacing.small, width: inner, height: details.place(width: inner))
        top = details.frame.maxY
      }
      height = ceil(top + inset)
    }
    private func place(
      _ buttons: [NSButton], below start: CGFloat, width available: CGFloat, edge: CGFloat,
      rtl: Bool
    ) -> CGFloat {
      let gap = Theme.Spacing.small
      var (offset, top, end): (CGFloat, CGFloat, CGFloat) = (0, start + gap, start)
      for button in buttons where !button.isHidden {
        let natural = button.intrinsicContentSize
        let length = min(available, ceil(natural.width))
        if offset + length > available { (offset, top) = (0, end + gap) }
        button.frame = CGRect.rtl(
          leading: edge + offset, top: top, width: length,
          height: max(Theme.Control.target, ceil(natural.height)), in: width, rtl: rtl)
        end = max(end, button.frame.maxY)
        offset += length + gap
      }
      return end
    }
  }

  extension TranscriptTableRow {
    var retryActivity: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        row.activity?.kind == .retry
      else { return nil }
      return row
    }
  }

  final class MacRetryCell: TranscriptNativeCellView, TranscriptTableFlashCell {
    let style: TranscriptTableTextStyle
    private let grouped: Bool
    private let symbol = NativeIcon()
    private let title = NativeLabel("")
    private let summary = NativeLabel("", secondary: true)
    private var spinner: NativeSpinner?
    private var serial = -1
    var kind: TranscriptTableCellKind? { .retry }
    override var idealHeight: CGFloat {
      get { flashFrame.height + (grouped ? 0 : Theme.Spacing.row) }
      set {}
    }
    private(set) var flashFrame = CGRect.zero
    init(style: TranscriptTableTextStyle, grouped: Bool = false) {
      (self.style, self.grouped) = (style, grouped)
      super.init(frame: .zero)
      for field in [title, summary] {
        field.isSelectable = false
        field.configureAccessibility(isElement: false)
        addSubview(field)
      }
      addSubview(symbol)
      configureAccessibility(role: .staticText, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != serial, let step = row.retryActivity,
        let activity = step.activity, let values = style.environment.values
      else { return }
      if shown?.id != next.id || shown?.version != version || style.serial != serial {
        (title.font, title.value, summary.font, summary.value, summary.isHidden, symbol.isHidden) =
          (
            Theme.Typography.label, activity.title, values.font(.caption1), activity.summary,
            activity.summary.isEmpty, step.isStreaming
          )
        if step.isStreaming {
          _ = mount(&spinner) {
            let progress = NativeSpinner(size: .small, spinning: true)
            progress.configureAccessibility(isElement: false)
            return progress
          }
        } else {
          symbol.show(
            symbol: activity.kind.systemImage, tintColor: Theme.warning.resolve(in: values))
        }
        spinner?.isHidden = !step.isStreaming
        spinner?.isSpinning = step.isStreaming
        configureAccessibility(
          id: "retry-\(row.id)",
          label: [activity.title, activity.summary].filter { !$0.isEmpty }.joined(separator: ", "))
      }
      (shown, serial) = (next, style.serial)
      place(width: width, rtl: values.layoutDirection == .rightToLeft)
      if !grouped { showFlash(values.transcriptFocus?.flashedRowID) }
    }
    private func place(width: CGFloat, rtl: Bool) {
      let column = style.toolCardMetrics(width: width, grouped: grouped)
      let gap = min(Theme.Spacing.small, column.columnWidth / 5)
      let icon = min(Theme.Control.icon, max(0, column.columnWidth - gap * 3))
      let left = column.columnX + gap
      let inset = TranscriptTableFoldButton.labelInset
      let fieldX = left + (rtl ? 0 : icon + gap) - inset
      let fieldWidth = column.columnWidth - gap * 3 - icon + 2 * inset
      title.align(rtl ? .right : .left)
      summary.align(title.alignment)
      let height = RoutingText.height(title, width: fieldWidth)
      title.frame = CGRect(x: fieldX, y: 0, width: fieldWidth, height: height)
      symbol.frame = CGRect(
        x: rtl ? column.columnX + column.columnWidth - gap - icon : left,
        y: max(0, floor((title.firstBaselineOffsetFromTop - icon) / 2)), width: icon, height: icon)
      spinner?.frame = symbol.frame
      var bottom = max(height, symbol.frame.maxY)
      if !summary.isHidden {
        summary.frame = CGRect(
          x: fieldX, y: bottom + Theme.Spacing.tiny, width: fieldWidth,
          height: RoutingText.height(summary, width: fieldWidth))
        bottom = summary.frame.maxY
      }
      flashFrame = CGRect(x: column.columnX, y: 0, width: column.columnWidth, height: ceil(bottom))
      flashView?.frame = flashFrame
    }
  }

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
      (chevron.image, chevron.wantsLayer) = (TranscriptTableFoldButton.chevronImage, true)
      title.configureAccessibility(isElement: false)
      toggle.setPrimaryAction(target: self, action: #selector(disclose))
      addSubviews([icon, title, chevron, toggle])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: Row, width: CGFloat) {
      guard let activity = row.activity, let values = style.environment.values else { return }
      let open = disclosures.madeChoice("terminal-\(row.id)") == true
      let refresh = self.row != row || serial != style.serial
      guard refresh || width != self.width || open != expanded else { return }
      if self.row?.id != row.id { detachView(&detail) }
      (self.row, serial, self.width) = (row, style.serial, width)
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
      (toggle.isEnabled, toggle.isHidden, toggle.hoverColor, chevron.isHidden) = (
        hasOutput && values.isEnabled, !hasOutput, style.palette?.hover, !hasOutput
      )
      toggle.configureAccessibility(
        id: hasOutput ? "terminal-toggle-\(row.id)" : "",
        label: input.map { "Terminal command \($0)" } ?? "Terminal output")
      configureAccessibility(id: "terminal-\(row.id)", role: hasOutput ? .group : .staticText)
      setAccessibilityLabelOptional(hasOutput ? nil : title.value)
      if row.isStreaming {
        if spinner == nil {
          let progress = NativeSpinner(size: .small, spinning: true)
          progress.configureAccessibility(isElement: false)
          insert(progress, below: toggle)
          spinner = progress
        }
        spinner?.isSpinning = true
      } else {
        spinner?.isSpinning = false
        detachView(&spinner)
      }
    }
    private func updateMenu(_ activity: Activity, values: NativeViewContext) {
      let entries = [("input", "Copy Command"), ("stdout", "Copy Output")].compactMap {
        key, label in
        activity.detail(key).map { text in
          NativeMenuItem(title: label, symbol: "doc.on.doc", isEnabled: values.isEnabled) {
            Pasteboard.copy(text)
          }
        }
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
        detachView(&detail)
      }
      setNeedsRedraw()
    }
    private func placeHeader(rtl: Bool) -> CGFloat {
      let (inset, gap, side) = (
        min(Theme.Spacing.medium, width / 10), min(Theme.Spacing.small, width / 12),
        min(Theme.Control.icon, width / 7)
      )
      let labelHeight = ceil(title.intrinsicContentSize.height)
      let height = max(side, labelHeight, spinner?.intrinsicContentSize.height ?? 0) + 14
      func place(_ view: NSView, start: CGFloat, length: CGFloat, tall: CGFloat) {
        view.frame = CGRect.rtl(
          leading: start, top: floor((height - tall) / 2), width: length, height: tall, in: width,
          rtl: rtl)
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
      let path = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Theme.Radius.medium,
        yRadius: Theme.Radius.medium)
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
          let height = stream.show(text, font: Theme.codeFont, error: key == "stderr", width: width)
          stream.frame = CGRect(x: 0, y: top, width: width, height: height)
          top += height + Theme.Spacing.small
        }
        note.frame = CGRect(
          x: 0, y: top, width: width,
          height: note.show(
            String(
              localized: "Recorded output. Nothing runs on this device.", locale: values.locale),
            font: .caption2, width: width, values: values))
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
        (drawsBackground, contentView.drawsBackground) = (false, false)
        (hasHorizontalScroller, autohidesScrollers, verticalScrollElasticity) = (true, true, .none)
        text.configureForMessage(palette: palette)
        if let container = text.textLayoutManager?.textContainer {
          (
            container.lineFragmentPadding, container.widthTracksTextView,
            container.heightTracksTextView
          ) = (0, false, false)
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
