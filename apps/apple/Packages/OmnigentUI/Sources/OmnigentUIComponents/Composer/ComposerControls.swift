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
  let chooseFiles: () -> Void
  let choosePhotos: () -> Void
  let paste: ([NSItemProvider]) -> Void
  var queue: (() -> Void)?
  var queueEnabled = false
  static func makeView(in context: NativeViewContext, source: @escaping () -> Self?)
    -> NativeView
  {
    let trigger = contentMenu("Add", symbol: "plus", in: context) {
      source()?.entries(in: context) ?? []
    }
    trigger.explain("Add files, images and more")
    return trigger.named("composer-add")
  }

  private func entries(in context: NativeViewContext) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if let queue {
      entries.append(
        .action(
          .init(
            title: "Queue after this turn", symbol: "text.append",
            enabled: queueEnabled, run: { queue() })))
      entries.append(.divider)
    }
    entries.append(
      .action(
        .init(
          title: "Files and images…", symbol: "paperclip",
          enabled: canAttach, run: { chooseFiles() })))
    entries.append(
      .action(
        .init(
          title: "Photos…", symbol: "photo.on.rectangle",
          enabled: canAttach, run: { choosePhotos() })))
    entries.append(
      .action(
        .init(title: "Paste", symbol: "doc.on.clipboard", enabled: canAttach) {
          #if os(macOS)
            _ = PasteboardImages.handlePaste(
              from: .general, paste: paste, pasteText: { _ in false })
          #else
            paste(UIPasteboard.general.itemProviders)
          #endif
        }))
    let session = sessionEntries(in: context)
    if !session.isEmpty { entries.append(.divider) }
    return entries + session
  }

  private func sessionEntries(in context: NativeViewContext) -> [TabMenuEntry] {
    var session: [TabMenuEntry] = []
    if let newSideChat = extras.newSideChat {
      session.append(
        .action(
          .init(
            title: "Start a new side chat", symbol: "bubble.left.and.bubble.right",
            run: newSideChat)))
    }
    if let setGoal = extras.setGoal {
      session.append(.action(.init(title: "Goal", symbol: "target", run: setGoal)))
    }
    if let togglePlan = extras.togglePlan {
      session.append(
        .action(
          .init(
            title: "Plan", symbol: extras.isPlanOn ? "checkmark" : "checklist",
            run: togglePlan)))
    }
    if let source = extras.runWorkflow {
      session.append(
        .action(
          .init(
            title: "Run a workflow…", symbol: "flowchart",
            identifier: "composer-run-workflow"
          ) {
            context.presentSheet(
              "Run a workflow", size: .init(width: 560, height: 520), showsDone: false
            ) { sheet in
              RunWorkflowSheet(source: source, close: sheet.dismiss).makeView(in: sheet)
            }
          }))
    }
    return session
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
    var result = cloud
    if !cloud.isEmpty && !machines.isEmpty { result.append(.divider) }
    result += machines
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

  /// Whether anything shows before the context gauge.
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
    ) {
      row(status, in: values)
    }
  }

  private func row(_ status: ComposerStatus, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if hasLeadingItems {
      row.append(chip(leadingItems(status, in: values), in: values), share: 1)
    } else {
      row.appendSpace()
    }
    if !tray.indicators.isEmpty {
      row.append(chip(status.indicators, in: values))
    }
    if tray.contextFraction != nil {
      row.append(chip(status.usage, in: values))
    }
    return row.named("composer-tray")
  }

  private func chip(_ content: NativeView, in values: NativeViewContext) -> NativeView {
    let chip = NativeStack(
      .horizontal,
      insets: .init(
        horizontal: Theme.Spacing.small,
        vertical: Theme.Spacing.extraSmall), alignment: .center, views: [content])
    chip.backdrop = ThemeBackdrop(.glass(), in: values, radius: 16)
    return chip
  }

  func leadingItems(_ status: ComposerStatus, in values: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .center)
    if let context {
      row.append(
        ExecutionContextRow(
          context: context, bindings: status.menus,
          isPresented: showsContextDetails
        ).makeView(in: values), share: 1)
    }
    if let directory = tray.directory, context == nil {
      let name = URL(filePath: directory).lastPathComponent
      let label = contentCaption(name, symbol: "folder", in: values)
      label.explain(directory)
      label.describeContent("Folder, \(name)")
      row.append(label.named("composer-directory"), share: 1)
    }
    if let branch = tray.branch, context?.branch == nil {
      let label = contentCaption(branch, symbol: "arrow.triangle.branch", in: values)
      label.explain("Branch: \(branch)")
      label.describeContent("Branch, \(branch)")
      row.append(label, share: 1)
    }
    if tray.pullRequest != nil { row.append(status.requests) }
    return row
  }

  static func contextUsage(
    _ fraction: Double, tokens: ContextTokens?, showsPercent: Bool,
    in values: NativeViewContext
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
    #if os(macOS)
      row.setAccessibilityElement(true)
      row.setAccessibilityRole(.progressIndicator)
      row.setAccessibilityValue(percent)
      row.setAccessibilityMinValue(0)
      row.setAccessibilityMaxValue(100)
    #else
      row.isAccessibilityElement = true
    #endif
    row.explain(Self.contextHelp(fraction, tokens: tokens))
    row.describeContent("Context used, \(percent) percent")
    return row.named("composer-context-usage")
  }
}

