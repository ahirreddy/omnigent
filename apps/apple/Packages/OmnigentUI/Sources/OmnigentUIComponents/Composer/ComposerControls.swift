import Accessibility
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct AddMenu {
  let canAttach: Bool
  let extras: ComposerExtraActions
  let chooseFiles: @MainActor () -> Void
  let choosePhotos: @MainActor () -> Void
  let paste: ([NSItemProvider]) -> Void
  var queue: (@MainActor () -> Void)?
  var queueEnabled = false
  static func makeView(in context: NativeViewContext, source: @escaping () -> Self?) -> NativeView {
    let trigger = contentMenu("Add", symbol: "plus", in: context) {
      source()?.entries(in: context) ?? []
    }
    trigger.explain("Add files, images and more")
    return trigger.named("composer-add")
  }
  private func entries(in context: NativeViewContext) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] =
      queue.map { run in
        [
          .action(
            .init(
              title: "Queue after this turn", symbol: "text.append", enabled: queueEnabled, run: run
            )), .divider,
        ]
      } ?? []
    entries += [
      .action(
        .init(title: "Files and images…", symbol: "paperclip", enabled: canAttach, run: chooseFiles)
      ),
      .action(
        .init(title: "Photos…", symbol: "photo.on.rectangle", enabled: canAttach, run: choosePhotos)
      ),
      .action(
        .init(title: "Paste", symbol: "doc.on.clipboard", enabled: canAttach) {
          ComposerPlatform.pasteFromGeneralPasteboard(paste)
        }),
    ]
    var session: [TabMenuEntry] = []
    if let run = extras.newSideChat {
      session.append(
        .action(
          .init(title: "Start a new side chat", symbol: "bubble.left.and.bubble.right", run: run)))
    }
    if let run = extras.setGoal {
      session.append(.action(.init(title: "Goal", symbol: "target", run: run)))
    }
    if let run = extras.togglePlan {
      session.append(
        .action(.init(title: "Plan", symbol: extras.isPlanOn ? "checkmark" : "checklist", run: run))
      )
    }
    if let source = extras.runWorkflow {
      session.append(
        .action(
          .init(title: "Run a workflow…", symbol: "flowchart", identifier: "composer-run-workflow")
          {
            context.presentSheet(
              "Run a workflow", size: .init(width: 560, height: 520), showsDone: false
            ) { RunWorkflowSheet(source: source, close: $0.dismiss).makeView(in: $0) }
          }))
    }
    return session.isEmpty ? entries : entries + [.divider] + session
  }
}
struct HostChip {
  let hosts: ComposerHosts
  let actions: ComposerExtraActions
  var showsName = true
  func makeView(in context: NativeViewContext) -> NativeView {
    let selected = hosts.selected
    let online = selected?.isOnline == true
    let description = "Host, \(selected?.name ?? "none"), \(online ? "online" : "offline")"
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    line.append(contentIcon(selected?.kind == .cloud ? "cloud" : "laptopcomputer", size: 14))
    if showsName, !hosts.isLocked, let name = selected?.name {
      let label = contentLabel(name, font: context.font(.callout), color: .secondaryText, lines: 1)
      line.append(
        label, fixed: min(Theme.Control.serverNameWidth, label.contentSizeThatFits().width))
    }
    line.append(
      contentIcon(
        online ? "circle.fill" : "circle", size: 6,
        color: online ? Theme.success.resolve(in: context) : .secondaryText))
    let trigger = contentMenu(description, symbol: nil, in: context) { entries(in: context) }
    trigger.isEnabled = context.isEnabled && !hosts.isLocked && actions.selectHost != nil
    trigger.explain(
      description + (hosts.isLocked ? ". The host can't change once the session starts" : ""))
    return ComposerMenuFace(line, trigger: trigger.named("composer-host"))
  }
  private func entries(in context: NativeViewContext) -> [TabMenuEntry] {
    func buttons(_ list: [ComposerHost]) -> [TabMenuEntry] {
      list.map { host in
        .action(
          .init(title: host.name, symbol: host.id == hosts.selectedID ? "checkmark" : nil) {
            actions.selectHost?(host)
          })
      }
    }
    let cloud = buttons(hosts.hosts.filter { $0.kind == .cloud && $0.isOnline })
    let machines = buttons(hosts.hosts.filter { $0.kind == .machine && $0.isOnline })
    let offline = buttons(hosts.hosts.filter { !$0.isOnline })
    var result = cloud + (!cloud.isEmpty && !machines.isEmpty ? [.divider] : []) + machines
    if !offline.isEmpty { result.append(.submenu("Offline hosts (\(offline.count))", offline)) }
    if let connect = actions.connectHost {
      let manage = context.remoteHostProviderSource != nil
      if !result.isEmpty { result.append(.divider) }
      result.append(
        .action(
          .init(
            title: manage ? "Manage Hosts…" : "Connect new host…",
            symbol: manage ? "server.rack" : "plus", run: connect)))
    }
    return result
  }
}
struct ComposerTrayView {
  let tray: ComposerTray
  let context: ExecutionContext?
  let actions: ComposerExtraActions
  var showsContextDetails = false
  var hasLeadingItems: Bool {
    context != nil || tray.directory != nil || tray.branch != nil || tray.pullRequest != nil
  }
  func makeView(in values: NativeViewContext) -> ComposerStatus {
    let status = ComposerStatus(.tray)
    update(status, in: values)
    return status
  }
  func update(_ status: ComposerStatus, in values: NativeViewContext) {
    status.apply(
      ComposerViewState(tray: tray, context: context), actions: .init(send: {}, extras: actions),
      in: values, isEditable: values.isEnabled, details: showsContextDetails
    ) { row(status, in: values) }
  }
  private func row(_ status: ComposerStatus, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if hasLeadingItems {
      row.append(chip(leadingItems(status, in: values), in: values), share: 1)
    } else {
      row.appendSpace()
    }
    if !tray.indicators.isEmpty { row.append(chip(status.indicators, in: values)) }
    if tray.contextFraction != nil { row.append(chip(status.usage, in: values)) }
    return row.named("composer-tray")
  }
  private func chip(_ content: NativeView, in values: NativeViewContext) -> NativeView {
    let chip = NativeStack(
      .horizontal,
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
      alignment: .center, views: [content])
    chip.backdrop = ThemeBackdrop(.glass(), in: values, radius: 16)
    return chip
  }
  func leadingItems(_ status: ComposerStatus, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if let context {
      row.append(
        ExecutionContextRow(
          context: context, bindings: status.menus, isPresented: showsContextDetails
        ).makeView(in: values), share: 1, hugs: true)
    }
    if let directory = tray.directory, context == nil {
      let name = URL(filePath: directory).lastPathComponent
      let label = contentCaption(name, symbol: "folder", in: values)
      label.explain(directory)
      label.describeContent("Folder, \(name)")
      row.append(label.named("composer-directory"), share: 1, hugs: true)
    }
    if let branch = tray.branch, context?.branch == nil {
      let label = contentCaption(branch, symbol: "arrow.triangle.branch", in: values)
      label.explain("Branch: \(branch)")
      label.describeContent("Branch, \(branch)")
      row.append(label, share: 1, hugs: true)
    }
    if tray.pullRequest != nil { row.append(status.requests) }
    return row
  }
  static func contextUsage(
    _ fraction: Double, tokens: ContextTokens?, showsPercent: Bool, in values: NativeViewContext
  ) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    row.append(ProgressRing(fraction: fraction, size: 13, warnsNearFull: true).makeView(in: values))
    let percent = Int((fraction * 100).rounded())
    if showsPercent {
      row.append(
        contentLabel(
          "\(percent)% context", font: values.font(.caption1),
          color: fraction > 0.85 ? Theme.warning.resolve(in: values) : .secondaryText, lines: 1))
    }
    row.configureAccessibility(isElement: true)
    ComposerPlatform.configureProgressValue(row, percent: percent)
    row.explain(contextHelp(fraction, tokens: tokens))
    row.describeContent("Context used, \(percent) percent")
    return row.named("composer-context-usage")
  }
  static func contextHelp(_ fraction: Double, tokens: ContextTokens?) -> String {
    let percent = "\(Int((fraction * 100).rounded()))% context used"
    guard let tokens else { return percent }
    let compact = IntegerFormatStyle<Int>.number.notation(.compactName).precision(
      .fractionLength(0...1)
    ).locale(Locale(identifier: "en_US"))
    return
      "\(percent) \u{00B7} \(tokens.used.formatted(compact)) / \(tokens.window.formatted(compact)) tokens"
  }
}
struct ComposerControlParts {
  let state: ComposerViewState
  let actions: ComposerActions
  let rules: ComposerSendRules
  let hasDraft: Bool
  let isEditable: Bool
  let canAttach: Bool
  let layout: ComposerLayoutStyle
  @NativeValue var isImporting: Bool
  @NativeValue var isPickingPhotos: Bool
  @NativeValue var isExpanded: Bool
  let loadProviders: ([NSItemProvider]) -> Void
  let perform: (ComposerSendIntent) -> Void
  var pillDictate: (@MainActor () -> Void)?
  var showsSendChord = false
  var addMenu: AddMenu? {
    let (attaches, extras) = (
      state.acceptsAttachments && actions.addAttachments != nil, actions.extras
    )
    let offersQueue =
      state.isRunning && state.canQueueWhileRunning && rules.intent != .send
      && (extras.submitToHarness != nil || extras.queueDraft != nil)
    guard
      attaches || extras.newSideChat != nil || extras.setGoal != nil || extras.togglePlan != nil
        || extras.runWorkflow != nil || offersQueue
    else { return nil }
    let queueAction: (@MainActor () -> Void)? = if offersQueue { { perform(.queue) } } else { nil }
    return AddMenu(
      canAttach: attaches && canAttach, extras: extras, chooseFiles: { isImporting = true },
      choosePhotos: { isPickingPhotos = true }, paste: loadProviders, queue: queueAction,
      queueEnabled: rules.blockedReason(for: .queue) == nil)
  }
  func approvals(in context: NativeViewContext, collapsed: Bool) -> NativeApprovalMenu? {
    guard let modes = state.approvalModes else { return nil }
    let fullAccess = modes.selected?.risk == .fullAccess
    if context.showsApprovalsInSessionToolbar && !(context.usesPhonePortraitComposer && fullAccess)
    {
      return nil
    }
    let compact = collapsed || context.usesPhonePortraitComposer || context.layoutWidth == .compact
    return NativeApprovalMenu(
      modes: modes, style: .touch(compact: compact), select: actions.extras.selectApprovalMode)
  }
  func inputActions(
    pill: Bool, collapsed: Bool, startCard: Bool = false, in context: NativeViewContext
  ) -> ComposerActionGroup {
    let showsExpand = !collapsed && context.layoutWidth == .regular
    let dictate = pillDictate.map {
      NativeComposerEditorButton(command: .dictate(listening: composerIsDictating), action: $0)
    }
    let expand: NativeComposerEditorButton? =
      showsExpand || pill
      ? .init(command: .expand(expanded: isExpanded), shortcutOnly: pill) { isExpanded.toggle() }
      : nil
    let editor = ComposerEditorActions(
      dictate: dictate, dictateEnabled: isEditable, expand: expand,
      sendChord: pill && showsSendChord
        ? (state.submitWithCommandReturn ? .commandEnter : .enter) : nil,
      beforeSend: !pill || startCard,
      spacing: collapsed ? Theme.Spacing.tiny : Theme.Spacing.extraSmall)
    return ComposerSendControls(
      state: state, rules: rules, hasDraft: hasDraft, perform: perform,
      interrupt: actions.interrupt, editor: editor
    ).group(in: context)
  }
}
final class ComposerInputButtons {
  private let (group, approval) = (NativeSlot(frame: .zero), NativeSlot(frame: .zero))
  private let menus = ComposerMenuBindings()
  private var (add, layout): (AddMenu?, Layout?) = (nil, nil)
  let (lower, startFooter) = (NativeSlot(frame: .zero), NativeSlot(frame: .zero))
  private struct Layout: Equatable {
    let style: ComposerBarStyle
    let configuration: ComposerConfiguration?
    let hosts: ComposerHosts?
    let options: ComposerMenuBindings.Options?
    let palette: CLIPalette?
    let hasAdd: Bool
    let hasApproval: Bool
    let editable: Bool
    let collapsed: Bool
    let startCard: Bool
  }
  func apply(
    _ parts: ComposerControlParts, to pill: ComposerPillLayout, editing: ComposerEditing,
    folded: Bool, active: Bool
  ) {
    let (context, cli, touch) = (editing.context, editing.input.isCLI, parts.layout == .touch)
    let single = folded && !context.usesPhonePortraitComposer
    let expanded = touch && !single && !cli
    if touch || !cli {
      group.mount(
        parts.inputActions(
          pill: !touch, collapsed: single || cli, startCard: editing.input.isStartCard, in: context),
        in: context)
    }
    let modes = touch ? parts.approvals(in: context, collapsed: !expanded) : nil
    if let modes {
      approval.mount(
        modes, in: context.setting(\.isEnabled, parts.isEditable && modes.select != nil))
    } else {
      approval.content = nil
    }
    menus.update(parts.actions)
    (add, pill.trailing.isHidden) = (parts.addMenu, cli && !touch && !active)
    let next = Layout(
      style: ComposerBarStyle(context), configuration: expanded ? parts.state.configuration : nil,
      hosts: expanded ? parts.state.hosts : nil, options: expanded ? .init(parts.actions) : nil,
      palette: cli ? context.cliPalette : nil, hasAdd: add != nil, hasApproval: modes != nil,
      editable: parts.isEditable, collapsed: single, startCard: editing.input.isStartCard)
    guard next != layout else { return }
    layout = next
    (pill.leading.content, pill.trailing.content, lower.content, lower.isHidden) = (
      nil, nil, nil, !expanded && !next.startCard
    )
    if next.startCard {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .end)
      if next.hasAdd {
        row.append(SizedContent(addButton(in: context), height: ComposerPillMetrics.button))
      }
      row.append(startFooter, share: 1)
      row.append(group)
      lower.content = row.named("new-session-actions")
    } else if expanded {
      lower.content = expandedRow(next, in: context)
    } else {
      placeControls(next, in: pill, context: context)
    }
  }
  private func placeControls(
    _ next: Layout, in pill: ComposerPillLayout, context: NativeViewContext
  ) {
    let touch = next.style.layout == .touch
    if !touch && next.palette == nil {
      if next.hasAdd { pill.leading.content = addButton(in: context) }
      pill.trailing.content = group
      return
    }
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.tiny)
    if let palette = next.palette {
      pill.leading.content = context.cliMarker("›", color: palette.prompt)
      if next.hasAdd { line.append(addButton(in: context)) }
    } else if next.hasAdd {
      pill.leading.content = addButton(in: context)
    }
    if next.hasApproval { line.append(approval) }
    if touch { line.append(group) }
    pill.trailing.content = line
  }
  private func addButton(in context: NativeViewContext) -> NativeView {
    AddMenu.makeView(in: context) { [weak self] in self?.add }
  }
  private func expandedRow(_ layout: Layout, in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    let (portrait, compact, actions) = (
      context.usesPhonePortraitComposer, context.layoutWidth == .compact, menus.forwarded
    )
    let configuration =
      context.showsModelInSessionToolbar
      ? nil
      : layout.configuration.map {
        ConfigurationMenu(configuration: $0, actions: actions, isCompact: compact).makeView(
          in: context.setting(\.isEnabled, layout.editable))
      }
    if layout.hasAdd { row.append(addButton(in: context)) }
    if portrait, let configuration { row.append(configuration, share: 1) }
    if let hosts = layout.hosts, !hosts.isLocked {
      row.append(
        HostChip(hosts: hosts, actions: actions.extras, showsName: !portrait && !compact).makeView(
          in: context))
    }
    if layout.hasApproval { row.append(approval) }
    if !portrait, let configuration {
      row.append(configuration, share: 1)
    } else if configuration == nil {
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
    if state.attachments.isEmpty, state.mentions.isEmpty, state.reviewComments.isEmpty {
      let nativeSlash =
        state.configuration?.harness?.hasSuffix("-native") == true && firstContentScalar == "/"
        && draft.trimmed.range(of: #"^/[A-Za-z0-9][\w:-]*(\s|$)"#, options: .regularExpression)
          != nil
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
    if !state.sendsWithoutText, firstContentScalar == nil, state.attachments.isEmpty,
      state.mentions.isEmpty, state.quotes.isEmpty, state.reviewComments.isEmpty
    {
      return state.purpose == .start ? "Enter a message to get started" : "Type a message."
    }
    return nil
  }
  func blockedReason(for intent: ComposerSendIntent) -> String? {
    sendBlockedReason
      ?? (state.isRunning && intent == .queue && !state.canQueueWhileRunning
        ? "This harness hasn't reported support for queued follow-ups." : nil)
  }
  var hasContent: Bool {
    state.sendsWithoutText || !draft.isEmpty || !state.attachments.isEmpty
      || !state.mentions.isEmpty || !state.quotes.isEmpty || !state.reviewComments.isEmpty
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
    if let alternative {
      return "\(primary), \u{2325}\u{2318}\u{21B5} to \(Self.verb(alternative))"
    }
    guard intent == .send else { return primary }
    let newline = state.submitWithCommandReturn ? "\u{21B5}" : "\u{21E7}\u{21B5}"
    return "\(primary), \(newline) for a new line"
  }
  private static func verb(_ intent: ComposerSendIntent) -> String {
    switch intent {
    case .send: "send"
    case .steer: "send now"
    case .queue: "queue for later"
    }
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
struct ComposerSendControls {
  let state: ComposerViewState
  let rules: ComposerSendRules
  let hasDraft: Bool
  let perform: (ComposerSendIntent) -> Void
  let interrupt: (@MainActor () -> Void)?
  var editor: ComposerEditorActions?
  func makeView(in context: NativeViewContext) -> NativeView {
    group(in: context).makeView(in: context)
  }
  func group(in context: NativeViewContext) -> ComposerActionGroup {
    let (layout, intent) = (context.composerLayoutStyle, rules.intent)
    let send =
      layout == .card || !state.isRunning || hasDraft
      ? sendFace(intent, approveOwnsCommandReturn: context.commandReturnOwner == .approve) : nil
    let stop =
      state.isRunning
      ? ComposerActionFace(
        kind: .stop, title: "Stop", help: layout == .touch ? "Stop" : "Stop (Esc)",
        hint: "Stops the agent's current turn", busy: state.isStopping,
        enabled: interrupt != nil && !state.isStopping) : nil
    return ComposerActionGroup(
      stop: stop, send: send, caption: layout == .card && state.isRunning ? intent.label : nil,
      perform: perform, interrupt: interrupt, editor: editor)
  }
  private func sendFace(_ intent: ComposerSendIntent, approveOwnsCommandReturn: Bool)
    -> ComposerActionFace
  {
    let blocked = rules.blockedReason(for: intent)
    let alternative = rules.alternative.map {
      ComposerActionFace.Alternative(
        intent: $0, title: $0.label ?? rules.title(for: $0),
        enabled: rules.blockedReason(for: $0) == nil)
    }
    let title = rules.title(for: intent)
    var help = blocked ?? (intent.label ?? title)
    if blocked == nil, let other = alternative?.intent.label {
      help += ". Option-Command-Return: \(other)."
    }
    if approveOwnsCommandReturn { help += " Command-Return approves the request." }
    return ComposerActionFace(
      kind: .submit(intent), title: title, help: help, value: blocked,
      busy: state.delivery == .sending && blocked != nil, enabled: blocked == nil,
      alternative: alternative)
  }
}
struct CommandNoticeView {
  let text: String
  let dismiss: (@MainActor () -> Void)?
  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      alignment: .start)
    line.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    line.append(contentLabel(text, font: Theme.codeFont, selectable: true), share: 1)
    if let dismiss {
      line.append(
        ContentAction("Dismiss", symbol: "xmark", iconOnly: true, in: context, action: dismiss)
          .named("composer-command-notice-dismiss"))
    }
    return line.named("composer-command-notice")
  }
}
struct ConnectionNoticeRow {
  let notice: ComposerConnectionNotice
  let reconnect: (@MainActor () -> Void)?
  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: 0))
    let color: NativeColor = notice.isFailure ? Theme.failure.resolve(in: context) : .secondaryText
    row.append(
      notice.isOffline || notice.isFailure
        ? contentIcon("wifi.slash", size: 14, color: color) : inspectorSpinner(compact: true))
    row.append(
      contentLabel(notice.message, font: context.font(.callout), color: color, lines: 2), share: 1)
    if let reconnect {
      row.append(
        ContentAction("Reconnect", in: context, action: reconnect).named("composer-reconnect"))
    }
    return row.named("composer-connection")
  }
}
struct ComposerShellHintRow {
  let hint: ComposerShellHint
  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(insets: .init(horizontal: Theme.Spacing.medium, vertical: 0))
    line.append(
      contentCaption(hint.text, symbol: "terminal", in: context, color: context.controlAccent))
    line.attachmentDidChange = {
      if $0 { AccessibilityNotification.Announcement(hint.text).post() }
    }
    return line.named("composer-shell-mode-indicator")
  }
}
struct ReadOnlyComposerBar {
  let reason: String?
  var isCLI = false
  var fork: (@MainActor () -> Void)?
  func makeView(in context: NativeViewContext) -> NativeView {
    let band = NativeStack(insets: .init(horizontal: 0, vertical: ComposerBarMetrics.outerPadding))
    if isCLI {
      band.backdrop = ThemeBackdrop(
        .card(tint: .system(context.cliPalette.composerBand.color)), in: context)
    }
    let text = reason ?? String(localized: "This session is read-only.", locale: context.locale)
    let cliPoints = isCLI ? CLIFontSize(context).points : nil
    let font = cliPoints.map { NativeFont.monospaced(size: $0) } ?? context.font(.footnote)
    let color = isCLI ? context.cliPalette.placeholder.color : NativeColor.secondaryText
    let paragraph = NSMutableParagraphStyle()
    (paragraph.lineSpacing, paragraph.alignment) = (
      (cliPoints ?? 0) * CLIFontSize.lineSpacingRatio, .center
    )
    let message = NativeLabel("", lines: 0)
    message.attributedText = NSAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    let lock = NativeIcon(symbol: "lock", tintColor: color)
    lock.hideControlCellAccessibility()
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    row.append(lock, fixed: ceil(font.pointSize))
    row.append(message)
    let content = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall, alignment: .center)
    content.append(row)
    content.identify("composer-read-only")
    if let fork {
      let button = ForkToContinueButton(action: fork).makeView(in: context)
      content.append(button)
      content.configureAccessibility(role: .group, isElement: false)
      content.clearAccessibilityLabel()
      content.configureSemanticGroup()
      content.setAccessibleElements([message, button])
    } else {
      content.configureAccessibility(label: text, role: .staticText, isElement: true)
      content.setAccessibleElements([])
    }
    band.append(content)
    return band
  }
}
struct UnavailableComposerNotice {
  let reason: String
  let fork: (@MainActor () -> Void)?
  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.extraSmall, leading: Theme.Spacing.small, trailing: Theme.Spacing.small))
    line.append(
      contentCaption(reason, symbol: "lock", in: context).named("composer-unavailable"), share: 1)
    if let fork { line.append(ForkToContinueButton(action: fork).makeView(in: context)) }
    return line
  }
}
struct ForkToContinueButton {
  let action: @MainActor () -> Void
  func makeView(in context: NativeViewContext) -> NativeView {
    let button = NativeButton(
      String(localized: "Fork to continue", locale: context.locale),
      symbol: "arrow.triangle.branch", id: "composer-fork-to-continue", pressed: action)
    button.applyCompactChrome()
    button.isEnabled = context.isEnabled
    return button
  }
}
