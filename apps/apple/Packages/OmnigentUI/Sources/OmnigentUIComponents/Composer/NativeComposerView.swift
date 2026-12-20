import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The editor never leaves the hierarchy when controls collapse, tabs refresh, or a menu opens.
final class NativeComposerView: NativeSlot {
  private let editing: ComposerEditing
  private let changes = NativeObservation()
  private var requests = ComposerPickerRequests()
  private var hideMode: Task<Void, Never>?
  private var last: ComposerEditing.Edit?
  private var hasPublished = false
  private var lastClaim = false
  private var hadText = false
  private var targeted = false
  private let drop = ChatDropTarget(frame: .zero)
  private let stack = NativeStack()
  private let messages = NativeStack(spacing: Theme.Spacing.small)
  private let messageColumn: ContentColumn
  private let delivery = NativeSlot(frame: .zero)
  private let error = NativeSlot(frame: .zero)
  private let designs = NativeSlot(frame: .zero)
  private let harness = NativeSlot(frame: .zero)
  private let queued = QueueStripHost(frame: .zero)
  private let tray = NativeSlot(frame: .zero)
  private let suggestions = SuggestionList(frame: .zero)
  private let surface = ComposerCardSurface(frame: .zero)
  private let band = NativeStack()
  private let cardColumn: ContentColumn
  private let unavailable = NativeSlot(frame: .zero)
  private let accessories = DraftAccessories(frame: .zero)
  private let pill = ComposerPillLayout(frame: .zero)
  private let buttons = ComposerInputButtons()
  private let below = NativeStack(spacing: Theme.Spacing.small)
  private let belowColumn: ContentColumn
  private let hint = NativeSlot(frame: .zero)
  private let footer = NativeSlot(frame: .zero)
  private let connection = NativeSlot(frame: .zero)
  private let liveness = LivenessHost(frame: .zero)
  private var input: ComposerView { editing.input }
  private var context: NativeViewContext { editing.context }

  init(_ configuration: ComposerView, in context: NativeViewContext) {
    let model = ComposerEditing(configuration, in: context)
    editing = model
    messageColumn = ContentColumn(messages, maximum: .infinity)
    belowColumn = ContentColumn(below, maximum: .infinity)
    let hovered = ComposerHover(surface) { [weak model] inside in
      if let model, model.input.isCLI { model.hovering.value = inside }
    }
    cardColumn = ContentColumn(hovered, maximum: .infinity)
    super.init(frame: .zero)
    identify("composer")
    messages.setViews([delivery, error, designs, harness, queued, tray, suggestions])
    surface.card.setViews([unavailable, accessories, pill, buttons.lower])
    band.append(cardColumn)
    below.setViews([hint, footer, connection, liveness])
    stack.setViews([messageColumn, band, belowColumn])
    drop.content = stack
    drop.targetChanged = { [weak self] targeted in
      guard let self, self.targeted != targeted else { return }
      self.targeted = targeted
      self.decorate(self.editing.read())
    }
    attachmentDidChange = { [weak self] _ in self?.updateFocus() }
    apply(configuration, in: context)
    let picker = ComposerAttachmentPickers(
      isImporting: model.importing, isPickingPhotos: model.pickingPhotos,
      loaded: model.apply
    ).makeView(in: editing.context)
    addSubview(picker)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) { content?.place(in: rect) }

  func apply(_ configuration: ComposerView, in values: NativeViewContext) {
    editing.input = configuration
    editing.context = values
    editing.context.presentationAnchor = self
    let state = input.state
    let actions = input.actions
    if context.composerLayoutStyle == .touch, state.isReadOnly {
      changes.cancel()
      updateFocus()
      content = ReadOnlyComposerBar(
        reason: state.availability.reason, isCLI: input.isCLI,
        fork: actions.extras.forkToContinue
      ).makeView(in: context)
      return
    }
    if content !== drop { content = drop }
    updateFocus()
    requests.apply(state, actions: actions, in: context)
    drop.configure(
      isEnabled: editing.canAttach, in: context, add: actions.addAttachments,
      failure: { [weak editing] in editing?.attachmentError.value = $0 })
    configureColumns()
    updateMessages(state, actions: actions)
    last = nil
    changes.bind(
      { [editing] in editing.read() }, update: { [weak self] change in self?.refresh(change) })
  }