extension ComposerTrayView {
  /// "38% context used · 76K / 200K tokens", as the web's context ring tooltip.
  static func contextHelp(_ fraction: Double, tokens: ContextTokens?) -> String {
    let percent = "\(Int((fraction * 100).rounded()))% context used"
    guard let tokens else { return percent }
    let compact = IntegerFormatStyle<Int>.number.notation(.compactName)
      .precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))
    return "\(percent) \u{00B7} \(tokens.used.formatted(compact)) / "
      + "\(tokens.window.formatted(compact)) tokens"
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
  /// Mic: the host's dictation, else the system's (speech recognition on touch).
  var pillDictate: (@MainActor () -> Void)?
  /// Shows the send chord beside Send, as the web's New Agent panel does.
  var showsSendChord = false

  var addMenu: AddMenu? {
    let attaches = state.acceptsAttachments && actions.addAttachments != nil
    let extras = actions.extras
    let offersQueue =
      state.isRunning && state.canQueueWhileRunning && rules.intent != .send
      && (extras.submitToHarness != nil || extras.queueDraft != nil)
    guard
      attaches || extras.newSideChat != nil || extras.setGoal != nil || extras.togglePlan != nil
        || extras.runWorkflow != nil || offersQueue
    else { return nil }
    return AddMenu(
      canAttach: attaches && canAttach, extras: extras, chooseFiles: { isImporting = true },
      choosePhotos: { isPickingPhotos = true }, paste: loadProviders,
      queue: offersQueue ? { perform(.queue) } : nil,
      queueEnabled: rules.blockedReason(for: .queue) == nil
    )
  }

  func approvals(in context: NativeViewContext, collapsed: Bool) -> NativeApprovalMenu? {
    guard let modes = state.approvalModes else { return nil }
    let fullAccess = modes.selected?.risk == .fullAccess
    if collapsed && !fullAccess { return nil }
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
  )
    -> ComposerActionGroup
  {
    let showsExpand = !collapsed && context.layoutWidth == .regular
    #if os(iOS)
      let listening = SpeechDictation.shared.isListening
    #else
      let listening = false
    #endif
    let dictate = pillDictate.map {
      NativeComposerEditorButton(command: .dictate(listening: listening), action: $0)
    }
    let expand: NativeComposerEditorButton? =
      showsExpand || pill
      ? .init(command: .expand(expanded: isExpanded), shortcutOnly: pill) {
        isExpanded.toggle()
      } : nil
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

/// The menu providers follow the latest draft and actions. Only a change to which controls
/// are shown, their positions, or their appearance requires rearranging the row.
final class ComposerInputButtons {
  private let group = NativeSlot(frame: .zero)
  private let approval = NativeSlot(frame: .zero)
  private let menus = ComposerMenuBindings()
  private var add: AddMenu?
  private var layout: Layout?
  let lower = NativeSlot(frame: .zero)
  let startFooter = NativeSlot(frame: .zero)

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
    _ parts: ComposerControlParts, to pill: ComposerPillLayout,
    editing: ComposerEditing, folded: Bool, active: Bool
  ) {
    let context = editing.context
    let cli = editing.input.isCLI
    let touch = parts.layout == .touch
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
    // Keep the CLI editor stationary as the pointer enters and leaves its band.
    add = parts.addMenu
    pill.trailing.isHidden = cli && !touch && !active
    let next = Layout(
      style: ComposerBarStyle(context),
      configuration: expanded ? parts.state.configuration : nil,
      hosts: expanded ? parts.state.hosts : nil,
      options: expanded ? .init(parts.actions) : nil,
      palette: cli ? context.cliPalette : nil,
      hasAdd: add != nil, hasApproval: modes != nil, editable: parts.isEditable, collapsed: single,
      startCard: editing.input.isStartCard)
    guard next != layout else { return }
    layout = next
    pill.leading.content = nil
    pill.trailing.content = nil
    lower.content = nil
    lower.isHidden = !expanded && !next.startCard
    if next.startCard {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .end)
      if next.hasAdd {
        row.append(SizedContent(addButton(in: context), height: ComposerPillMetrics.button))
      }
      row.append(startFooter, share: 1)
      row.append(group)
      lower.content = row.named("new-session-actions")
      return
    }
    if expanded {
      lower.content = expandedRow(next, in: context)
      return
    }
    placeControls(next, in: pill, context: context)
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
    let portrait = context.usesPhonePortraitComposer
    let compact = context.layoutWidth == .compact
    let actions = menus.forwarded
    let configuration =
      context.showsModelInSessionToolbar
      ? nil
      : layout.configuration.map {
        ConfigurationMenu(configuration: $0, actions: actions, isCompact: compact)
          .makeView(in: context.setting(\.isEnabled, layout.editable))
      }
    if layout.hasAdd { row.append(addButton(in: context)) }
    if portrait, let configuration { row.append(configuration, share: 1) }
    if let hosts = layout.hosts, !hosts.isLocked {
      row.append(
        HostChip(hosts: hosts, actions: actions.extras, showsName: !portrait && !compact)
          .makeView(in: context))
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

/// What Send does in the composer's current state, and why it cannot.
struct ComposerSendRules {
  let state: ComposerViewState
  let draft: String
  /// The host keeps a queue.
  let canQueue: Bool
  /// Touch has no Escape key to mention.
  var layout: ComposerLayoutStyle = .platformDefault

  private var offersQueue: Bool { canQueue && (!state.isRunning || state.canQueueWhileRunning) }

  private var firstContentScalar: Unicode.Scalar? {
    draft.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) }
  }

  /// What Send does now.
  var intent: ComposerSendIntent {
    let regularIntent = ComposerSendIntent.resolve(
      isRunning: state.isRunning, canSteer: state.canSteer, hasQueue: !state.queue.isEmpty,
      canQueue: offersQueue, prefersSteer: state.prefersSteer)
    guard regularIntent != .send else { return .send }
    if state.attachments.isEmpty, state.mentions.isEmpty, state.reviewComments.isEmpty {
      let nativeSlash =
        state.configuration?.harness?.hasSuffix("-native") == true
        && firstContentScalar == "/"
        && draft.trimmingCharacters(in: .whitespacesAndNewlines)
          .range(of: #"^/[A-Za-z0-9][\w:-]*(\s|$)"#, options: .regularExpression) != nil
      if state.shellHint != nil || nativeSlash
        || ComposerTokens.command(in: draft, commands: state.slashCommands) != nil
      {
        return .send
      }
    }
    return regularIntent
  }

  /// The other choice while the agent works (⌥⌘Return and the Send button's menu).
  var alternative: ComposerSendIntent? {
    intent.alternative(canSteer: state.canSteer, canQueue: offersQueue)
  }

  /// Why nothing can be sent now, or `nil`.
  var sendBlockedReason: String? {
    if let reason = state.availability.reason { return reason }
    // A `/btw` answer holds the composer until it is closed, as on the web.
    if state.quickAnswer != nil { return "Close the quick answer to send." }
    // A shell command that can't go out keeps the draft; the hint under the card says why.
    if let refusal = state.shellHint?.refusal { return refusal }
    switch state.delivery {
    case .sending:
      // A message sent while another is on its way waits in the queue behind it.
      if state.purpose == .start { return "Starting session" }
      if state.isRunning { return "Sending" }
      if !canQueue || !hasContent { return "Sending" }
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
    if !state.sendsWithoutText, firstContentScalar == nil,
      state.attachments.isEmpty, state.mentions.isEmpty, state.quotes.isEmpty,
      state.reviewComments.isEmpty
    {
      return state.purpose == .start ? "Enter a message to get started" : "Type a message."
    }
    return nil
  }

  /// Why `intent` cannot run now, or `nil`. A queued message takes the draft's files with it.
  /// - Parameter intent: The intent.
  /// - Returns: The reason.
  func blockedReason(for intent: ComposerSendIntent) -> String? {
    if let reason = sendBlockedReason { return reason }
    if state.isRunning, intent == .queue, !state.canQueueWhileRunning {
      return "This harness hasn't reported support for queued follow-ups."
    }
    return nil
  }

  /// The draft has text, files, `@` paths or quotes.
  var hasContent: Bool {
    state.sendsWithoutText || !draft.isEmpty || !state.attachments.isEmpty
      || !state.mentions.isEmpty || !state.quotes.isEmpty || !state.reviewComments.isEmpty
  }

  /// The placeholder, in the web's words: what needs the user first, why sending waits, or what
  /// a send does while a turn runs. The Mac's default one also names the keys ("↵ to send now,
  /// ⌥⌘↵ to queue for later", ⌘↵ with the Command-Return setting) and Esc while running.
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
    let full = "\(lead) \u{2014} \(keyHints)" + (state.isRunning ? ", Esc to stop" : "")
    return (full, compact)
  }

  /// What Return does, then Option-Command-Return's alternative (or the newline key while idle).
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

  /// The Send button's accessibility label.
  func title(for intent: ComposerSendIntent) -> String {
    switch intent {
    case .send: state.purpose == .start ? "Start session" : "Send"
    case .steer: "Send now and steer"
    case .queue: canQueue ? "Queue after this turn" : "Send after this turn"
    }
  }
}

extension DeliveryState {
  /// Whether a send may start, were there something to send: not while an unclear send awaits
  /// review, and during a send only where the message can wait in the queue behind it.
  func acceptsSend(canQueue: Bool) -> Bool {
    switch self {
    case .idle, .failed: true
    case .sending: canQueue
    case .uncertain: false
    }
  }
}

/// Stop and Send. While the agent works Stop is always there, and Send says what it will do
/// ("Send now · steer" or "Queued · after this turn"); its menu offers the other choice. The
/// Mac's pill keeps Send in place as the draft crosses the empty boundary.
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
    let layout = context.composerLayoutStyle
    let intent = rules.intent
    let showSend = layout == .card || !state.isRunning || hasDraft
    let send =
      showSend
      ? sendFace(intent, approveOwnsCommandReturn: context.commandReturnOwner == .approve) : nil
    return ComposerActionGroup(
      stop: state.isRunning ? stopFace(layout: layout) : nil, send: send,
      caption: layout == .card && state.isRunning ? intent.label : nil,
      perform: perform, interrupt: interrupt, editor: editor)
  }

  private func stopFace(layout: ComposerLayoutStyle) -> ComposerActionFace {
    ComposerActionFace(
      kind: .stop, title: "Stop", help: layout == .touch ? "Stop" : "Stop (Esc)",
      hint: "Stops the agent's current turn", busy: state.isStopping,
      enabled: interrupt != nil && !state.isStopping)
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
    if notice.isOffline || notice.isFailure {
      row.append(contentIcon("wifi.slash", size: 14, color: color))
    } else {
      row.append(inspectorSpinner(compact: true))
    }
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
    line.attachmentDidChange = { attached in
      if attached { AccessibilityNotification.Announcement(hint.text).post() }
    }
    return line.named("composer-shell-mode-indicator")
  }
}
