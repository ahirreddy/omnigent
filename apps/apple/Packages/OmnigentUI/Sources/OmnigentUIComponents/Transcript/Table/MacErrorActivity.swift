import OmnigentPlatform

#if os(macOS)
  import AppKit
  import Observation

  /// A failure or notice in the chat transcript. Recovery actions always use the current host.
  final class MacErrorActivity: NSView, MacActivityDisclosure {
    private let style: TranscriptTableTextStyle
    private let disclosures: TranscriptDisclosures
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let cause = NSTextField(wrappingLabelWithString: "")
    private let command = NSTextField(wrappingLabelWithString: "")
    private let copyError = MacToolCopyButton()
    private let retry = MacPressButton(frame: .zero)
    private let fork = MacPressButton(frame: .zero)
    private let copyCommand = MacToolCopyButton(showsLabel: true)
    private let signIn = MacPressButton(frame: .zero)
    private let copyCode = MacToolCopyButton(showsLabel: true)
    private let note = NSTextField(wrappingLabelWithString: "")
    private let toggle = MacPressButton(frame: .zero)
    private var details: MacToolRawSections?
    private var fetching: Task<Void, Never>?
    private var code: String?
    private var feedback: String?
    private var row: Row?
    private var width: CGFloat = 0
    private var observingWrap = false
    private var observingActions = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      icon.setAccessibilityElement(false)
      for button in [retry, fork, signIn, toggle] {
        button.cell = MacPressButton.AccessibleCell()
        button.bezelStyle = .rounded
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(performAction(_:))
      }
      signIn.image = NSImage(
        systemSymbolName: "arrow.up.forward.square", accessibilityDescription: nil)
      toggle.isBordered = false
      toggle.imageHugsTitle = true
      for field in [title, message, cause, command, note] {
        field.isSelectable = field === message || field === command
      }
      for view in [
        icon, title, message, cause, command, copyError, signIn, copyCode, note,
        retry, fork, copyCommand, toggle,
      ] as [NSView] {
        addSubview(view)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: Row, width: CGFloat) {
      guard let activity = row.activity, let values = style.environment.values else { return }
      if self.row?.id != row.id {
        clearSignIn()
        details?.removeFromSuperview()
        details = nil
      }
      self.row = row
      self.width = width
      let neutral = ErrorRowView.isNeutral(activity)
      let symbol = neutral ? "info.circle.fill" : "exclamationmark.octagon.fill"
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.contentTintColor =
        neutral ? .secondaryLabelColor : Theme.failure.resolve(in: values)
      setAccessibilityIdentifier("error-\(row.id)")
      setAccessibilityLabel("\(neutral ? "Notice" : "Error"): \(activity.title)")
      let detailStyle = MacToolDetailStyle(values, wrap: style.environment.toolCodeWrapBinding)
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
      needsDisplay = true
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
      retry.isHidden = hosts.retryFailedTurn == nil || activity.recovery == nil
      retry.title = activity.recovery?.title ?? ""
      retry.toolTip = activity.recovery?.help
      retry.setAccessibilityIdentifier("error-retry-\(row.id)")
      let forkTitle = ErrorRowView.forkLabel(code: failure)
      fork.isHidden = hosts.forkToRecover == nil || forkTitle == nil
      fork.title = forkTitle ?? ""
      let symbol = ErrorRowView.isWorkspaceMissing(activity) ? "folder" : "arrow.triangle.branch"
      fork.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      fork.setAccessibilityIdentifier("error-fork-\(row.id)")
      for button in [retry, fork] { button.isEnabled = values.isEnabled && !button.isHidden }
      let remediation = activity.detail("remediation")
      copyCommand.isHidden = remediation == nil
      copyCommand.show(
        label: String(localized: "Copy Recovery Command"),
        enabled: values.isEnabled && remediation != nil
      ) { remediation ?? "" }
      copyCommand.setAccessibilityIdentifier("error-copy-recovery-\(row.id)")
      signIn.isHidden =
        hosts.openSignIn == nil || !ErrorSignInActions.pendingCodes.contains(failure ?? "")
      if signIn.isHidden { clearSignIn() }
      signIn.title =
        fetching == nil
        ? String(localized: "Open Sign-In Link") : String(localized: "Fetching Link…")
      signIn.setAccessibilityIdentifier("error-sign-in-\(row.id)")
      signIn.isEnabled = values.isEnabled && !signIn.isHidden && fetching == nil
      copyCode.isHidden = code == nil
      let current = code ?? ""
      copyCode.show(label: "Copy Code \(current)", enabled: values.isEnabled && code != nil) {
        current
      }
      copyCode.setAccessibilityIdentifier("error-sign-in-code-\(row.id)")
      label(note, feedback, style: style)
      note.setAccessibilityIdentifier("error-sign-in-note-\(row.id)")
      observeActions()
    }

    private func diagnostics(row: Row, activity: Activity, style: MacToolDetailStyle) {
      let sections = ErrorRowView.diagnostics(for: activity)
      let expanded = !sections.isEmpty && disclosures.madeChoice("error-\(row.id)") == true
      toggle.isHidden = sections.isEmpty
      toggle.isEnabled = !sections.isEmpty && style.values.isEnabled
      toggle.font = style.values.font(.caption1)
      toggle.title = String(localized: "View Diagnostics")
      let rtl = style.values.layoutDirection == .rightToLeft
      let symbol = expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
      toggle.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      toggle.setAccessibilityExpanded(expanded)
      toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      toggle.setAccessibilityIdentifier("error-diagnostics-\(row.id)")
      guard expanded else {
        details?.removeFromSuperview()
        details = nil
        return
      }
      let content = details ?? MacToolRawSections()
      if details == nil {
        details = content
        addSubview(content)
      }
      content.show(sections, row: row.id, style: style)
      guard !observingWrap, sections.contains(where: \.isCode) else { return }
      observingWrap = true
      self.style.environment.onNextCodeWrapChange { [weak self] in
        guard let self else { return }
        observingWrap = false
        if details != nil { refresh() }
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
      fetching = nil
      code = nil
      feedback = nil
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window != nil { refresh() }
    }

    private struct AvailableActions: Equatable, Sendable {
      let retry: Bool
      let fork: Bool
      let signIn: Bool
    }

    private var availableActions: AvailableActions {
      let actions = style.environment.values?.conversationActions
      return AvailableActions(
        retry: actions?.retryFailedTurn != nil,
        fork: actions?.forkToRecover != nil, signIn: actions?.openSignIn != nil)
    }

    private func observeActions() {
      guard !observingActions, unsafe window != nil else { return }
      observingActions = true
      let previous = availableActions
      _ = withObservationTracking {
        availableActions
      } onChange: { [weak self] in
        Task { @MainActor in
          guard let self else { return }
          self.observingActions = false
          guard unsafe self.window != nil else { return }
          if self.availableActions != previous { self.refresh() } else { self.observeActions() }
        }
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let values = style.environment.values, let tint = icon.contentTintColor else { return }
      let contrast = values.colorSchemeContrast == .increased
      let thickness = contrast ? 1.5 : 0.5
      let radius = Theme.Radius.medium
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: thickness / 2, dy: thickness / 2),
        xRadius: radius, yRadius: radius)
      ThemeColor.surface.resolve(in: values).setFill()
      shape.fill()
      tint.withAlphaComponent(values.accessibilityReduceTransparency ? 0.04 : 0.05).setFill()
      shape.fill()
      let border =
        contrast ? ThemeColor.border.resolve(in: values) : tint.withAlphaComponent(0.35)
      border.setStroke()
      shape.lineWidth = thickness
      shape.stroke()
    }
  }

  extension MacErrorActivity {
    private func place(rtl: Bool) {
      let inset = min(Theme.Spacing.medium, width / 8)
      let inner = width - 2 * inset
      let gap = min(Theme.Spacing.small, inner / 10)
      let symbol = min(Theme.Control.icon, inner / 6)
      let button = min(Theme.Control.target, inner / 5)
      let left = inset + gap + (rtl ? button : symbol)
      let available = inner - symbol - button - gap * 2
      icon.frame = CGRect(
        x: rtl ? width - inset - symbol : inset, y: inset, width: symbol, height: symbol)
      copyError.frame = CGRect(
        x: rtl ? inset : width - inset - button, y: inset, width: button, height: button)
      var top = inset
      for field in [title, message, cause, command] where !field.isHidden {
        if field !== title { top += Theme.Spacing.extraSmall }
        field.frame = CGRect(
          x: left, y: top, width: available,
          height: MacToolDetailStyle.height(field, width: available))
        top = field.frame.maxY
      }
      top = max(top, copyError.frame.maxY, icon.frame.maxY)
      let indent = min(Theme.Spacing.large, inner / 6)
      let actions = inner - indent
      top = place([signIn, copyCode], below: top, width: actions, edge: inset + indent, rtl: rtl)
      if !note.isHidden {
        note.frame = CGRect(
          x: rtl ? inset : inset + indent, y: top + Theme.Spacing.small,
          width: actions, height: MacToolDetailStyle.height(note, width: actions))
        top = note.frame.maxY
      }
      top = place(
        [retry, fork, copyCommand], below: top, width: actions, edge: inset + indent, rtl: rtl)
      top = place([toggle], below: top, width: inner, edge: inset, rtl: rtl)
      if let details {
        let size = details.place(width: inner)
        details.frame = CGRect(x: inset, y: top + Theme.Spacing.small, width: inner, height: size)
        top = details.frame.maxY
      }
      height = ceil(top + inset)
    }

    private func place(
      _ buttons: [NSButton], below start: CGFloat, width available: CGFloat, edge: CGFloat,
      rtl: Bool
    ) -> CGFloat {
      let gap = Theme.Spacing.small
      var offset: CGFloat = 0
      var top = start + gap
      var end = start
      for button in buttons where !button.isHidden {
        let natural = button.intrinsicContentSize
        let length = min(available, ceil(natural.width))
        if offset + length > available {
          offset = 0
          top = end + gap
        }
        let leading = edge + offset
        button.frame = CGRect(
          x: rtl ? width - leading - length : leading, y: top, width: length,
          height: max(Theme.Control.target, ceil(natural.height)))
        end = max(end, button.frame.maxY)
        offset += length + gap
      }
      return end
    }
  }
#endif
