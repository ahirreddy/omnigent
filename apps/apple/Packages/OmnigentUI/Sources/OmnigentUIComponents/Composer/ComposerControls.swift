import Accessibility
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct HostChip {
  let hosts: ComposerHosts
  let actions: ComposerExtraActions
  var showsName = true
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let (selected, online) = (hosts.selected, hosts.selected?.isOnline == true)
    let desc = "Host, \(selected?.name ?? "none"), \(online ? "online" : "offline")"
    let icon = contentIcon(selected?.kind == .cloud ? "cloud" : "laptopcomputer", size: 14)
    let line = hRow(Gap.extraSmall, [icon])
    if showsName, !hosts.isLocked, let name = selected?.name {
      let label = ctx.muted(name, lines: 1)
      line.append(
        label, fixed: min(Theme.Control.serverNameWidth, label.contentSizeThatFits().width))
    }
    let dotTint: NativeColor = online ? ctx.tint(Theme.success) : .secondaryText
    line.append(contentIcon(online ? "circle.fill" : "circle", size: 6, color: dotTint))
    let trigger = contentMenu(desc, symbol: nil, in: ctx) { entries(in: ctx) }
    trigger.isEnabled = ctx.isEnabled && !hosts.isLocked && actions.selectHost != nil
    let suffix = hosts.isLocked ? ". The host can't change once the session starts" : ""
    return ComposerMenuFace(
      line, trigger: trigger.composerMeta(id: "composer-host", help: desc + suffix))
  }
  private func entries(in ctx: NativeViewContext) -> [TabMenuEntry] {
    func items(_ list: [ComposerHost]) -> [TabMenuEntry] {
      list.map { host in
        .item(host.name, symbol: host.id == hosts.selectedID ? "checkmark" : nil) {
          actions.selectHost?(host)
        }
      }
    }
    let cloud = items(hosts.hosts.filter { $0.kind == .cloud && $0.isOnline })
    let machines = items(hosts.hosts.filter { $0.kind == .machine && $0.isOnline })
    let offline = items(hosts.hosts.filter { !$0.isOnline })
    var out = cloud + (!cloud.isEmpty && !machines.isEmpty ? [.divider] : []) + machines
    if !offline.isEmpty { out.append(.submenu("Offline hosts (\(offline.count))", offline)) }
    if let connect = actions.connectHost {
      let manage = ctx.remoteHostProviderSource != nil
      if !out.isEmpty { out.append(.divider) }
      let title = manage ? "Manage Hosts…" : "Connect new host…"
      out.append(.item(title, symbol: manage ? "server.rack" : "plus", run: connect))
    }
    return out
  }
}
struct ComposerTrayView {
  let tray: ComposerTray
  let context: ExecutionContext?
  let actions: ComposerExtraActions
  var purpose: ComposerPurpose = .session
  var showsContextDetails = false
  var hasLeadingItems: Bool {
    context != nil || tray.directory != nil || tray.branch != nil || tray.pullRequest != nil
  }
  func update(_ status: ComposerStatus, in ctx: NativeViewContext) {
    status.apply(
      ComposerViewState(tray: tray, purpose: purpose, context: context),
      actions: .init(send: {}, extras: actions),
      in: ctx, isEditable: ctx.isEnabled, details: showsContextDetails
    ) { row(status, in: ctx) }
  }
  private func row(_ status: ComposerStatus, in ctx: NativeViewContext) -> NativeView {
    let row = hRow(Gap.small)
    row.appendSpace()
    var modes: [NativeView] = []
    if tray.indicators.goal != nil { modes.append(status.goal) }
    if actions.isPlanOn, purpose == .session {
      modes.append(Self.planModeBadge(toggle: actions.togglePlan, in: ctx))
    }
    if !modes.isEmpty {
      row.append(chip(hRow(Gap.small, modes), in: ctx))
    }
    if tray.contextFraction != nil { row.append(chip(status.usage, in: ctx)) }
    return row.named("composer-tray")
  }
  static func planModeBadge(toggle: (@MainActor () -> Void)?, in ctx: NativeViewContext) -> NativeView {
    let cap = ctx.note("Plan mode", "doc.text", color: .primaryText)
    cap.explain("The agent plans and asks before making changes")
    let badge = ContentMenuHost(cap) { _ in
      toggle.map { [.item("Exit Plan mode", run: $0)] } ?? []
    }
    badge.configureAccessibility(
      id: "composer-plan-mode", label: "Plan mode", role: .group, isElement: true)
    return badge
  }
  private func chip(_ body: NativeView, in ctx: NativeViewContext) -> NativeView {
    hRow(0, insets: .edges(Gap.small, Gap.extraSmall), [body]).backdropGlass(ctx, radius: 16)
  }
  func leadingItems(_ status: ComposerStatus, in ctx: NativeViewContext) -> NativeView {
    let row = hRow(Gap.medium)
    if let context {
      let view = ExecutionContextRow(
        context: context, bindings: status.menus, isPresented: showsContextDetails)
      row.append(view.makeView(in: ctx), share: 1, hugs: true)
    }
    if let dir = tray.directory, context == nil {
      let name = URL(filePath: dir).lastPathComponent
      let item = ctx.note(name, "folder").composerMeta(
        id: "composer-directory", label: "Folder, \(name)", help: dir)
      row.append(item, share: 1, hugs: true)
    }
    if let branch = tray.branch, context?.branch == nil {
      let item = ctx.note(branch, "arrow.triangle.branch").composerMeta(
        label: "Branch, \(branch)", help: "Branch: \(branch)")
      row.append(item, share: 1, hugs: true)
    }
    if tray.pullRequest != nil { row.append(status.requests) }
    return row
  }
  static func contextUsage(
    _ fraction: Double, tokens: ContextTokens?, showsPercent: Bool, in ctx: NativeViewContext
  ) -> NativeView {
    let pct = Int((fraction * 100).rounded())
    let tint: NativeColor = fraction > 0.85 ? ctx.tint(Theme.warning) : .secondaryText
    let text =
      showsPercent ? ctx.text("\(pct)% context", style: .caption1, color: tint, lines: 1) : nil
    let ring = ProgressRing(fraction: fraction, size: 13, warnsNearFull: true).makeView(in: ctx)
    let row = hRow(Gap.extraSmall, [ring, text])
    row.configureAccessibility(isElement: true)
    #if os(macOS)
      row.setAccessibilityRole(.progressIndicator)
      row.setAccessibilityValue(pct)
      row.setAccessibilityMinValue(0)
      row.setAccessibilityMaxValue(100)
    #endif
    return row.composerMeta(
      id: "composer-context-usage", label: "Context used, \(pct) percent",
      help: contextHelp(fraction, tokens: tokens))
  }
  static func contextHelp(_ fraction: Double, tokens: ContextTokens?) -> String {
    let pct = "\(Int((fraction * 100).rounded()))% context used"
    guard let tokens else { return pct }
    let fmt = IntegerFormatStyle<Int>.number.notation(.compactName).precision(
      .fractionLength(0...1)
    ).locale(Locale(identifier: "en_US"))
    return "\(pct) \u{00B7} \(tokens.used.formatted(fmt)) / \(tokens.window.formatted(fmt)) tokens"
  }
}
final class ComposerInputButtons {
  private let (group, approval, menus) = (NativeSlot(), NativeSlot(), ComposerMenuBindings())
  private var (addEntries, layout): ((() -> [TabMenuEntry])?, Layout?) = (nil, nil)
  let (lower, startFooter) = (NativeSlot(), NativeSlot())
  private struct Layout: Equatable {
    let (style, configuration, hosts, options, palette):
      (
        ComposerBarStyle, ComposerConfiguration?, ComposerHosts?, ComposerMenuBindings.Options?,
        CLIPalette?
      )
    let hasAdd, hasApproval, editable, collapsed, startCard: Bool
  }
  func apply(
    _ rules: ComposerSendRules, to pill: ComposerPillLayout, editing: ComposerEditing, folded: Bool,
    active: Bool
  ) {
    let (ctx, cli, state) = (editing.context, editing.input.isCLI, editing.state)
    let touch = ctx.composerLayoutStyle == .touch
    let single = folded && !ctx.usesPhonePortraitComposer
    let expanded = touch && !single && !cli
    if touch || !cli {
      let actions = inputActions(rules, editing: editing, pill: !touch, collapsed: single || cli)
      group.reuse { ComposerActionGroupView() }.update(actions, environment: ctx)
    }
    let modes = touch ? approvals(editing: editing, collapsed: !expanded) : nil
    if let modes {
      approval.mount(modes, in: ctx.setting(\.isEnabled, editing.isEditable && modes.select != nil))
    } else {
      approval.content = nil
    }
    menus.update(editing.actions)
    let add = makeAddEntries(rules, editing: editing)
    (addEntries, pill.trailing.isHidden) = (add, cli && !touch && !active)
    let next = Layout(
      style: ComposerBarStyle(ctx), configuration: expanded ? state.configuration : nil,
      hosts: expanded ? state.hosts : nil, options: expanded ? .init(editing.actions) : nil,
      palette: cli ? ctx.cliPalette : nil, hasAdd: add != nil, hasApproval: modes != nil,
      editable: editing.isEditable, collapsed: single, startCard: editing.input.isStartCard)
    guard next != layout else { return }
    layout = next
    (pill.leading.content, pill.trailing.content) = (nil, nil)
    (lower.content, lower.isHidden) = (nil, !expanded && !next.startCard)
    if next.startCard {
      let row = hRow(Gap.small, alignment: .end)
      if next.hasAdd {
        row.append(SizedContent(addButton(in: ctx), height: ComposerPillMetrics.button))
      }
      row.append(startFooter, share: 1)
      row.append(group)
      lower.content = row.named("new-session-actions")
    } else if expanded {
      lower.content = expandedRow(next, in: ctx)
    } else {
      placeControls(next, in: pill, ctx: ctx)
    }
  }
  private func makeAddEntries(_ rules: ComposerSendRules, editing: ComposerEditing)
    -> (() -> [TabMenuEntry])?
  {
    let (state, ext, ctx) = (editing.state, editing.actions.extras, editing.context)
    let attaches = state.acceptsAttachments && editing.actions.addAttachments != nil
    let offersQueue =
      state.isRunning && state.canQueueWhileRunning && rules.intent != .send
      && (ext.submitToHarness != nil || ext.queueDraft != nil)
    let hasSession =
      ext.newSideChat != nil || ext.setGoal != nil || ext.togglePlan != nil
      || ext.runWorkflow != nil
    guard attaches || hasSession || offersQueue else { return nil }
    let canAttach = attaches && editing.canAttach
    let queueOK = rules.blockedReason(for: .queue) == nil
    return { [weak editing] in
      guard let editing else { return [] }
      let lead: [TabMenuEntry] =
        offersQueue
        ? [
          .item("Queue after this turn", symbol: "text.append", enabled: queueOK) {
            editing.perform(.queue)
          }, .divider,
        ] : []
      let attach: [TabMenuEntry] = [
        .item("Files and images…", symbol: "paperclip", enabled: canAttach) {
          editing.importing.value = true
        },
        .item("Photos…", symbol: "photo.on.rectangle", enabled: canAttach) {
          editing.pickingPhotos.value = true
        },
        .item("Paste", symbol: "doc.on.clipboard", enabled: canAttach) {
          #if os(macOS)
            _ = PasteboardImages.handlePaste(
              from: .general, paste: editing.load, pasteText: { _ in false })
          #else
            editing.load(UIPasteboard.general.itemProviders)
          #endif
        },
      ]
      let session: [TabMenuEntry] = [
        ext.newSideChat.map {
          .item("Start a new side chat", symbol: "bubble.left.and.bubble.right", run: $0)
        }, ext.setGoal.map { .item("Goal", symbol: "target", run: $0) },
        ext.togglePlan.map {
          .item("Plan", symbol: ext.isPlanOn ? "checkmark" : "checklist", run: $0)
        },
        ext.runWorkflow.map { src in
          .item("Run a workflow…", symbol: "flowchart", id: "composer-run-workflow") {
            ctx.presentSheet(
              "Run a workflow", size: .init(width: 560, height: 520), showsDone: false
            ) { RunWorkflowSheet(source: src, close: $0.dismiss).makeView(in: $0) }
          }
        },
      ].compactMap(\.self)
      return lead + attach + (session.isEmpty ? [] : [.divider] + session)
    }
  }
  private func approvals(editing: ComposerEditing, collapsed: Bool) -> NativeApprovalMenu? {
    let (ctx, state) = (editing.context, editing.state)
    guard let modes = state.approvalModes else { return nil }
    let full = modes.selected?.risk == .fullAccess
    if ctx.showsApprovalsInSessionToolbar && !(ctx.usesPhonePortraitComposer && full) { return nil }
    let compact = collapsed || ctx.usesPhonePortraitComposer || ctx.layoutWidth == .compact
    return NativeApprovalMenu(
      modes: modes, style: .touch(compact: compact),
      select: editing.actions.extras.selectApprovalMode)
  }
  private func inputActions(
    _ rules: ComposerSendRules, editing: ComposerEditing, pill: Bool, collapsed: Bool
  ) -> ComposerActionGroup {
    let (ctx, state, intent) = (editing.context, editing.state, rules.intent)
    let (style, startCard) = (ctx.composerLayoutStyle, editing.input.isStartCard)
    let dictate: ComposerEditorActions.ButtonSpec = (
      .dictate(listening: composerIsDictating), false, editing.dictate
    )
    let expand: ComposerEditorActions.ButtonSpec? =
      (!collapsed && ctx.layoutWidth == .regular) || pill
      ? (.expand(expanded: editing.expanded.value), pill, { @MainActor in editing.expanded.value.toggle() })
      : nil
    let chord: ComposerEditorActions.SendChord? =
      pill && ctx.composerFillsWindow
      ? (state.submitWithCommandReturn ? .commandEnter : .enter) : nil
    let editor = ComposerEditorActions(
      dictate: dictate, expand: expand, dictateEnabled: editing.isEditable,
      beforeSend: !pill || startCard, spacing: collapsed ? Gap.tiny : Gap.extraSmall,
      sendChord: chord)
    let send =
      style == .card || !state.isRunning || rules.hasContent
      ? sendFace(
        intent, rules: rules, state: state, approveOwns: ctx.commandReturnOwner == .approve) : nil
    let stop =
      state.isRunning
      ? ComposerActionFace(
        kind: .stop, title: "Stop", help: style == .touch ? "Stop" : "Stop (Esc)",
        hint: "Stops the agent's current turn", busy: state.isStopping,
        enabled: editing.actions.interrupt != nil && !state.isStopping) : nil
    return ComposerActionGroup(
      stop: stop, send: send, caption: style == .card && state.isRunning ? intent.label : nil,
      perform: editing.perform, interrupt: editing.actions.interrupt, editor: editor)
  }
  private func sendFace(
    _ intent: ComposerSendIntent, rules: ComposerSendRules, state: ComposerViewState,
    approveOwns: Bool
  ) -> ComposerActionFace {
    let (blocked, title) = (rules.blockedReason(for: intent), rules.title(for: intent))
    let alt = rules.alternative.map {
      ComposerActionFace.Alternative(
        intent: $0, title: $0.label ?? rules.title(for: $0),
        enabled: rules.blockedReason(for: $0) == nil)
    }
    var help = blocked ?? (intent.label ?? title)
    if blocked == nil, let other = alt?.intent.label {
      help += ". Option-Command-Return: \(other)."
    }
    if approveOwns { help += " Command-Return approves the request." }
    return ComposerActionFace(
      kind: .submit(intent), title: title, help: help, value: blocked,
      busy: state.delivery == .sending && blocked != nil, enabled: blocked == nil, alternative: alt)
  }
  private func placeControls(_ next: Layout, in pill: ComposerPillLayout, ctx: NativeViewContext) {
    let touch = next.style.layout == .touch
    if !touch && next.palette == nil {
      if next.hasAdd { pill.leading.content = addButton(in: ctx) }
      pill.trailing.content = group
      return
    }
    let line = hRow(Gap.tiny)
    if let palette = next.palette {
      pill.leading.content = ctx.cliMarker("›", color: palette.prompt)
      if next.hasAdd { line.append(addButton(in: ctx)) }
    } else if next.hasAdd {
      pill.leading.content = addButton(in: ctx)
    }
    if next.hasApproval { line.append(approval) }
    if touch { line.append(group) }
    pill.trailing.content = line
  }
  private func addButton(in ctx: NativeViewContext) -> NativeView {
    contentMenu("Add", symbol: "plus", in: ctx) { [weak self] in self?.addEntries?() ?? [] }
      .composerMeta(id: "composer-add", help: "Add files, images and more")
  }
  private func expandedRow(_ layout: Layout, in ctx: NativeViewContext) -> NativeView {
    let row = hRow(Gap.extraSmall)
    let (portrait, compact) = (ctx.usesPhonePortraitComposer, ctx.layoutWidth == .compact)
    let actions = menus.forwarded
    let config =
      ctx.showsModelInSessionToolbar
      ? nil
      : layout.configuration.map {
        ConfigurationMenu(configuration: $0, actions: actions, isCompact: compact)
          .makeView(in: ctx.setting(\.isEnabled, layout.editable))
      }
    if layout.hasAdd { row.append(addButton(in: ctx)) }
    if portrait, let config { row.append(config, share: 1) }
    if let hosts = layout.hosts, !hosts.isLocked {
      let chip = HostChip(hosts: hosts, actions: actions.extras, showsName: !portrait && !compact)
      row.append(chip.makeView(in: ctx))
    }
    if layout.hasApproval { row.append(approval) }
    if !portrait, let config {
      row.append(config, share: 1)
    } else if config == nil {
      row.appendSpace()
    }
    row.append(group)
    return row
  }
}
struct ComposerSendRules {
  let state: ComposerViewState
  let draft: String
  let canQueue: Bool
  var layout: ComposerLayoutStyle = .platformDefault
  private var offersQueue: Bool { canQueue && (!state.isRunning || state.canQueueWhileRunning) }
  private var firstContentScalar: Unicode.Scalar? {
    draft.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) }
  }
  var intent: ComposerSendIntent {
    let regular = ComposerSendIntent.resolve(
      isRunning: state.isRunning, canSteer: state.canSteer, hasQueue: !state.queue.isEmpty,
      canQueue: offersQueue, prefersSteer: state.prefersSteer)
    guard regular != .send else { return .send }
    if state.attachments.isEmpty, state.mentions.isEmpty {
      let pat = #"^/[A-Za-z0-9][\w:-]*(\s|$)"#
      let nativeSlash =
        state.configuration?.harness?.hasSuffix("-native") == true && firstContentScalar == "/"
        && draft.trimmed.range(of: pat, options: .regularExpression) != nil
      if state.shellHint != nil || nativeSlash
        || ComposerTokens.command(in: draft, commands: state.slashCommands) != nil
      {
        return .send
      }
    }
    return regular
  }
  var alternative: ComposerSendIntent? {
    intent.alternative(canSteer: state.canSteer, canQueue: offersQueue)
  }
  var sendBlockedReason: String? {
    if let reason = state.availability.reason { return reason }
    if state.quickAnswer != nil { return "Close the quick answer to send." }
    if let refusal = state.shellHint?.refusal { return refusal }
    switch state.delivery {
    case .sending:
      if state.purpose == .start { return "Starting session" }
      if state.isRunning || !canQueue || !hasContent { return "Sending" }
    case .uncertain: return "Check the conversation before sending again."
    case .idle, .failed: break
    }
    if state.attachments.contains(where: { $0.state.failureMessage != nil }) {
      return "Resolve the attachments that failed."
    }
    if state.attachments.contains(where: { if case .uploading = $0.state { true } else { false } })
    {
      return "Waiting for attachments to upload."
    }
    let empty =
      !state.sendsWithoutText && firstContentScalar == nil && state.attachments.isEmpty
      && state.mentions.isEmpty && state.quotes.isEmpty
    return empty
      ? (state.purpose == .start ? "Enter a message to get started" : "Type a message.") : nil
  }
  func blockedReason(for intent: ComposerSendIntent) -> String? {
    let note = "This harness hasn't reported support for queued follow-ups."
    return sendBlockedReason
      ?? (state.isRunning && intent == .queue && !state.canQueueWhileRunning ? note : nil)
  }
  var hasContent: Bool {
    state.sendsWithoutText || !draft.isEmpty || !state.attachments.isEmpty
      || !state.mentions.isEmpty || !state.quotes.isEmpty
  }
  var placeholder: String { prompts.full }
  var prompts: (full: String, compact: String?) {
    if let status = state.statusPlaceholder { return (status, nil) }
    if state.purpose == .session, let reason = state.availability.reason { return (reason, nil) }
    guard state.placeholder == ComposerViewState().placeholder else {
      return (state.placeholder, nil)
    }
    let lead =
      switch state.isRunning ? intent : .send {
      case .steer: "Steer the agent"
      case .queue: "Send a follow-up (queued)"
      case .send: "Send a message"
      }
    let compact = lead + "\u{2026}"
    guard layout != .touch else { return (compact, nil) }
    return ("\(lead) \u{2014} \(keyHints)" + (state.isRunning ? ", Esc to stop" : ""), compact)
  }
  private var keyHints: String {
    let send = state.submitWithCommandReturn ? "\u{2318}\u{21B5}" : "\u{21B5}"
    let primary = "\(send) to \(Self.verb(intent))"
    if let alt = alternative { return "\(primary), \u{2325}\u{2318}\u{21B5} to \(Self.verb(alt))" }
    guard intent == .send else { return primary }
    let newline = state.submitWithCommandReturn ? "\u{21B5}" : "\u{21E7}\u{21B5}"
    return "\(primary), \(newline) for a new line"
  }
  private static func verb(_ intent: ComposerSendIntent) -> String {
    intent == .send ? "send" : (intent == .steer ? "send now" : "queue for later")
  }
  func title(for intent: ComposerSendIntent) -> String {
    switch intent {
    case .send: state.purpose == .start ? "Start session" : "Send"
    case .steer: "Send now and steer"
    case .queue: canQueue ? "Queue after this turn" : "Send after this turn"
    }
  }
}
extension DeliveryState {
  func acceptsSend(canQueue: Bool) -> Bool {
    switch self {
    case .idle, .failed: true
    case .sending: canQueue
    case .uncertain: false
    }
  }
}
@MainActor func composerCommandNotice(
  _ text: String, dismiss: (@MainActor () -> Void)?, in ctx: NativeViewContext
) -> NativeView {
  let close = dismiss.map {
    ctx.button(
      "Dismiss", symbol: "xmark", iconOnly: true, id: "composer-command-notice-dismiss", action: $0)
  }
  let body = contentLabel(text, font: Theme.codeFont, selectable: true)
  return NativeStack.spread(body, [close], insets: .init(Gap.medium), alignment: .start)
    .backdropCard(ctx).named("composer-command-notice")
}
@MainActor func composerConnectionNotice(
  _ notice: ComposerConnectionNotice?, reconnect: (@MainActor () -> Void)?,
  in ctx: NativeViewContext
) -> NativeView? {
  guard let notice else { return nil }
  let color: NativeColor = notice.isFailure ? ctx.tint(Theme.failure) : .secondaryText
  let icon =
    notice.isOffline || notice.isFailure
    ? contentIcon("wifi.slash", size: 14, color: color) : inspectorSpinner(compact: true)
  let label = ctx.text(notice.message, style: .callout, color: color, lines: 2)
  let retry = reconnect.map { action -> ContentAction in
    let button = ctx.button("Reconnect", id: "composer-reconnect", action: action)
    #if os(macOS)
      button.refusesFirstResponder = true
    #endif
    return button
  }
  return NativeStack.iconRow(
    icon, label, trailing: [retry], spacing: Gap.small, insets: .edges(Gap.medium, 0),
    alignment: .center
  ).named("composer-connection")
}
@MainActor func composerShellHint(_ hint: ComposerShellHint, in ctx: NativeViewContext)
  -> NativeView
{
  let cap = ctx.note(hint.text, "terminal", color: ctx.controlAccent)
  let line = NativeStack(insets: .edges(Gap.medium, 0), views: [cap])
  line.attachmentDidChange = { if $0 { AccessibilityNotification.Announcement(hint.text).post() } }
  return line.named("composer-shell-mode-indicator")
}
@MainActor func readOnlyComposerBar(
  reason: String?, isCLI: Bool = false, fork: (@MainActor () -> Void)? = nil,
  in ctx: NativeViewContext
) -> NativeView {
  let text = reason ?? ctx.locale.loc("This session is read-only.")
  let cliPoints = isCLI ? CLIFontSize(ctx).points : nil
  let font = cliPoints.map { NativeFont.monospaced(size: $0) } ?? ctx.font(.footnote)
  let color = isCLI ? ctx.cliPalette.placeholder.color : NativeColor.secondaryText
  let para = NSMutableParagraphStyle()
  (para.lineSpacing, para.alignment) = ((cliPoints ?? 0) * CLIFontSize.lineSpacingRatio, .center)
  let message = NativeLabel("", lines: 0)
  message.attributedText = NSAttributedString(
    string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
  let lock = NativeIcon(symbol: "lock", tintColor: color)
  lock.hideControlCellAccessibility()
  let row = hRow(Gap.extraSmall)
  row.append(lock, fixed: ceil(font.pointSize))
  row.append(message)
  let content = vCol(Gap.extraSmall, alignment: .center, [row]).named("composer-read-only")
  if let fork {
    let button = forkToContinueButton(action: fork, in: ctx)
    content.append(button)
    content.configureAccessibility(role: .group, isElement: false)
    content.clearAccessibilityLabel()
    content.configureSemanticGroup()
    content.setAccessibleElements([message, button])
  } else {
    content.configureAccessibility(label: text, role: .staticText, isElement: true)
    content.setAccessibleElements([])
  }
  let band = NativeStack(insets: .edges(0, ComposerBarMetrics.outerPadding), views: [content])
  if isCLI { band.backdropCard(ctx, tint: .system(ctx.cliPalette.composerBand.color), radius: 0) }
  return band
}
@MainActor func unavailableComposerNotice(
  reason: String, fork: (@MainActor () -> Void)?, in ctx: NativeViewContext
) -> NativeView {
  let pad = ContentInsets(top: Gap.extraSmall, leading: Gap.small, trailing: Gap.small)
  return NativeStack.spread(
    ctx.note(reason, "lock", id: "composer-unavailable"),
    [fork.map { forkToContinueButton(action: $0, in: ctx) }], insets: pad)
}
@MainActor func forkToContinueButton(
  action: @escaping @MainActor () -> Void, in ctx: NativeViewContext
) -> NativeView {
  let title = ctx.locale.loc("Fork to continue")
  let btn = NativeButton(
    title, symbol: "arrow.triangle.branch", id: "composer-fork-to-continue", pressed: action)
  btn.applyCompactChrome()
  btn.isEnabled = ctx.isEnabled
  return btn
}
