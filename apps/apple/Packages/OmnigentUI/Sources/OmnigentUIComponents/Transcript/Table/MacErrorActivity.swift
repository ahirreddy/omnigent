#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  private typealias TextStyle = TranscriptTableTextStyle
  private typealias DetailStyle = MacToolDetailStyle

  final class MacErrorActivity: TranscriptFlippedView, MacActivityDisclosure {
    private let style: TextStyle
    private let disclosures: TranscriptDisclosures
    private let (wrapWatcher, actionsObserver) = (
      TranscriptCodeWrapWatcher(), TranscriptObservation()
    )
    private let (icon, copyError) = (NativeIcon(), MacToolCopyButton())
    private let (title, message, command) = (NativeLabel(""), NativeLabel(""), NativeLabel(""))
    private let (cause, note) = (NativeLabel("", secondary: true), NativeLabel("", secondary: true))
    private let (copyCommand, copyCode) = (
      MacToolCopyButton(showsLabel: true), MacToolCopyButton(showsLabel: true)
    )
    private lazy var retry = makeMacPressButton(target: self, action: #selector(performAction(_:)))
    private lazy var fork = makeMacPressButton(target: self, action: #selector(performAction(_:)))
    private lazy var signIn = makeMacPressButton(target: self, action: #selector(performAction(_:)))
    private lazy var toggle = makeMacPressButton(
      bordered: false, target: self, action: #selector(performAction(_:)))
    private let headerRow = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, alignment: .start)
    private let (signInRow, recoveryRow, detailsSlot) = (
      NativeWrapRow(spacing: Theme.Spacing.small), NativeWrapRow(spacing: Theme.Spacing.small),
      NativeSlot()
    )
    private let (textStack, indentedStack, toggleRow, root) = (
      NativeStack(.vertical, spacing: Theme.Spacing.extraSmall),
      NativeStack(
        .vertical, spacing: Theme.Spacing.small, insets: .init(leading: Theme.Spacing.large)),
      NativeStack(.horizontal, alignment: .start),
      NativeStack(.vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    )
    private var (details, fetching) = (nil as MacToolRawSections?, nil as Task<Void, Never>?)
    private var (code, feedback, row, width) = (
      nil as String?, nil as String?, nil as Row?, CGFloat(0)
    )
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?
    init(style: TranscriptTableTextStyle, disclosures: TranscriptDisclosures) {
      (self.style, self.disclosures) = (style, disclosures)
      super.init(frame: .zero)
      configureAccessibility(role: .group, isElement: true)
      (signIn.image, toggle.imageHugsTitle) = (NativeImage.symbol("arrow.up.forward.square"), true)
      (message.isSelectable, command.isSelectable, detailsSlot.isHidden) = (true, true, true)
      textStack.setViews([title, message, cause, command])
      headerRow.append(icon, fixed: Theme.Control.icon)
      headerRow.append(textStack, share: 1)
      headerRow.append(copyError, fixed: Theme.Control.target)
      signInRow.setViews([signIn, copyCode])
      recoveryRow.setViews([retry, fork, copyCommand])
      indentedStack.setViews([signInRow, note, recoveryRow])
      toggleRow.append(toggle)
      root.setViews([headerRow, indentedStack, toggleRow, detailsSlot])
      addSubview(root)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: Row, width: CGFloat) {
      guard let act = row.activity, let ctx = style.environment.values else { return }
      if self.row?.id != row.id {
        clearSignIn()
        clearDetails()
      }
      (self.row, self.width) = (row, width)
      let neutral = ErrorRowView.isNeutral(act)
      let tint: ThemeColor = neutral ? Theme.secondary : Theme.failure
      let card = ThemeBackdrop.Style.card(tint: tint, stroke: tint.opacity(0.35))
      root.backdrop = ThemeBackdrop(card, in: ctx, radius: Theme.Radius.medium)
      let sym = neutral ? "info.circle.fill" : "exclamationmark.octagon.fill"
      icon.show(symbol: sym, tintColor: tint.resolve(in: ctx))
      let prefix = neutral ? "Notice" : "Error"
      configureAccessibility(id: "error-\(row.id)", label: "\(prefix): \(act.title)")
      let detStyle = DetailStyle(style: style)
      setLabel(title, act.title, font: ctx.font(.callout, weight: .semibold), detStyle)
      setLabel(message, ErrorRowView.message(for: act), detStyle)
      setLabel(cause, act.detail("cause"), detStyle)
      setLabel(command, act.detail("remediation"), font: Theme.codeFont, detStyle)
      copyError.show(label: String(localized: "Copy error"), enabled: ctx.isEnabled) {
        row.text.isEmpty ? act.summary : row.text
      }
      actions(row: row, act: act, style: detStyle)
      diagnostics(row: row, act: act, style: detStyle)
      place(direction: ctx.layoutDirection)
    }
    private func setLabel(
      _ field: NSTextField, _ text: String?, font: NSFont? = nil, _ style: DetailStyle
    ) {
      field.isHidden = text == nil
      style.label(field, text ?? "", font: font, secondary: field === cause || field === note)
    }
    private func setCopy(
      _ btn: MacToolCopyButton, text: String?, label: String, id: String, enabled: Bool
    ) {
      btn.isHidden = text == nil
      btn.show(label: label, enabled: enabled && text != nil) { text ?? "" }
      btn.identify(id)
    }
    private func actions(row: Row, act: Activity, style: DetailStyle) {
      let (ctx, failure) = (style.values, act.detail("code"))
      let hosts = ctx.conversationActions
      (retry.isHidden, retry.title) = (
        hosts.retryFailedTurn == nil || act.recovery == nil, act.recovery?.title ?? ""
      )
      retry.setToolTip(act.recovery?.help)
      retry.identify("error-retry-\(row.id)")
      let forkTitle = ErrorRowView.forkLabel(code: failure)
      let forkIcon = ErrorRowView.isWorkspaceMissing(act) ? "folder" : "arrow.triangle.branch"
      (fork.isHidden, fork.title, fork.image) = (
        hosts.forkToRecover == nil || forkTitle == nil, forkTitle ?? "",
        NativeImage.symbol(forkIcon)
      )
      fork.identify("error-fork-\(row.id)")
      for btn in [retry, fork] { btn.isEnabled = ctx.isEnabled && !btn.isHidden }
      let remLabel = String(localized: "Copy Recovery Command")
      setCopy(
        copyCommand, text: act.detail("remediation"), label: remLabel,
        id: "error-copy-recovery-\(row.id)", enabled: ctx.isEnabled)
      signIn.isHidden =
        hosts.openSignIn == nil || !ErrorSignInActions.pendingCodes.contains(failure ?? "")
      if signIn.isHidden { clearSignIn() }
      let signTitle =
        fetching == nil
        ? String(localized: "Open Sign-In Link") : String(localized: "Fetching Link…")
      (signIn.title, signIn.isEnabled) = (
        signTitle, ctx.isEnabled && !signIn.isHidden && fetching == nil
      )
      signIn.identify("error-sign-in-\(row.id)")
      setCopy(
        copyCode, text: code, label: "Copy Code \(code ?? "")", id: "error-sign-in-code-\(row.id)",
        enabled: ctx.isEnabled)
      setLabel(note, feedback, style)
      note.identify("error-sign-in-note-\(row.id)")
      signInRow.isHidden = signIn.isHidden && copyCode.isHidden
      recoveryRow.isHidden = retry.isHidden && fork.isHidden && copyCommand.isHidden
      indentedStack.isHidden = signInRow.isHidden && note.isHidden && recoveryRow.isHidden
      observeActions()
    }
    private func diagnostics(row: Row, act: Activity, style: DetailStyle) {
      let sections = ErrorRowView.diagnostics(for: act)
      let open = !sections.isEmpty && disclosures.madeChoice("error-\(row.id)") == true
      (toggle.isHidden, toggleRow.isHidden) = (sections.isEmpty, sections.isEmpty)
      (toggle.isEnabled, toggle.font, toggle.title) = (
        !sections.isEmpty && style.values.isEnabled, style.values.font(.caption1),
        String(localized: "View Diagnostics")
      )
      let sym = TranscriptChevron.symbol(expanded: open, rtl: style.values.isRightToLeft)
      toggle.image = NativeImage.symbol(sym)
      toggle.setAccessibilityExpanded(open)
      let state = style.values.localized(open ? "Expanded" : "Collapsed")
      toggle.configureAccessibility(id: "error-diagnostics-\(row.id)", value: state)
      guard open else {
        clearDetails()
        return
      }
      let view = details ?? MacToolRawSections()
      details = view
      view.show(sections, row: row.id, style: style)
      (detailsSlot.content, detailsSlot.isHidden) = (view, false)
      wrapWatcher.watch(details: sections, in: self.style.environment) { [weak self] in
        if let self, details != nil { refresh() }
      }
    }
    private func clearDetails() {
      (details, detailsSlot.content, detailsSlot.isHidden) = (nil, nil, true)
    }
    private func refresh() {
      guard let row else { return }
      let prev = height
      show(row, width: width)
      if height != prev { changed?() }
    }
    @objc private func performAction(_ sender: MacPressButton) {
      guard sender.isEnabled, let row, let act = row.activity,
        let hosts = style.environment.values?.conversationActions
      else { return }
      switch sender {
      case retry: hosts.retryFailedTurn?(row)
      case fork: hosts.forkToRecover?(ErrorRowView.isWorkspaceMissing(act))
      case toggle:
        disclosures.choice("error-\(row.id)").isExpanded = details == nil
        refresh()
      case signIn where fetching == nil:
        guard let open = hosts.openSignIn else { return }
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
      default: break
      }
    }
    private func clearSignIn() {
      fetching?.cancel()
      (fetching, code, feedback) = (nil, nil, nil)
    }
    override func attachmentChanged() { if isAttachedToWindow { refresh() } }
    private var availableActions: [Bool] {
      let acts = style.environment.values?.conversationActions
      return [acts?.retryFailedTurn != nil, acts?.forkToRecover != nil, acts?.openSignIn != nil]
    }
    private func observeActions() {
      guard !actionsObserver.isActive, isAttachedToWindow else { return }
      let prev = availableActions
      _ = actionsObserver.track {
        availableActions
      } onChange: { [weak self] in
        guard let self, isAttachedToWindow else { return }
        if availableActions != prev { refresh() } else { observeActions() }
      }
    }
    private func place(direction: InterfaceDirection) {
      let views: [NativeView] = [
        root, headerRow, textStack, indentedStack, signInRow, recoveryRow, toggleRow,
      ]
      for view in views { view.applyLayoutDirection(direction) }
      height = ceil(root.preferredSize(in: .init(width: width)).height)
      root.frame = CGRect(x: 0, y: 0, width: width, height: height)
      root.requestLayout()
      root.layoutNow()
    }
  }
  extension TranscriptTableRow {
    var retryActivity: Row? { activityRow.flatMap { $0.activity?.kind == .retry ? $0 : nil } }
  }
  final class MacRetryCell: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptTableTextStyle
    private let grouped: Bool
    private let (symbol, title, summary) = (
      NativeIcon(), NativeLabel(""), NativeLabel("", secondary: true)
    )
    private let (glyphSlot, textStack, rowStack) = (
      NativeSlot(), NativeStack(.vertical, spacing: Theme.Spacing.tiny),
      NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.small, vertical: 0), alignment: .start)
    )
    private var (spinner, serial) = (nil as NativeSpinner?, -1)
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
      }
      textStack.setViews([title, summary])
      rowStack.append(glyphSlot, fixed: Theme.Control.icon)
      rowStack.append(textStack, share: 1)
      addSubview(rowStack)
      configureAccessibility(role: .staticText, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != serial, let step = row.retryActivity,
        let act = step.activity, let ctx = style.environment.values
      else { return }
      if shown?.id != next.id || shown?.version != version || style.serial != serial {
        (title.font, title.value, summary.font, summary.value, summary.isHidden) = (
          Theme.Typography.label, act.title, ctx.font(.caption1), act.summary, act.summary.isEmpty
        )
        let align: NSTextAlignment = ctx.isRightToLeft ? .right : .left
        title.align(align)
        summary.align(align)
        if step.isStreaming {
          let spin = spinner ?? NativeSpinner(size: .small, spinning: true)
          spin.configureAccessibility(isElement: false)
          spinner = spin
          (spin.isHidden, spin.isSpinning, glyphSlot.content) = (false, true, spin)
        } else {
          spinner?.isHidden = true
          spinner?.isSpinning = false
          symbol.show(symbol: act.kind.systemImage, tintColor: Theme.warning.resolve(in: ctx))
          glyphSlot.content = symbol
        }
        let spoken = [act.title, act.summary].filter { !$0.isEmpty }.joined(separator: ", ")
        configureAccessibility(id: "retry-\(row.id)", label: spoken)
      }
      (shown, serial) = (next, style.serial)
      let col = style.toolCardMetrics(width: width, grouped: grouped)
      for stack in [rowStack, textStack] { stack.applyLayoutDirection(ctx.layoutDirection) }
      let height = ceil(rowStack.preferredSize(in: .init(width: col.columnWidth)).height)
      flashFrame = CGRect(x: col.columnX, y: 0, width: col.columnWidth, height: height)
      rowStack.frame = flashFrame
      rowStack.layoutNow()
      flashView?.frame = flashFrame
      if !grouped { showFlash(ctx.transcriptFocus?.flashedRowID) }
    }
  }
#endif