  private func updateMessages(_ state: ComposerViewState, actions: ComposerActions) {
    delivery.content = DeliveryBanner(
      delivery: state.delivery,
      acknowledge: actions.acknowledgeUncertainDelivery, dismiss: actions.dismissDeliveryError,
      restore: state.offersUnsentMessage ? actions.extras.restoreUnsent : nil
    ).makeView(in: context)
    designs.content =
      state.designRequests.isEmpty
      ? nil
      : DesignRequestStrip(rows: state.designRequests, actions: actions.extras.designRequests)
        .makeView(in: context)
    let status = HarnessInputStatus(state: state, actions: actions.extras)
    if status.isEmpty { harness.content = nil } else { harness.mount(status, in: context) }
    queued.apply(
      QueueStrip(
        queue: state.queue, isRunning: state.isRunning,
        canSteer: state.canSteer, actions: actions.extras), in: context)
    if input.isCLI {
      unavailable.content =
        state.isReadOnly
        ? actions.extras.forkToContinue.map {
          ForkToContinueButton(action: $0).makeView(in: context)
        } : nil
    } else {
      unavailable.content = state.availability.reason.map {
        UnavailableComposerNotice(reason: $0, fork: actions.extras.forkToContinue).makeView(
          in: context)
      }
    }
    unavailable.isHidden = unavailable.content == nil
    accessories.refresh(ComposerDraftAccessories(state: state, actions: actions), in: context)
    connection.content = state.connection.map {
      ConnectionNoticeRow(notice: $0, reconnect: actions.extras.reconnect).makeView(in: context)
    }
    if state.connection == nil, let notice = state.liveness,
      !input.isCLI || notice.liveness.isUnreachable
    {
      liveness.update(
        SessionLivenessRow(notice: notice, actions: actions.extras.liveness), in: context)
    } else {
      liveness.content = nil
    }
  }

}

extension NativeComposerView {
  private func configureColumns() {
    let touch = context.composerLayoutStyle == .touch
    let cli = input.isCLI
    let sides = TranscriptColumnInsets(
      layoutWidth: context.layoutWidth, hasHinge: context.hasDeviceHinge,
      cliPoints: cli ? CLIFontSize(context).points : nil)
    let maximum =
      context.layoutWidth == .compact
      ? CGFloat.infinity : context.transcriptAppearance.contentWidth.maxWidth
    for column in [messageColumn, cardColumn, belowColumn] {
      column.maximum = input.isStartCard ? .infinity : maximum
      column.insets =
        input.isStartCard ? .zero : .init(leading: sides.leading, trailing: sides.trailing)
    }
    band.backdrop =
      cli
      ? ThemeBackdrop(
        .card(tint: .system(context.cliPalette.composerBand.color)),
        in: context) : nil
    stack.spacing = cli ? Theme.Spacing.extraSmall : Theme.Spacing.small
    stack.insets = .init(
      horizontal: 0,
      vertical: cli || input.isStartCard
        ? 0 : (touch ? ComposerBarMetrics.outerPadding : Theme.Spacing.medium))
    pill.usesPill = !touch && !cli && !input.isStartCard
    pill.minimumEditorHeight = input.isStartCard ? max(52, context.font(.body).pointSize * 3.5) : 0
    pill.spacing = touch ? Theme.Spacing.tiny : Theme.Spacing.extraSmall
  }

  private func updateFocus() {
    editing.focus.update(
      attached: contentIsAttached && content === drop, editable: editing.isEditable,
      focusRequest: input.focusRequest, in: context)
  }

  private func refresh(_ edit: ComposerEditing.Edit) {
    _ = countsRenders("composer")
    let previous = last
    last = edit
    editing.sync(edit)
    let rules = editing.rules(edit)
    let first = previous == nil
    let oldCollapsed = previous.map(collapsed)
    let folded = collapsed(edit)
    let updateRows = first || oldCollapsed != folded || previous?.error != edit.error
    let typing = first || previous?.draft != edit.draft
    if updateRows { updateSurroundings(edit, folded: folded) }
    if first || previous?.shell != edit.shell {
      hint.content =
        input.isCLI ? nil : edit.shell.map { ComposerShellHintRow(hint: $0).makeView(in: context) }
    }
    if typing || previous?.dismissed != edit.dismissed || previous?.highlighted != edit.highlighted
    {
      suggestions.refresh(editing.suggestions, in: context)
      let claimed = editing.keyboard(rules: rules).claimsEscape
      if !hasPublished || claimed != lastClaim {
        lastClaim = claimed
        context.composerClaimsEscape?(claimed)
      }
    }
    if typing {
      let hasText = ComposerDraftText.hasText(edit.draft)
      if !hasPublished || hadText != hasText {
        hadText = hasText
        input.hasTextChanged?(hasText)
      }
    }
    hasPublished = true
    updateInput(edit, rules: rules, folded: folded)
    if first || previous?.mode != edit.mode || previous?.focused != edit.focused
      || previous?.shell != edit.shell || oldCollapsed != folded
    {
      decorate(edit)
    }
    if first || previous?.mode != edit.mode {
      hideMode?.cancel()
      if edit.mode != nil {
        hideMode = Task { [weak editing] in
          try? await Task.sleep(for: Theme.Timing.pause(.seconds(1.6)))
          if !Task.isCancelled { editing?.mode.value = nil }
        }
      }
    }
    setVisibility()
  }

