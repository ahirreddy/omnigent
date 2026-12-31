import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct ComposerView {
  let draft: NativeValue<String>
  let state: ComposerViewState
  let actions: ComposerActions
  var focusRequest = 0
  var showsContextDetails = false
  var isCLI = false
  var isStartCard = false
  var hasTextChanged: (@MainActor (Bool) -> Void)?
  init(
    draft: NativeValue<String>, state: ComposerViewState, actions: ComposerActions,
    focusRequest: Int = 0, showsContextDetails: Bool = false
  ) {
    (self.draft, self.state, self.actions) = (draft, state, actions)
    (self.focusRequest, self.showsContextDetails) = (focusRequest, showsContextDetails)
  }
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    NativeComposerView(self, in: context)
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? NativeComposerView)?.apply(self, in: context)
  }
}
extension NativeViewContext {
  private enum ClaimsEscape {}
  private enum FillsWindow {}
  private enum LayoutStyleKey: NativeContextKey {
    static let defaultValue = ComposerLayoutStyle.platformDefault
  }
  /// Lets a floating composer close its suggestions before Escape closes its window.
  public var composerClaimsEscape: (@MainActor (Bool) -> Void)? {
    get { self[NilContextKey<ClaimsEscape, @MainActor (Bool) -> Void>.self] }
    set { self[NilContextKey<ClaimsEscape, @MainActor (Bool) -> Void>.self] = newValue }
  }
  var composerLayoutStyle: ComposerLayoutStyle {
    get { self[LayoutStyleKey.self] }
    set { self[LayoutStyleKey.self] = newValue }
  }
  /// Whether the composer fills its entire window (for example, the floating New Agent panel).
  public var composerFillsWindow: Bool {
    get { self[FalseContextKey<FillsWindow>.self] }
    set { self[FalseContextKey<FillsWindow>.self] = newValue }
  }
}
nonisolated enum ComposerLayoutStyle: Hashable, Sendable {
  case card, touch
  static var platformDefault: Self { platformValue(mac: .card, ios: .touch) }
  @MainActor var sendCircle: CGFloat { self == .touch ? 36 : 28 }
  @MainActor var sendTarget: CGFloat { self == .touch ? max(Theme.Control.target, 36) : 32 }
  @MainActor var sendCornerRadius: CGFloat { self == .touch ? 18 : 8 }
}
enum ComposerBarMetrics {
  static let (outerPadding, maxLines, modeWidth): (CGFloat, Int, CGFloat) = (6, 6, 96)
  static let openPadding = ContentInsets(top: 6, leading: 10, bottom: 4, trailing: 6)
}
enum ComposerPillMetrics {
  static let (padding, row, button): (CGFloat, CGFloat, CGFloat) = (8, 32, 28)
}
final class NativeComposerView: NativeSlot {
  private struct AppliedKey: Equatable {
    let state: ComposerViewState
    let style: ComposerBarStyle
    let options: ComposerMenuBindings.Options
    let cliPalette: CLIPalette?
    let commandReturnOwner: CommandReturnOwner?
    let flags: [Bool]
    init(_ configuration: ComposerView, in ctx: NativeViewContext) {
      let ext = configuration.actions.extras
      state = configuration.state
      style = ComposerBarStyle(ctx)
      options = ComposerMenuBindings.Options(configuration.actions)
      cliPalette = configuration.isCLI ? ctx.cliPalette : nil
      commandReturnOwner = ctx.commandReturnOwner
      #if os(iOS)
        let inTopPill = ctx.usesPhoneTabMenu
      #else
        let inTopPill = false
      #endif
      flags = [
        configuration.showsContextDetails, configuration.isCLI, configuration.isStartCard,
        ctx.composerFillsWindow, ctx.hasDeviceHinge, inTopPill,
        ctx.usesCompactHeightComposer, ctx.accessibilityReduceTransparency,
        ctx.accessibilityReduceMotion, ext.forkToContinue != nil, ext.reconnect != nil,
        ext.startHarnessQueue != nil, ext.restoreUnsent != nil,
        configuration.actions.interrupt != nil,
      ]
    }
  }
  private let (editing, changes) = (ComposerEditing(), NativeObservation())
  private var (requests, hideMode): (ComposerPickerRequests, Task<Void, Never>?) = (.init(), nil)
  private var last: ComposerEditing.Edit?
  private var lastApplied: AppliedKey?
  private var lastPillEditorHeight: CGFloat = -1
  private var lastPillControlsSize: CGSize = .zero
  private var (hasPublished, lastClaim, hadText, targeted) = (false, false, false, false)
  private let (drop, stack, messages, below) = (ChatDropTarget(), NativeStack(), vCol(), vCol())
  private let messageColumn, belowColumn, cardColumn: ContentColumn
  private let (delivery, error) = (NativeSlot(), NativeSlot())
  private let (designs, harness) = (NativeSlot(), NativeSlot())
  private let (queued, tray) = (QueueStripHost(), NativeSlot())
  private let (suggestions, surface) = (SuggestionList(), ComposerCardSurface())
  private let (band, unavailable, accessories) = (NativeStack(), NativeSlot(), DraftAccessories())
  private let (pill, buttons) = (ComposerPillLayout(), ComposerInputButtons())
  private let (hint, footer) = (NativeSlot(), NativeSlot())
  private let (connection, liveness) = (NativeSlot(), LivenessHost())
  private var embeddedFooter = false
  private var input: ComposerView { editing.input }
  private var ctx: NativeViewContext { editing.context }
  private var embedsFooterInGlass: Bool {
    #if os(macOS)
      !input.isCLI && !input.isStartCard && !ctx.composerFillsWindow
        && ctx.composerLayoutStyle != .touch
    #else
      false
    #endif
  }
  init(_ configuration: ComposerView, in ctx: NativeViewContext) {
    editing.configure(configuration, in: ctx)
    messageColumn = ContentColumn(messages, maximum: .infinity)
    belowColumn = ContentColumn(below, maximum: .infinity)
    let model = editing
    let hovered = ComposerHover(surface) { [weak model] in
      if let model, model.input.isCLI { model.hovering.value = $0 }
    }
    cardColumn = ContentColumn(hovered, maximum: .infinity)
    super.init(frame: .zero)
    identify("composer")
    for container: NativeLayoutView in [
      self, drop, stack, messageColumn, messages, band, cardColumn, belowColumn, hovered,
    ] {
      container.hitTestBehavior = .passThroughBackground
    }
    messages.setViews([delivery, error, designs, harness, queued, tray, suggestions])
    surface.card.setViews([unavailable, accessories, pill, buttons.lower])
    band.append(cardColumn)
    below.setViews([hint, footer, connection, liveness])
    stack.setViews([messageColumn, band, belowColumn])
    drop.content = stack
    drop.targetChanged = { [weak self] hit in
      guard let self, targeted != hit else { return }
      targeted = hit
      decorate(editing.read())
    }
    attachmentDidChange = { [weak self] _ in self?.updateFocus() }
    apply(configuration, in: ctx)
    addSubview(ComposerAttachmentHost(editing: model))
  }
  override func arrange(in rect: CGRect) { content?.place(in: rect) }
  func apply(_ configuration: ComposerView, in values: NativeViewContext) {
    editing.configure(configuration, in: values)
    editing.context.presentationAnchor = self
    let (state, actions) = (input.state, input.actions)
    if ctx.composerLayoutStyle == .touch, state.isReadOnly {
      lastApplied = nil
      changes.cancel()
      updateFocus()
      content = readOnlyComposerBar(
        reason: state.availability.reason, isCLI: input.isCLI, fork: actions.extras.forkToContinue,
        in: ctx)
      return
    }
    if content !== drop { content = drop }
    updateFocus()
    requests.apply(state, actions: actions, in: ctx)
    let onFail: @MainActor (String) -> Void = { [weak editing] in
      editing?.attachmentError.value = $0
    }
    drop.configure(
      isEnabled: editing.canAttach, in: ctx, add: actions.addAttachments, failure: onFail)
    let appliedKey = AppliedKey(configuration, in: ctx)
    if lastApplied == appliedKey, last != nil {
      (footer.content as? ComposerStatus)?.menus.update(actions)
      (buttons.startFooter.content as? ComposerStatus)?.menus.update(actions)
      (tray.content as? ComposerStatus)?.menus.update(actions)
      return
    }
    lastApplied = appliedKey
    configureColumns()
    updateMessages(state, actions: actions)
    last = nil
    changes.bind(key: ObjectIdentifier(editing), { [editing] in editing.read() }, update: { [weak self] in self?.refresh($0) })
  }
  private func updateMessages(_ state: ComposerViewState, actions: ComposerActions) {
    let ext = actions.extras
    delivery.content = composerDeliveryBanner(state, actions, in: ctx)
    designs.content = designRequestStrip(
      rows: state.designRequests, actions: ext.designRequests, in: ctx)
    harness.show(when: !state.harnessQueue.isEmpty, make: HarnessInputStatusView()) {
      $0.apply(state, start: ext.startHarnessQueue, in: ctx)
    }
    queued.apply(state, actions: ext, in: ctx)
    let (fork, reason) = (ext.forkToContinue, state.availability.reason)
    unavailable.display(
      input.isCLI
        ? (state.isReadOnly ? fork.map { forkToContinueButton(action: $0, in: ctx) } : nil)
        : reason.map { unavailableComposerNotice(reason: $0, fork: fork, in: ctx) })
    accessories.refresh(state: state, actions: actions, in: ctx)
    #if os(iOS)
      let inTopPill = ctx.usesPhoneTabMenu
      connection.content =
        inTopPill ? nil : composerConnectionNotice(state.connection, reconnect: ext.reconnect, in: ctx)
      let live = state.connection == nil ? state.liveness : nil
      let shown = live.flatMap { !input.isCLI || $0.liveness.isUnreachable ? $0 : nil }
      liveness.update(notice: shown, actions: ext.liveness, showsInlineRow: !inTopPill, in: ctx)
    #else
      connection.content = composerConnectionNotice(
        state.connection, reconnect: ext.reconnect, in: ctx)
      let live = state.connection == nil ? state.liveness : nil
      let shown = live.flatMap { !input.isCLI || $0.liveness.isUnreachable ? $0 : nil }
      liveness.update(notice: shown, actions: ext.liveness, in: ctx)
    #endif
  }
  private func configureColumns() {
    let (touch, cli, card) = (ctx.composerLayoutStyle == .touch, input.isCLI, input.isStartCard)
    let sides = TranscriptColumnInsets(
      layoutWidth: ctx.layoutWidth, hasHinge: ctx.hasDeviceHinge,
      cliPoints: cli ? CLIFontSize(ctx).points : nil)
    let maxW =
      ctx.layoutWidth == .compact
      ? CGFloat.infinity : ctx.transcriptAppearance.contentWidth.maxWidth
    let insets: ContentInsets =
      card ? .zero : .init(leading: sides.leading, trailing: sides.trailing)
    for col in [messageColumn, cardColumn, belowColumn] {
      (col.maximum, col.insets) = (card ? .infinity : maxW, insets)
    }
    let embed = embedsFooterInGlass
    if embed != embeddedFooter {
      embeddedFooter = embed
      if embed {
        belowColumn.content = nil
        below.spacing = Gap.extraSmall
        surface.card.setViews([unavailable, accessories, pill, buttons.lower, below])
      } else {
        below.spacing = 0
        surface.card.setViews([unavailable, accessories, pill, buttons.lower])
        belowColumn.content = below
      }
    }
    let bandTint = ThemeColor.system(ctx.cliPalette.composerBand.color)
    band.backdrop = cli ? ThemeBackdrop(.card(tint: bandTint), in: ctx) : nil
    stack.spacing = cli ? Gap.extraSmall : Gap.small
    if embed {
      stack.insets = ContentInsets(top: Gap.small, leading: 0, bottom: Gap.medium, trailing: 0)
    } else {
      let vert = cli || card ? 0 : (touch ? ComposerBarMetrics.outerPadding : Gap.medium)
      stack.insets = .edges(0, vert)
    }
    (pill.usesPill, pill.spacing) = (!touch && !cli && !card, touch ? Gap.tiny : Gap.extraSmall)
    pill.minimumEditorHeight = card ? max(52, ctx.font(.body).pointSize * 3.5) : 0
  }
  private func updateFocus() {
    editing.focus.update(
      attached: contentIsAttached && content === drop, editable: editing.isEditable,
      focusRequest: input.focusRequest, in: ctx)
  }
  private func refresh(_ edit: ComposerEditing.Edit) {
    _ = countsRenders("composer")
    let prev = last
    last = edit
    editing.sync(edit)
    let rules = editing.rules(edit)
    let (first, oldFold, folded) = (prev == nil, prev.map(collapsed), collapsed(edit))
    let typing = first || prev?.draft != edit.draft
    if first || oldFold != folded || prev?.error != edit.error {
      updateSurroundings(edit, folded: folded)
    }
    if first || prev?.shell != edit.shell {
      hint.content = input.isCLI ? nil : edit.shell.map { composerShellHint($0, in: ctx) }
    }
    if typing || prev?.dismissed != edit.dismissed || prev?.highlighted != edit.highlighted {
      editing.refreshSuggestions(suggestions)
      let claimed = editing.keyboard(rules: rules).claimsEscape
      if !hasPublished || claimed != lastClaim {
        lastClaim = claimed
        ctx.composerClaimsEscape?(claimed)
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
    let editorEnv = ctx.setting(\.isEnabled, editing.isEditable)
    pill.editor.mount(editing.editor(edit, rules: rules), in: editorEnv)
    buttons.apply(
      rules, to: pill, editing: editing, folded: folded, active: edit.hovered || edit.focused)
    let editorMeasureWidth = max(1, pill.editor.bounds.width > 0 ? pill.editor.bounds.width : pill.bounds.width)
    let editorHeight = pill.editor.contentSizeThatFits(width: editorMeasureWidth).height
    let leadSize = pill.leading.contentSizeThatFits()
    let trailSize = pill.trailing.contentSizeThatFits()
    let controlsSize = CGSize(
      width: leadSize.width + trailSize.width, height: max(leadSize.height, trailSize.height))
    if first || editorHeight != lastPillEditorHeight || controlsSize != lastPillControlsSize {
      (lastPillEditorHeight, lastPillControlsSize) = (editorHeight, controlsSize)
      pill.invalidateMeasurement()
    }
    if first || prev?.mode != edit.mode || prev?.focused != edit.focused
      || prev?.shell != edit.shell || oldFold != folded
    {
      decorate(edit)
    }
    if first || prev?.mode != edit.mode {
      hideMode?.cancel()
      if edit.mode != nil {
        hideMode = Task { [weak editing] in
          try? await Task.sleep(for: Theme.Timing.pause(.seconds(1.6)))
          if !Task.isCancelled { editing?.mode.value = nil }
        }
      }
    }
    let slots = [
      delivery, error, designs, harness, queued, tray, hint, footer, connection, liveness,
    ]
    for slot in slots where slot.isHidden != (slot.content == nil) { slot.isHidden.toggle() }
    messageColumn.isHidden = messages.subviews.allSatisfy(\.isHidden)
    let belowEmpty = below.subviews.allSatisfy(\.isHidden)
    below.isHidden = belowEmpty
    belowColumn.isHidden = embeddedFooter || belowEmpty
  }
  private func collapsed(_ edit: ComposerEditing.Edit) -> Bool {
    guard ctx.composerLayoutStyle == .touch, input.state.purpose == .session, !edit.expanded else {
      return false
    }
    return ctx.usesCompactHeightComposer || (!edit.focused && !editing.rules(edit).hasContent)
  }
  private func decorate(_ edit: ComposerEditing.Edit) {
    surface.configure(
      in: ctx, cli: input.isCLI, startCard: input.isStartCard, embedsFooter: embeddedFooter,
      collapsed: collapsed(edit) && !ctx.usesPhonePortraitComposer, targeted: targeted, edit: edit)
  }
  private func mountStatus(
    in slot: NativeSlot, kind: ComposerStatus.Kind, update: (ComposerStatus) -> Void
  ) {
    let cur = (slot.content as? ComposerStatus).flatMap { $0.kind == kind ? $0 : nil }
    let status = cur ?? ComposerStatus(kind)
    update(status)
    if slot.content !== status { slot.content = status }
  }
  private func updateSurroundings(_ edit: ComposerEditing.Edit, folded: Bool) {
    let (state, actions, touch) = (input.state, input.actions, ctx.composerLayoutStyle == .touch)
    error.content = edit.error.map {
      ErrorBanner(
        message: $0, dismiss: { [weak editing] in editing?.attachmentError.value = nil },
        identifier: "composer-attachment-error"
      ).makeView(in: ctx)
    }
    let hasActiveModes =
      state.tray?.indicators.goal != nil || (actions.extras.isPlanOn && state.purpose == .session)
    let hasContextUsage = state.tray?.contextFraction != nil
    let showTray = touch && !input.isCLI && (hasActiveModes || hasContextUsage) && !folded
    if showTray {
      let model = ComposerTrayView(
        tray: state.tray ?? ComposerTray(), context: state.context, actions: actions.extras,
        purpose: state.purpose, showsContextDetails: input.showsContextDetails)
      mountStatus(in: tray, kind: .tray) { model.update($0, in: ctx) }
    } else {
      tray.content = nil
    }
    if input.isCLI {
      let cli = CLIStatusLine(
        state: state, actions: actions, warnings: editing.warnings,
        showsWarnings: editing.warningsShown)
      mountStatus(in: footer, kind: .cli) { cli.update($0, in: ctx) }
    } else if !touch {
      let hasFooter =
        input.isStartCard || state.configuration != nil || state.approvalModes != nil
        || state.tray?.indicators.goal != nil
        || (actions.extras.isPlanOn && state.purpose == .session)
        || state.tray?.contextFraction != nil
      if hasFooter {
        let target = input.isStartCard ? buttons.startFooter : footer
        if input.isStartCard { footer.content = nil } else { buttons.startFooter.content = nil }
        mountStatus(in: target, kind: .footer) { status in
          status.apply(
            state, actions: actions, in: ctx, isEditable: editing.isEditable,
            details: input.showsContextDetails
          ) {
            let row = footerRow(status)
            return ctx.composerFillsWindow ? vCol([contentDivider(), row]) : row
          }
        }
      } else {
        (footer.content, buttons.startFooter.content) = (nil, nil)
      }
    } else {
      footer.content = nil
    }
  }
  private func footerRow(_ status: ComposerStatus) -> NativeView {
    let (state, actions) = (input.state, status.menus.forwarded)
    if input.isStartCard {
      let trayView = ComposerTrayView(
        tray: state.tray ?? ComposerTray(), context: state.context, actions: input.actions.extras,
        purpose: state.purpose, showsContextDetails: input.showsContextDetails)
      let choosableHosts = state.hosts.flatMap { $0.isLocked ? nil : $0 }
      let lead = hRow(Gap.medium)
      if let hosts = choosableHosts, !input.showsContextDetails {
        lead.append(HostChip(hosts: hosts, actions: actions.extras).makeView(in: ctx))
      } else if trayView.hasLeadingItems {
        lead.append(trayView.leadingItems(status, in: ctx))
      }
      if state.approvalModes != nil { lead.append(status.approvals) }
      lead.identify("composer-tray")
      return ContentPair(lead, status.model, minimumLeading: 0, spacing: Gap.small, wrapsLeading: true)
        .named("composer-footer")
    }
    let leading = hRow(6)
    if state.purpose == .start, let hosts = state.hosts, !hosts.isLocked {
      leading.append(HostChip(hosts: hosts, actions: actions.extras).makeView(in: ctx))
    }
    if state.configuration != nil { leading.append(status.model) }
    let trailing = hRow(Gap.small)
    if state.approvalModes != nil { trailing.append(status.approvals) }
    if state.tray?.indicators.goal != nil { trailing.append(status.goal) }
    if actions.extras.isPlanOn, state.purpose == .session {
      trailing.append(ComposerTrayView.planModeBadge(toggle: actions.extras.togglePlan, in: ctx))
    }
    if state.tray?.contextFraction != nil { trailing.append(status.usage) }
    let hasLeading = !leading.subviews.isEmpty
    let hasTrailing = !trailing.subviews.isEmpty
    let bar = NativeStack(insets: .edges(embeddedFooter ? Gap.extraSmall : Gap.small, 0))
    if hasLeading && hasTrailing {
      bar.append(ContentPair(leading, trailing, minimumLeading: 0, spacing: Gap.small, wrapsLeading: true))
    } else if hasLeading {
      bar.append(leading)
    } else if hasTrailing {
      bar.alignment = .end
      bar.append(trailing)
    }
    return bar.named("composer-footer")
  }
  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      guard !ctx.isTabContentHidden, ctx.isActiveTabPane, editing.isEditable else { return [] }
      let cmds: [(Bool, AppShortcut, String, Selector)] = [
        (true, AppShortcuts.dictate, "Dictate", #selector(dictate)),
        (true, AppShortcuts.expandEditor, "Expand Editor", #selector(expand)),
        (
          input.state.isRunning && !input.state.isStopping, AppShortcuts.stopAgent, "Stop",
          #selector(stop)
        ), (ctx.commandReturnOwner != .approve, AppShortcuts.send, "Send", #selector(send)),
        (true, AppShortcuts.sendAlternative, "Alternate Send", #selector(alternate)),
      ]
      return cmds.compactMap { $0.0 ? $0.1.command($0.2, action: $0.3) : nil }
    }
    @objc private func dictate() { editing.dictate() }
    @objc private func expand() { editing.expanded.value.toggle() }
    @objc private func stop() { input.actions.interrupt?() }
    @objc private func send() { _ = editing.keyboard.handleReturn(.command) }
    @objc private func alternate() { _ = editing.keyboard.handleReturn([.command, .option]) }
  #endif
}
final class ComposerPillLayout: NativeLayoutView {
  let (leading, editor, trailing) = (NativeSlot(), NativeSlot(), NativeSlot())
  var (spacing, usesPill, minimumEditorHeight): (CGFloat, Bool, CGFloat) = (Gap.extraSmall, true, 0)
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([leading, editor, trailing])
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    layout(width: limit.width, rect: nil)
  }
  override func arrange(in rect: CGRect) { _ = layout(width: rect.width, rect: rect) }
  private func layout(width proposal: CGFloat?, rect: CGRect?) -> CGSize {
    let (left, right) = (leading.contentSizeThatFits(), trailing.contentSizeThatFits())
    let (leadGap, trailGap) = (left.width > 0 ? spacing : 0, right.width > 0 ? spacing : 0)
    let ctrlW = left.width + right.width + leadGap + trailGap
    let width = proposal ?? ctrlW + 320
    let stacked = ctrlW > 0 && width - ctrlW < 96
    let editorW = max(0, stacked ? width : width - ctrlW)
    let measured = max(minimumEditorHeight, editor.contentSizeThatFits(width: editorW).height)
    let pad = usesPill ? Gap.small - Gap.tiny : 0
    let line = max(usesPill ? ComposerPillMetrics.row : 0, measured + 2 * pad)
    let avail = max(0, width - left.width - leadGap)
    let ctrls = stacked ? trailing.contentSizeThatFits(width: avail) : right
    let ctrlH = max(left.height, ctrls.height)
    let height = stacked ? line + spacing + ctrlH : max(line, ctrlH)
    if let rect {
      let rtl = isLayoutRightToLeft
      let offset = stacked ? 0 : (rtl ? right.width + trailGap : left.width + leadGap)
      let endW = min(avail, ctrls.width)
      let mid = rect.maxY - max(ctrlH, usesPill && !stacked ? ComposerPillMetrics.row : 0) / 2
      let leftX = rtl ? rect.maxX - left.width : rect.minX
      let rightX = rtl ? rect.minX : rect.maxX - endW
      leading.place(x: leftX, y: mid - left.height / 2, width: left.width, height: left.height)
      trailing.place(x: rightX, y: mid - ctrls.height / 2, width: endW, height: ctrls.height)
      let top = rect.minY + (stacked ? 0 : height - line) + (line - measured) / 2
      editor.place(x: rect.minX + offset, y: top, width: editorW, height: measured)
    }
    return CGSize(width: width, height: height)
  }
}
final class ComposerCardSurface: NativeSlot {
  let card = vCol()
  private let (background, hud) = (
    ThemeBackdrop(.glass(interactive: true), in: .init()), NativeSlot()
  )
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = card
    addSubview(hud)
    hud.setInteractionEnabled(false)
  }
  func configure(
    in ctx: NativeViewContext, cli: Bool, startCard: Bool = false, embedsFooter: Bool = false,
    collapsed: Bool, targeted: Bool, edit: ComposerEditing.Edit
  ) {
    let touch = ctx.composerLayoutStyle == .touch
    let (shell, fills) = (edit.shell != nil && !cli, ctx.composerFillsWindow)
    let startPad = ContentInsets(
      top: Gap.medium, leading: Gap.medium, bottom: Gap.small, trailing: Gap.medium)
    let glassChatPad = ContentInsets(
      top: 10, leading: Gap.medium, bottom: Gap.small, trailing: Gap.medium)
    let cliVert = touch ? ComposerBarMetrics.outerPadding : CLIMetrics.bandPadding
    let touchPad = collapsed ? .edges(6, 2) : ComposerBarMetrics.openPadding
    card.insets =
      cli
      ? .edges(0, cliVert)
      : (startCard
        ? startPad
        : (touch
          ? touchPad
          : (embedsFooter ? glassChatPad : .init(ComposerPillMetrics.padding))))
    card.spacing = collapsed || ctx.usesPhonePortraitComposer ? 0 : Gap.small
    let radius: CGFloat =
      cli || fills ? 0 : (startCard ? Theme.Radius.large : (touch && collapsed ? 24 : Theme.Radius.composer))
    if fills && !cli {
      if card.backdrop != nil { card.backdrop = nil }
    } else if startCard && !cli {
      #if os(macOS)
        if let surf = card.backdrop as? NewSessionSurface {
          surf.configure(in: ctx, focused: edit.focused)
        } else {
          card.backdrop = NewSessionSurface(.prompt, in: ctx, focused: edit.focused)
        }
      #else
        background.configure(.card(), in: ctx, radius: radius)
        card.backdrop = background
      #endif
    } else {
      let style: ThemeBackdrop.Style =
        cli ? .card(tint: .system(ctx.cliPalette.composerBand.color)) : .glass(interactive: true)
      background.configure(style, in: ctx, radius: radius)
      if card.backdrop !== background { card.backdrop = background }
    }
    guard let layer = backingLayer else { return }
    let stroke: ThemeColor = shell ? .accent : (targeted ? Theme.focus : .border)
    (layer.cornerRadius, layer.cornerCurve) = (radius, .continuous)
    layer.borderColor = ctx.tint(stroke).cgColor
    let fallback = ctx.flattensGlass || ctx.accessibilityReduceTransparency
    layer.borderWidth =
      shell || targeted ? 1.5 : (fallback && !startCard && !fills && !cli && edit.focused ? 1 : 0)
    layer.shadowOffset = .init(width: 0, height: 3)
    if startCard && !cli {
      let tint = ctx.isDark ? NativeColor.black : ctx.tint(.accent)
      (layer.shadowColor, layer.shadowRadius) = (tint.cgColor, ctx.isDark ? 8 : 18)
      layer.shadowOpacity =
        ctx.isDark ? (edit.focused ? 0.42 : 0.34) : (edit.focused ? 0.16 : 0.12)
    } else {
      (layer.shadowColor, layer.shadowRadius) = (NativeColor.black.cgColor, 10)
      layer.shadowOpacity = fallback && !fills && !cli ? (ctx.isDark ? 0.3 : 0.08) : 0
    }
    hud.content = edit.mode.map { composerApprovalModeHUD($0, in: ctx) }
  }
  override func arrange(in rect: CGRect) {
    card.place(in: rect)
    guard hud.content != nil else { return }
    let size = hud.contentSizeThatFits(width: rect.width)
    hud.place(
      x: rect.midX - size.width / 2, y: rect.minY - Gap.extraLarge, width: size.width,
      height: size.height)
  }
}
