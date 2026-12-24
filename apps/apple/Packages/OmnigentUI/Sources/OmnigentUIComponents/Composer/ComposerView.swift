import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A native message editor and its surrounding conversation controls.
public struct ComposerView {
  let draft: NativeValue<String>
  let state: ComposerViewState
  let actions: ComposerActions
  let focusRequest: Int
  let showsContextDetails: Bool
  var isCLI = false
  var isStartCard = false
  var hasTextChanged: (@MainActor (Bool) -> Void)?

  /// Binds the editor to a draft, conversation state, actions and focus requests.
  public init(
    draft: NativeValue<String>, state: ComposerViewState, actions: ComposerActions,
    focusRequest: Int = 0, showsContextDetails: Bool = false
  ) {
    self.draft = draft
    self.state = state
    self.actions = actions
    self.focusRequest = focusRequest
    self.showsContextDetails = showsContextDetails
  }

  /// Creates one editor for the lifetime of this conversation.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    NativeComposerView(self, in: context)
  }

  /// Updates controls while preserving the text input, selection and undo history.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? NativeComposerView)?.apply(self, in: context)
  }
}

extension NativeViewContext {
  /// Lets a floating composer close its suggestions before Escape closes its window.
  public var composerClaimsEscape: (@MainActor (Bool) -> Void)? {
    get { self[ClaimsEscapeKey.self] }
    set { self[ClaimsEscapeKey.self] = newValue }
  }

  private enum ClaimsEscapeKey: NativeContextKey {
    static let defaultValue: (@MainActor (Bool) -> Void)? = nil
  }
}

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

/// How the composer lays out: the Mac's card, or the touch bar that iPhone and iPad use (see
/// `docs/composer-sizing.md`). Touch never mentions Escape and keeps Stop in the thumb zone.
nonisolated public enum ComposerLayoutStyle: Hashable, Sendable {
  /// The card: a two-line editor over a row of chips. Esc stops a run.
  case card
  /// A 48 pt bar (+, one line, Mic, Send or Stop) that opens into the editor and one control
  /// row while focused or holding a draft.
  case touch

  /// The platform's style.
  public static var platformDefault: Self {
    #if os(iOS)
      .touch
    #else
      .card
    #endif
  }
}

extension NativeViewContext {
  /// The composer's layout; the playground sets `.touch` to preview the iPhone bar on the Mac.
  public var composerLayoutStyle: ComposerLayoutStyle {
    get { self[ComposerLayoutStyleOption.self] }
    set { self[ComposerLayoutStyleOption.self] = newValue }
  }

  private enum ComposerLayoutStyleOption: NativeContextKey {
    static let defaultValue: ComposerLayoutStyle = .platformDefault
  }
  /// The composer is its window's whole content, as in the floating New Agent panel: the window
  /// is its card, its footer sits apart under a line, and its send chord shows beside Send.
  public var composerFillsWindow: Bool {
    get { self[ComposerFillsWindowOption.self] }
    set { self[ComposerFillsWindowOption.self] = newValue }
  }

  private enum ComposerFillsWindowOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

/// Metrics for the touch bar, from the ChatGPT, Claude and Gemini comparison.
enum ComposerBarMetrics {
  /// The idle bar's height: one 44 pt row plus 2 pt above and below.
  static let collapsedVerticalPadding: CGFloat = 2
  static let collapsedHorizontalPadding: CGFloat = 6
  static let openPadding = ContentInsets(top: 6, leading: 10, bottom: 4, trailing: 6)
  /// Space above and below the composer (12 pt on the Mac).
  static let outerPadding: CGFloat = 6
  /// Lines before the editor scrolls.
  static let maxLines = 6
  /// Send and Stop: a 36 pt circle in a 44 pt hit area.
  static let sendCircle: CGFloat = 36
  /// The open row's approval-mode name, so one row fits an iPhone; the model name takes the
  /// row's free width.
  static let modeWidth: CGFloat = 96
}

/// Metrics for the Mac's pill: one 48 pt row (32 pt controls in 8 pt padding) that grows with
/// the text, and a row of plain controls under it.
enum ComposerPillMetrics {
  static let padding: CGFloat = 8
  /// The editor's single line and the buttons share this height.
  static let row: CGFloat = 32
  /// Send and Stop: a 28 pt rounded square in the row's height.
  static let button: CGFloat = 28
  static let buttonRadius: CGFloat = 8
}

extension ComposerLayoutStyle {
  /// Send and Stop's visible size.
  var sendCircle: CGFloat {
    self == .touch ? ComposerBarMetrics.sendCircle : ComposerPillMetrics.button
  }