  private func collapsed(_ edit: ComposerEditing.Edit) -> Bool {
    guard context.composerLayoutStyle == .touch, input.state.purpose == .session,
      !edit.expanded
    else { return false }
    return context.usesCompactHeightComposer || (!edit.focused && !editing.rules(edit).hasContent)
  }

  private func decorate(_ edit: ComposerEditing.Edit) {
    surface.configure(
      in: context, cli: input.isCLI, startCard: input.isStartCard,
      collapsed: collapsed(edit) && !context.usesPhonePortraitComposer, targeted: targeted,
      edit: edit)
  }

  private func updateInput(_ edit: ComposerEditing.Edit, rules: ComposerSendRules, folded: Bool) {
    let editor = editing.editor(edit, rules: rules)
    pill.editor.mount(editor, in: context.setting(\.isEnabled, editing.isEditable))
    buttons.apply(
      editing.controls(rules), to: pill, editing: editing,
      folded: folded, active: edit.hovered || edit.focused)
    pill.invalidateMeasurement()
  }

  private func updateSurroundings(_ edit: ComposerEditing.Edit, folded: Bool) {
    let state = input.state
    let actions = input.actions
    let touch = context.composerLayoutStyle == .touch
    error.content = edit.error.map {
      ErrorBanner(
        message: $0, dismiss: { [weak editing] in editing?.attachmentError.value = nil },
        identifier: "composer-attachment-error"
      ).makeView(in: context)
    }
    if touch && !input.isCLI && (state.tray != nil || state.context != nil)
      && (!folded || state.context?.unavailableReason != nil)
    {
      let source = ComposerTrayView(
        tray: state.tray ?? ComposerTray(), context: state.context,
        actions: actions.extras, showsContextDetails: input.showsContextDetails)
      if let current = tray.content as? ComposerStatus {
        source.update(current, in: context)
      } else {
        tray.content = source.makeView(in: context)
      }
    } else {
      tray.content = nil
    }
    if input.isCLI {
      let source = CLIStatusLine(
        state: state, actions: actions,
        warnings: editing.warnings, showsWarnings: editing.warningsShown)
      if let current = footer.content as? ComposerStatus, current.kind == .cli {
        source.update(current, in: context)
      } else {
        footer.content = source.makeView(in: context)
      }
    } else if !touch {
      let target = input.isStartCard ? buttons.startFooter : footer
      if input.isStartCard { footer.content = nil } else { buttons.startFooter.content = nil }
      let source = ComposerFooter(
        state: state, actions: actions, isEditable: editing.isEditable,
        showsContextDetails: input.showsContextDetails, startCard: input.isStartCard)
      if let current = target.content as? ComposerStatus, current.kind == .footer {
        source.update(current, in: context)
      } else {
        target.content = source.makeView(in: context)
      }
    } else {
      footer.content = nil
    }
  }

  private func setVisibility() {
    for region in [
      delivery, error, designs, harness, queued, tray, hint, footer, connection, liveness,
    ] {
      let hidden = region.content == nil
      if region.isHidden != hidden { region.isHidden = hidden }
    }
    messageColumn.isHidden = messages.subviews.allSatisfy(\.isHidden)
    belowColumn.isHidden = below.subviews.allSatisfy(\.isHidden)
  }

  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      guard !context.isTabContentHidden, context.isActiveTabPane, editing.isEditable else {
        return []
      }
      var commands = [
        AppShortcuts.dictate.command("Dictate", action: #selector(dictate)),
        AppShortcuts.expandEditor.command("Expand Editor", action: #selector(expand)),
      ]
      if input.state.isRunning && !input.state.isStopping {
        commands.append(AppShortcuts.stopAgent.command("Stop", action: #selector(stop)))
      }
      if context.commandReturnOwner != .approve {
        commands.append(AppShortcuts.send.command("Send", action: #selector(send)))
      }
      commands.append(
        AppShortcuts.sendAlternative.command("Alternate Send", action: #selector(alternate)))
      return commands
    }

    @objc private func dictate() { editing.dictate() }
    @objc private func expand() { editing.expanded.value.toggle() }
    @objc private func stop() { input.actions.interrupt?() }
    @objc private func send() { _ = editing.keyboard.handleReturn(.command) }
    @objc private func alternate() { _ = editing.keyboard.handleReturn([.command, .option]) }
  #endif
}