  /// Send and Stop's hit area.
  var sendTarget: CGFloat {
    self == .touch
      ? max(Theme.Control.target, ComposerBarMetrics.sendCircle) : ComposerPillMetrics.row
  }

  /// Send and Stop's shape: a circle on touch, a rounded square in the Mac's pill.
  var sendCornerRadius: CGFloat {
    self == .touch ? sendCircle / 2 : ComposerPillMetrics.buttonRadius
  }
}

/// Keeps the editor mounted as the controls move below it in a narrow pane.
final class ComposerPillLayout: NativeLayoutView {
  let leading = NativeSlot(frame: .zero)
  let editor = NativeSlot(frame: .zero)
  let trailing = NativeSlot(frame: .zero)
  var spacing: CGFloat = Theme.Spacing.extraSmall
  var usesPill = true
  var minimumEditorHeight: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [leading, editor, trailing] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    layout(width: limit.width, rect: nil)
  }

  override func arrange(in rect: CGRect) { _ = layout(width: rect.width, rect: rect) }

  private func layout(width proposal: CGFloat?, rect: CGRect?) -> CGSize {
    let left = leading.contentSizeThatFits()
    let right = trailing.contentSizeThatFits()
    let leadingGap = left.width > 0 ? spacing : 0
    let trailingGap = right.width > 0 ? spacing : 0
    let controlWidth = left.width + right.width + leadingGap + trailingGap
    let width = proposal ?? controlWidth + 320
    let stacked = controlWidth > 0 && width - controlWidth < 96
    let editorWidth = max(0, stacked ? width : width - controlWidth)
    let measured = max(minimumEditorHeight, editor.contentSizeThatFits(width: editorWidth).height)
    let padding = usesPill ? Theme.Spacing.small - Theme.Spacing.tiny : 0
    let line = max(usesPill ? ComposerPillMetrics.row : 0, measured + 2 * padding)
    let available = max(0, width - left.width - leadingGap)
    let controls = stacked ? trailing.contentSizeThatFits(width: available) : right
    let height =
      stacked
      ? line + spacing + max(left.height, controls.height) : max(line, left.height, controls.height)
    if let rect {
      let rtl = isLayoutRightToLeft
      let offset = stacked ? 0 : (rtl ? right.width + trailingGap : left.width + leadingGap)
      let editorY = stacked ? 0 : height - line
      let endWidth = min(available, controls.width)
      let rowHeight = max(
        left.height, controls.height, usesPill && !stacked ? ComposerPillMetrics.row : 0)
      let center = rect.maxY - rowHeight / 2
      leading.place(
        in: CGRect(
          x: rtl ? rect.maxX - left.width : rect.minX, y: center - left.height / 2,
          width: left.width, height: left.height))
      trailing.place(
        in: CGRect(
          x: rtl ? rect.minX : rect.maxX - endWidth, y: center - controls.height / 2,
          width: endWidth, height: controls.height))
      editor.place(
        in: CGRect(
          x: rect.minX + offset, y: rect.minY + editorY + (line - measured) / 2,
          width: editorWidth, height: measured))
    }
    return CGSize(width: width, height: height)
  }
}

struct ComposerFooter {
  let state: ComposerViewState
  let actions: ComposerActions
  let isEditable: Bool
  let showsContextDetails: Bool
  var startCard = false

  private var tray: ComposerTrayView {
    ComposerTrayView(
      tray: state.tray ?? ComposerTray(), context: state.context, actions: actions.extras,
      showsContextDetails: showsContextDetails)
  }

  /// A host the user can still choose (a new session); a locked one is in the context line.
  private var choosableHosts: ComposerHosts? {
    guard let hosts = state.hosts, !hosts.isLocked else { return nil }
    return hosts
  }

  private var indicators: ComposerTaskIndicators { state.tray?.indicators ?? .init() }

  private var hasLeading: Bool {
    choosableHosts != nil || !indicators.isEmpty
      || ((state.tray != nil || state.context != nil) && tray.hasLeadingItems)
  }

  /// How narrow where it runs may get before the row splits in two.
  static let shortestLeadingWidth: CGFloat = 140

  func makeView(in context: NativeViewContext) -> ComposerStatus {
    let status = ComposerStatus(.footer)
    update(status, in: context)
    return status
  }

  func update(_ status: ComposerStatus, in context: NativeViewContext) {
    status.apply(
      state, actions: actions, in: context, isEditable: isEditable, details: showsContextDetails
    ) {
      let row = row(status, in: context)
      return context.composerFillsWindow
        ? NativeStack(spacing: Theme.Spacing.small, views: [contentDivider(), row]) : row
    }
  }

  private func row(_ status: ComposerStatus, in context: NativeViewContext) -> NativeView {
    if startCard { return startControls(status, in: context) }
    let actions = status.menus.forwarded
    let leading = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if let hosts = choosableHosts {
      leading.append(
        HostChip(hosts: hosts, actions: actions.extras, showsName: false).makeView(in: context))
    }
    if tray.hasLeadingItems {
      leading.append(tray.leadingItems(status, in: context), share: 1)
    }
    if !indicators.isEmpty {
      leading.append(status.indicators)
    }
    let trailing = FlowLayout(spacing: Theme.Spacing.small)
    if actions.extras.isPlanOn, state.purpose == .session {
      trailing.addSubview(PlanModeBadge(exit: actions.extras.togglePlan).makeView(in: context))
    }
    if state.configuration != nil { trailing.addSubview(status.model) }
    if state.approvalModes != nil { trailing.addSubview(status.approvals) }
    if state.tray?.contextFraction != nil { trailing.addSubview(status.usage) }
    let footer = NativeStack(insets: .init(horizontal: Theme.Spacing.small, vertical: 0))
    if hasLeading {
      var minimum = Self.shortestLeadingWidth
      if !indicators.isEmpty {
        // Keep the indicators visible while the host and directory labels give up space.
        let fixed = status.indicators.contentSizeThatFits().width
        minimum =
          tray.hasLeadingItems || choosableHosts != nil
          ? minimum + leading.spacing + fixed : max(minimum, fixed)
      }
      footer.append(
        ContentPair(
          leading.named("composer-tray"), trailing,
          minimumLeading: minimum, spacing: Theme.Spacing.small))
    } else {
      footer.alignment = .end
      footer.append(trailing)
    }
    return footer.named("composer-footer")
  }

  private func startControls(_ status: ComposerStatus, in context: NativeViewContext) -> NativeView
  {
    let leading = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if let hosts = choosableHosts, !showsContextDetails {
      leading.append(
        HostChip(hosts: hosts, actions: status.menus.forwarded.extras).makeView(in: context))
    } else if tray.hasLeadingItems {
      leading.append(tray.leadingItems(status, in: context))
    }
    if state.approvalModes != nil { leading.append(status.approvals) }
    leading.identify("composer-tray")
    let width = leading.contentSizeThatFits().width
    return ContentPair(
      leading, status.model, minimumLeading: width, spacing: Theme.Spacing.small
    ).named("composer-footer")
  }
}

struct PlanModeBadge {
  let exit: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentCaption("Plan mode", symbol: "doc.text", in: context, color: .primaryText)
    label.explain("The agent plans and asks before making changes")
    let badge = ContentMenuHost(label) { _ in
      guard let exit else { return [] }
      return [.action(.init(title: "Exit Plan mode", run: exit))]
    }
    #if os(macOS)
      badge.setAccessibilityElement(true)
      badge.setAccessibilityRole(.group)
    #else
      badge.isAccessibilityElement = true
    #endif
    badge.describeContent("Plan mode")
    return badge.named("composer-plan-mode")
  }
}

final class ComposerCardSurface: NativeSlot {
  let card = NativeStack(spacing: Theme.Spacing.small)
  private let background = ThemeBackdrop(.glass(), in: .init())
  private let hud = NativeSlot(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = card
    addSubview(hud)
    #if os(macOS)
      wantsLayer = true
    #else
      hud.isUserInteractionEnabled = false
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configureSpacing(
    _ context: NativeViewContext, cli: Bool, startCard: Bool, collapsed: Bool
  ) {
    let touch = context.composerLayoutStyle == .touch
    if cli {
      card.insets = .init(
        horizontal: 0, vertical: touch ? ComposerBarMetrics.outerPadding : CLIMetrics.bandPadding)
    } else if startCard {
      card.insets = .init(
        top: Theme.Spacing.medium, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        trailing: Theme.Spacing.medium)
    } else if touch {
      card.insets =
        collapsed
        ? .init(
          horizontal: ComposerBarMetrics.collapsedHorizontalPadding,
          vertical: ComposerBarMetrics.collapsedVerticalPadding) : ComposerBarMetrics.openPadding
    } else {
      card.insets = .init(ComposerPillMetrics.padding)
    }
    card.spacing = collapsed || context.usesPhonePortraitComposer ? 0 : Theme.Spacing.small
  }

  func configure(
    in context: NativeViewContext, cli: Bool, startCard: Bool = false, collapsed: Bool,
    targeted: Bool,
    edit: ComposerEditing.Edit
  ) {
    let shell = edit.shell != nil && !cli
    let fills = context.composerFillsWindow
    configureSpacing(context, cli: cli, startCard: startCard, collapsed: collapsed)
    let radius: CGFloat =
      cli || fills ? 0 : (startCard ? Theme.Radius.large : Theme.Radius.composer)
    let style: ThemeBackdrop.Style =
      cli ? .card(tint: .system(context.cliPalette.composerBand.color)) : .glass()
    if fills && !cli {
      if card.backdrop != nil { card.backdrop = nil }
    } else if startCard && !cli {
      #if os(macOS)
        if let surface = card.backdrop as? NewSessionSurface {
          surface.configure(in: context, focused: edit.focused)
        } else {
          card.backdrop = NewSessionSurface(.prompt, in: context, focused: edit.focused)
        }
      #else
        background.configure(.card(), in: context, radius: radius)
        card.backdrop = background
      #endif
    } else {
      background.configure(style, in: context, radius: radius)
      if card.backdrop !== background { card.backdrop = background }
    }
    #if os(macOS)
      guard let layer else { return }
    #endif
    layer.cornerRadius = radius
    layer.cornerCurve = .continuous
    let stroke: ThemeColor = shell ? .accent : (targeted ? Theme.focus : .border)
    layer.borderColor = stroke.resolve(in: context).cgColor
    let fallback = context.flattensGlass || context.accessibilityReduceTransparency
    layer.borderWidth =
      shell || targeted ? 1.5 : (!startCard && !fills && !cli && edit.focused ? 1 : 0)
    layer.shadowColor = NativeColor.black.cgColor
    layer.shadowRadius = 10
    layer.shadowOffset = .init(width: 0, height: 3)
    if startCard && !cli {
      layer.shadowColor =
        (context.isDark ? NativeColor.black : ThemeColor.accent.resolve(in: context)).cgColor
      layer.shadowRadius = context.isDark ? 8 : 18
      layer.shadowOpacity =
        context.isDark ? (edit.focused ? 0.42 : 0.34) : (edit.focused ? 0.16 : 0.12)
    } else {
      layer.shadowOpacity = fallback && !fills && !cli ? (context.isDark ? 0.3 : 0.08) : 0
    }
    hud.content = edit.mode.map { ApprovalModeHUD(option: $0).makeView(in: context) }
  }

  override func arrange(in rect: CGRect) {
    card.place(in: rect)
    guard hud.content != nil else { return }
    let size = hud.contentSizeThatFits(width: rect.width)
    hud.place(
      in: CGRect(
        x: rect.midX - size.width / 2, y: rect.minY - Theme.Spacing.extraLarge,
        width: size.width, height: size.height))
  }
}
