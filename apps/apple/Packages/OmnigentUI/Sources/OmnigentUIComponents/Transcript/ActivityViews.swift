import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated extension ActivityKind {
  private static let table: [ActivityKind: (String, String)] = [
    .toolCall: ("wrench.and.screwdriver", "Tool call"), .toolResult: ("wrench.and.screwdriver", "Tool result"),
    .nativeTool: ("sparkles", "Native tool"), .reasoning: ("brain", "Reasoning"),
    .compaction: ("arrow.down.right.and.arrow.up.left", "Compaction"), .command: ("command", "Command"),
    .terminal: ("apple.terminal", "Terminal"), .routing: ("arrow.triangle.branch", "Routing"),
    .resource: ("shippingbox", "Resource"), .error: ("exclamationmark.octagon", "Error"),
    .retry: ("arrow.clockwise", "Retry"), .file: ("doc.badge.plus", "File"), .policy: ("hand.raised", "Policy"),
    .clientTask: ("laptopcomputer", "Client task"), .browser: ("globe", "Browser"),
    .sidechat: ("bubble.left.and.text.bubble.right", "Side question"), .systemNotice: ("info.circle", "System"),
    .subagentMarker: ("cpu", "Sub-agent"), .taskMarker: ("checklist", "Task"),
    .answeredDecision: ("checkmark.circle", "Answered request"),
  ]
  private var meta: (String, String) { Self.table[self] ?? ("questionmark.square.dashed", "Unsupported item") }
  var systemImage: String { meta.0 }
  var displayName: String { meta.1 }
}
struct ToolFileAction {
  let verb, path: String
  let open: () -> Void
}
private func expandableHeader(
  expanded: NativeValue<Bool>, symbol: String, tint: ThemeColor = .secondary, title: String,
  titleLines: Int = 2, monoTitle: Bool = false, subtitle: String? = nil, monoSub: Bool = false,
  enabled: Bool = true, id: String, accessory: NativeView? = nil, in ctx: TabCtx
) -> NativeView {
  let sub = subtitle.flatMap { !$0.isEmpty && (expanded.value || !enabled) ? contentLabel($0, font: monoSub ? Theme.codeFont : ctx.font(.caption1), color: .secondaryText, lines: 1) : nil }
  let head = contentLabel(title, font: monoTitle ? Theme.codeFont : ctx.font(.callout), color: .secondaryText, lines: titleLines)
  let chevron = enabled ? contentIcon(expanded.value ? "chevron.down" : "chevron.right", size: 12) : nil
  let row = NativeStack.iconRow(
    contentIcon(symbol, size: Theme.Control.icon, color: ctx.tint(tint)), vCol(Gap.tiny, [head, sub]),
    trailing: [hRow([accessory, chevron])], spacing: Gap.small, insets: .small, alignment: .center)
  guard enabled else { return row }
  let ctl = ctx.pressable(row, label: title, id: id, help: "Shows details") { expanded.value.toggle() }
  ctl.button.a11y(value: expanded.value ? "Expanded" : "Collapsed")
  return ctl
}
struct ActivityStatusView {
  let isRunning, isFailure: Bool
  var status: String?
  var state: State {
    if isRunning { return .running }
    if isFailure { return .failed }
    return status.map { ["cancelled", "canceled"].contains($0.lowercased()) } == true ? .cancelled : .completed
  }
  enum State {
    case running, failed, cancelled, completed
    private static let table: [Self: (String, LocalizedStringResource)] = [
      .running: ("circle.dotted", "Running"), .failed: ("xmark.circle.fill", "Failed"),
      .cancelled: ("minus.circle", "Cancelled"), .completed: ("checkmark.circle", "Completed"),
    ]
    private var meta: (String, LocalizedStringResource) { Self.table[self] ?? ("checkmark.circle", "Completed") }
    var symbol: String { meta.0 }
    var label: LocalizedStringResource { meta.1 }
  }
  func makeView(in ctx: TabCtx) -> NativeView {
    let icon = contentIcon(state.symbol, color: state == .failed ? ctx.tint(Theme.failure) : .secondaryText)
    icon.describeContent(String(localized: state.label))
    if state == .completed { icon.fade(0.65) }
    return icon
  }
}
struct DetailSectionsView {
  let sections: [DetailSection]
  let rowID: String
  static let defaultLimit = 24
  var maxSections = Self.defaultLimit
  func makeView(in ctx: TabCtx) -> NativeView {
    let stack = vCol(Gap.medium)
    for sec in sections.prefix(max(0, maxSections)) {
      let copy = sec.isCode ? nil : ctx.button("Copy \(sec.title)", symbol: "doc.on.doc", iconOnly: true) {
        ctx.copyWithConfirmation(sec.text, confirmation: "Copied")
      }
      let title = ctx.text(sec.title.uppercased(), style: .caption1, weight: .semibold, color: .secondaryText)
      let body: NativeView = sec.isCode
        ? (DiffSummary.parse(sec.text).map { DiffView(diff: $0).makeView(in: ctx) } ?? CodeBlockView(code: sec.text, language: nil, maxLines: 30).makeView(in: ctx))
        : contentLabel(sec.text, font: ctx.font(.callout), selectable: true)
      stack.append(vCol(Gap.extraSmall, [NativeStack.spread(title, [copy], spacing: 0), body]).named("activity-detail-\(rowID)-\(sec.id)"))
    }
    if sections.count > maxSections { stack.append(ctx.muted("\(sections.count - maxSections) more sections are available in the web app.", style: .caption1)) }
    return stack
  }
}
struct ActivityRowView: Equatable {
  let row: Row
  func makeView(in ctx: TabCtx) -> NativeView {
    let act = row.activity ?? Activity(kind: .unknown, title: "Activity", summary: row.text)
    switch act.kind {
    case .reasoning: return ReasoningRowView(row: row, activity: act).makeView(in: ctx)
    case .terminal: return terminal(act, in: ctx)
    case .error: return ErrorRowView(row: row, activity: act).makeView(in: ctx)
    case .retry:
      let lbl = vCol(Gap.tiny, [ctx.text(act.title, style: .callout, weight: .medium), act.summary.isEmpty ? nil : ctx.muted(act.summary, style: .caption1)])
      let icon = row.isStreaming ? LiveIndicator.makeView(in: ctx) : contentIcon("arrow.clockwise", color: ctx.tint(Theme.warning))
      return TurnStatusRow.make(glyph: icon, label: lbl).named("retry-\(row.id)")
    case .sidechat: return sideChat(act, in: ctx)
    case .answeredDecision: return AnsweredDecisionRow(row: row, activity: act).makeView(in: ctx)
    case .systemNotice: return systemNotice(act, in: ctx)
    case .subagentMarker, .taskMarker: return activityMarker(act, in: ctx)
    case .unknown, .compaction, .routing, .command, .resource, .file, .policy, .clientTask, .browser, .toolCall, .toolResult, .nativeTool:
      return recorded(act, in: ctx)
    }
  }
  private func terminal(_ act: Activity, in ctx: TabCtx) -> NativeView {
    let (input, stdout, stderr) = (act.detail("input"), act.detail("stdout"), act.detail("stderr"))
    let (hasOut, expanded) = (stdout?.isEmpty == false || stderr?.isEmpty == false, ctx.disc("terminal-\(row.id)"))
    let stack = ObservedContent(reading: { expanded.value }) { isExpanded in
      let card = vCol(0).card(.card(tint: .codeSurface, stroke: .border), in: ctx)
      let title = input.flatMap { $0.isEmpty ? nil : "$ \($0)" } ?? (hasOut ? "Terminal output" : "Terminal (no output)")
      card.append(expandableHeader(
        expanded: expanded, symbol: "apple.terminal", tint: .success, title: title, titleLines: 1, monoTitle: true,
        enabled: hasOut, id: "terminal-toggle-\(row.id)", accessory: row.isStreaming ? LiveIndicator.makeView(in: ctx) : nil, in: ctx))
      if isExpanded {
        let out = vCol(Gap.small, insets: .medium)
        for (line, color) in [(stdout, NativeColor.primaryText), (stderr, NativeColor.systemRed)] where line?.isEmpty == false {
          out.append(NativeScrollPane(content: contentLabel(line ?? "", font: Theme.codeFont, color: color, selectable: true), axis: .horizontal))
        }
        out.append(ctx.muted("Recorded output. Nothing runs on this device.", style: .caption2))
        card.append(out)
      }
      return card
    }
    return ContentMenuHost(stack) { _ in
      [(input, "Copy Command"), (stdout, "Copy Output")].compactMap { text, title in text.map { txt in .item(title, symbol: "doc.on.doc") { Pasteboard.copy(txt) } } }
    }.named("terminal-\(row.id)")
  }
  private func sideChat(_ act: Activity, in ctx: TabCtx) -> NativeView {
    let openBtn = ctx.conversationActions.openSideChat.map { open in
      ctx.button("Open in Tab", symbol: "rectangle.portrait.and.arrow.right", iconOnly: true, help: "Open this side question in its own tab", id: "sidechat-open-tab-\(row.id)") { open(row) }
    }
    let header = NativeStack.iconRow(
      contentIcon("bubble.left.and.text.bubble.right"), ctx.text("Side question", style: .caption1, weight: .semibold, color: .secondaryText),
      trailing: [openBtn], spacing: Gap.small, alignment: .center)
    let question = act.detail("question").map { contentLabel($0, font: ctx.font(.body, weight: .medium), selectable: true) }
    let answer: NativeView? = act.detail("answer").map { MarkdownView($0).makeView(in: ctx) } ?? (act.summary.isEmpty ? nil : ctx.muted(act.summary))
    let group = hRow(0, alignment: .fill)
    group.append(contentDivider(vertical: true), fixed: 3)
    group.append(vCol([header, question, answer], insets: .medium), share: 1)
    return group.named("sidechat-\(row.id)")
  }
  private func recorded(_ act: Activity, in ctx: TabCtx) -> NativeView {
    let (unknown, compacted) = (act.kind == .unknown, act.kind == .compaction)
    let pre = unknown ? "unknown" : (compacted ? "compaction" : "activity")
    let (key, disc) = ("\(pre)-\(row.id)", ctx.disc("\(pre)-\(row.id)"))
    let color: ThemeColor = act.isFailure ? .failure : act.kind == .policy ? .warning : act.kind == .routing ? .system(.systemPurple) : .secondary
    return ObservedContent(reading: { disc.value }) { isExpanded in
      let stack = unknown || compacted ? vCol(0).card(.card(stroke: .border), in: ctx) : vCol(0)
      let status: String? = unknown ? "Unsupported" : act.status.flatMap { !$0.isEmpty && !act.isFailure ? $0.replacingOccurrences(of: "_", with: " ").capitalized : nil }
      let badge = (act.isFailure || row.isStreaming) ? ActivityStatusView(isRunning: row.isStreaming, isFailure: act.isFailure).makeView(in: ctx) : nil
      let tail = hRow([status.map { ctx.muted($0, style: .caption1) }, badge])
      let title = unknown && act.title.isEmpty ? "Unsupported item" : act.title
      let sub = unknown && act.summary.isEmpty ? "This item type is not supported in the app yet." : act.summary
      stack.append(expandableHeader(
        expanded: disc, symbol: act.kind.systemImage, tint: color, title: title, subtitle: sub, monoSub: act.kind == .command,
        enabled: !act.details.isEmpty || !row.attachments.isEmpty, id: "\(pre)-toggle-\(row.id)", accessory: tail, in: ctx))
      if isExpanded {
        let note = [.browser, .clientTask].contains(act.kind) ? ctx.muted("Recorded activity only. Nothing runs on this device.", style: .caption1) : nil
        let files = row.attachments.isEmpty ? nil : AttachmentStrip(attachments: row.attachments).makeView(in: ctx)
        stack.append(vCol([note, DetailSectionsView(sections: act.details, rowID: row.id).makeView(in: ctx), files], insets: .medium))
      }
      return stack.named(key)
    }
  }
  private func systemNotice(_ act: Activity, in ctx: TabCtx) -> NativeView {
    let (body, expanded) = (TranscriptMarker.noticeBody(act), ctx.disc(TranscriptMarker.noticeKey(row.id)))
    return ObservedContent(reading: { expanded.value }) { isExpanded in
      let head = expandableHeader(expanded: expanded, symbol: TranscriptMarker.noticeSymbol(act.status), title: "System: \(act.title)", enabled: body != nil, id: "system-notice-toggle-\(row.id)", in: ctx)
      let note = isExpanded ? body.map { txt -> NativeView in
        vCol(0, insets: .toolbar, [contentLabel(txt, font: ctx.font(.callout), color: .secondaryText, lines: TranscriptMarker.noticeLineLimit, selectable: true)]).card(in: ctx)
      } : nil
      return vCol(Gap.extraSmall, [head, note]).named("system-notice-\(row.id)")
    }
  }
  private func activityMarker(_ act: Activity, in ctx: TabCtx) -> NativeView {
    let (links, actions) = (ctx.taskMarkerLinks, ctx.conversationActions)
    return ObservedContent(reading: { links?.listed() ?? .hidden }) { listed in
      let color = TranscriptMarker.waitsForReader(act) ? Theme.brandAccent : Theme.secondary
      let line = hRow(Gap.small, insets: .edges(Gap.medium, Gap.extraSmall))
      line.append(contentDivider(), share: 1)
      line.append(contentIcon(act.kind.systemImage))
      if TranscriptMarker.isPlanLine(act), listed.isShown {
        line.append(ctx.button(act.title, help: "Show the tasks", id: "task-marker-open-\(row.id)") { links?.open(nil) })
      } else {
        line.append(ctx.text(act.title, style: .callout, color: ctx.tint(color)))
        let summaryView: NativeView? =
          if let task = TranscriptMarker.task(act), listed.isShown {
            listed.contains(task)
              ? ctx.button(act.summary, help: "Show \(act.summary) in Tasks", id: "task-marker-open-\(row.id)") { links?.open(task) } as NativeView
              : ctx.text(act.summary, style: .callout).tabWith { $0.explain(TranscriptMarker.droppedNote(act)) }
          } else if !act.summary.isEmpty {
            TranscriptMarker.childSession(act).flatMap { session in
              (actions.openChild ?? actions.openSession).map { open in
                ctx.button(act.summary, help: "Open \(act.summary)", id: "subagent-marker-open-\(row.id)") { open(session) } as NativeView
              }
            } ?? ctx.text(act.summary, style: .callout)
          } else { nil }
        if let summaryView { line.append(summaryView) }
      }
      line.append(contentDivider(), share: 1)
      line.describeContent(row.text)
      return line.named("\(act.kind == .subagentMarker ? "subagent" : "task")-marker-\(row.id)")
    }
  }
}
nonisolated extension FailureRecovery {
  var title: String { self == .continue ? "Retry" : "Resume" }
  var help: String { self == .continue ? "Continue the turn from where it stopped" : "Restart the agent and continue" }
}
private final class PersistentDisclosureView: NativeSlot {
  private let (obs, detailSlot, button, makeDetail): (
    NativeObservation, NativeSlot, ContentAction, @MainActor () -> NativeView
  )
  private let rtl: Bool
  private var isOpen: Bool?
  init(_ title: String, id: String, expanded: NativeValue<Bool>, in ctx: TabCtx, detail: @escaping @MainActor () -> NativeView) {
    (obs, detailSlot, makeDetail, rtl) = (NativeObservation(), NativeSlot(), detail, ctx.isRightToLeft)
    button = ContentAction(title, symbol: TranscriptChevron.symbol(expanded: expanded.value, rtl: ctx.isRightToLeft), in: ctx) {}
    button.alignLeading()
    button.identify(id)
    super.init(frame: .zero)
    button.invoke = { [weak self] in
      expanded.value.toggle()
      self?.sync(expanded.value)
    }
    content = vCol(Gap.small, [button, detailSlot])
    obs.bind({ expanded.value }) { [weak self] open in self?.sync(open) }
  }
  required init?(coder: NSCoder) { nil }
  private func sync(_ open: Bool) {
    guard isOpen != open else { return }
    isOpen = open
    button.setPresentation(symbol: TranscriptChevron.symbol(expanded: open, rtl: rtl))
    button.configureAccessibility(value: open ? "Expanded" : "Collapsed")
    button.setAccessibilityExpandedState(open)
    detailSlot.isHidden = !open
    detailSlot.content = open ? makeDetail() : nil
    invalidateMeasurement()
  }
}
struct AnsweredDecisionRow {
  let row: Row
  let activity: Activity
  func makeView(in ctx: TabCtx) -> NativeView {
    let stack = vCol([makeHeader(in: ctx)], insets: .medium).card(in: ctx)
    for detail in activity.details {
      if detail.id == "plan" {
        let key = "answered-plan-\(row.id)"
        stack.append(PersistentDisclosureView(detail.title, id: key, expanded: ctx.disc(key), in: ctx) { MarkdownView(detail.text).makeView(in: ctx) })
      } else {
        stack.append(ctx.muted(detail.title, style: .caption1))
        stack.append(detail.id.hasPrefix("question-") ? SubmittedAnswerText(values: [detail.text]).makeView(in: ctx) : contentLabel(detail.text, font: ctx.font(.callout), selectable: true))
      }
    }
    return stack.named("answered-decision-\(row.id)")
  }
  func makeHeader(in ctx: TabCtx) -> NativeStack {
    let harness = HarnessAppearance(harness: row.agent)
    return NativeStack.iconRow(
      contentIcon(activity.status == "declined" ? "xmark.circle" : "checkmark.circle"),
      ctx.text(activity.title, style: .callout, weight: .semibold),
      trailing: [harness.identifier == "fallback" ? nil : ctx.muted(harness.label, style: .caption1)], spacing: Gap.small, alignment: .center)
  }
}
struct ErrorRowView {
  let row: Row
  let activity: Activity
  static func forkLabel(code: String?) -> String? {
    code == "workspace_missing" ? "Continue in Another Directory\u{2026}"
      : code == "session_agent_missing" || code == "codex_compaction_model_failed" ? "Fork Session\u{2026}" : nil
  }
  static func isWorkspaceMissing(_ act: Activity) -> Bool { act.detail("code") == "workspace_missing" }
  static func isNeutral(_ act: Activity) -> Bool { act.status == "info" }
  private var isNeutral: Bool { Self.isNeutral(activity) }
  private var tint: ThemeColor { isNeutral ? Theme.secondary : Theme.failure }
  static func message(for act: Activity) -> String? { act.summary.isEmpty || act.summary == act.title ? nil : act.summary }
  static func diagnostics(for act: Activity) -> [DetailSection] { act.details.filter { !["message", "cause", "remediation"].contains($0.id) } }
  func makeView(in ctx: TabCtx) -> NativeView {
    let (font, recText) = (ctx.font(.callout), activity.detail("remediation"))
    let body = vCol(Gap.extraSmall, [
      ctx.text(activity.title, style: .callout, weight: .semibold),
      Self.message(for: activity).map { contentLabel($0, font: font, selectable: true) },
      activity.detail("cause").map { ctx.muted($0) },
      recText.map { contentLabel($0, font: Theme.codeFont, selectable: true) },
    ])
    let line = NativeStack.iconRow(
      contentIcon(isNeutral ? "info.circle.fill" : "exclamationmark.octagon.fill", color: ctx.tint(tint)), body,
      trailing: [contentCopy(row.text.isEmpty ? activity.summary : row.text, label: "Copy error", in: ctx)], spacing: Gap.small)
    let links = errorRecoveryLinks(row, activity, in: ctx)
    let actViews: [NativeView] = [
      activity.recovery.flatMap { rec in ctx.conversationActions.retryFailedTurn.map { retry in ctx.button(rec.title, help: rec.help, id: "error-retry-\(row.id)") { retry(row) } } },
      links.subviews.isEmpty ? nil : links,
      recText.map { contentCopy($0, label: "Copy Recovery Command", showsLabel: true, in: ctx).named("error-copy-recovery-\(row.id)") },
    ].compactMap(\.self)
    let diags = Self.diagnostics(for: activity)
    let diagView = diags.isEmpty ? nil : PersistentDisclosureView("View Diagnostics", id: "error-diagnostics-\(row.id)", expanded: ctx.disc("error-\(row.id)"), in: ctx) {
      DetailSectionsView(sections: diags, rowID: row.id).makeView(in: ctx)
    }
    let box = vCol([line, actViews.isEmpty ? nil : FlowLayout(spacing: Gap.small, views: actViews), diagView], insets: .medium)
      .card(.card(tint: tint, stroke: tint.opacity(0.35)), in: ctx)
    box.describeContent("\(isNeutral ? "Notice" : "Error"): \(activity.title)")
    return box.named("error-\(row.id)")
  }
}
/// Result of attempting to open a pending sign-in link on the host.
nonisolated public enum SignInOutcome: Hashable, Sendable {
  case opened(code: String?), notPending, failed(String)
}
struct ErrorSignInActions {
  let rowID: String
  let openSignIn: @MainActor () async -> SignInOutcome
  static let pendingCodes: Set<String> = ["databricks_sign_in_pending"]
  func makeView(in ctx: TabCtx) -> NativeView { SignInPanel(model: self, context: ctx) }
  static func display(_ outcome: SignInOutcome, previousCode: String?) -> (String?, String?) {
    switch outcome {
    case .opened(let code): (code, nil)
    case .notPending: (nil, "No sign-in is pending in the terminal any more. Try sending your message again.")
    case .failed(let msg): (previousCode, "Could not reach the host for a fresh link: \(msg)")
    }
  }
}
private final class SignInPanel: NativeSlot {
  private let (model, ctx): (ErrorSignInActions, TabCtx)
  private let (signInButton, copyCodeButton, noteLabel): (ContentAction, ContentAction, ContentLabel)
  private var (request, code, note, restoreCopy) = (
    nil as Task<Void, Never>?, nil as String?, nil as String?, nil as Task<Void, Never>?
  )
  init(model: ErrorSignInActions, context: TabCtx) {
    (self.model, self.ctx) = (model, context)
    signInButton = context.button("Open Sign-In Link", symbol: "arrow.up.forward.square", id: "error-sign-in-\(model.rowID)") {}
    copyCodeButton = ContentAction("Copy Code", symbol: "doc.on.doc", in: context) {}
    copyCodeButton.identify("error-sign-in-code-\(model.rowID)")
    noteLabel = context.muted("").named("error-sign-in-note-\(model.rowID)")
    super.init(frame: .zero)
    signInButton.invoke = { [weak self] in self?.openLink() }
    copyCodeButton.invoke = { [weak self] in self?.copyCode() }
    content = vCol([FlowLayout(spacing: Gap.small, views: [signInButton, copyCodeButton]), noteLabel])
    refresh()
  }
  required init?(coder: NSCoder) { nil }
  isolated deinit {
    request?.cancel()
    restoreCopy?.cancel()
  }
  private func openLink() {
    guard request == nil else { return }
    note = nil
    request = Task { [weak self, model] in
      let outcome = await model.openSignIn()
      guard let self, !Task.isCancelled else { return }
      request = nil
      (code, note) = ErrorSignInActions.display(outcome, previousCode: code)
      refresh()
    }
    refresh()
  }
  private func copyCode() {
    guard let code else { return }
    ctx.copyWithConfirmation(code, confirmation: "Copied")
    copyCodeButton.configureAccessibility(label: "Copied")
    copyCodeButton.setPresentation(title: "Copied", symbol: "checkmark")
    restoreCopy?.cancel()
    restoreCopy = Task { [weak self] in
      guard await pauseFor(.seconds(2)), let self, let code = self.code else { return }
      let title = "Copy Code \(code)"
      copyCodeButton.configureAccessibility(label: title)
      copyCodeButton.setPresentation(title: title, symbol: "doc.on.doc")
    }
  }
  private func refresh() {
    signInButton.setPresentation(title: request == nil ? "Open Sign-In Link" : "Fetching Link…")
    signInButton.isEnabled = ctx.isEnabled && request == nil
    copyCodeButton.isHidden = code == nil
    if let code {
      restoreCopy?.cancel()
      let title = "Copy Code \(code)"
      copyCodeButton.configureAccessibility(label: title)
      copyCodeButton.setPresentation(title: title, symbol: "doc.on.doc")
    }
    copyCodeButton.isEnabled = ctx.isEnabled && code != nil
    noteLabel.isHidden = note == nil
    noteLabel.setContent(note ?? "")
    invalidateMeasurement()
  }
}
func errorRecoveryLinks(_ row: Row, _ activity: Activity, in ctx: TabCtx) -> NativeView {
  let (actions, code, stack) = (ctx.conversationActions, activity.detail("code"), FlowLayout(spacing: Gap.small))
  if let open = actions.openSignIn, ErrorSignInActions.pendingCodes.contains(code ?? "") {
    stack.addSubview(ErrorSignInActions(rowID: row.id, openSignIn: open).makeView(in: ctx))
  }
  if let label = ErrorRowView.forkLabel(code: code), let fork = actions.forkToRecover {
    let elsewhere = ErrorRowView.isWorkspaceMissing(activity)
    stack.addSubview(ctx.button(label, symbol: elsewhere ? "folder" : "arrow.triangle.branch", id: "error-fork-\(row.id)") { fork(elsewhere) })
  }
  return stack
}
nonisolated enum TranscriptMarker {
  private static let map: [String: String] = [
    "task_completed": "checkmark.circle", "task_failed": "exclamationmark.circle", "task_cancelled": "nosign",
    "interrupted": "nosign", "timer_fired": "bell", "terminal_idle": "apple.terminal",
  ]
  static func noticeSymbol(_ key: String?) -> String { key.flatMap { map[$0] } ?? "info.circle" }
  static let noticeLineLimit = 24
  static func noticeKey(_ rowID: String) -> String { "notice-\(rowID)" }
  static func noticeBody(_ act: Activity) -> String? { act.detail("body").flatMap { $0.trimmed.isEmpty ? nil : $0 } }
  static func childSession(_ act: Activity) -> String? { act.kind == .subagentMarker ? act.detail("session") : nil }
  private static func isTask(_ act: Activity, _ val: String) -> Bool { act.kind == .taskMarker && act.status == val }
  static func waitsForReader(_ act: Activity) -> Bool { isTask(act, "needs_input") }
  static func isPlanLine(_ act: Activity) -> Bool { isTask(act, "plan") }
  static func task(_ act: Activity) -> String? { act.kind == .taskMarker && !isPlanLine(act) ? act.detail("task") : nil }
  @MainActor static func tasksAction(_ act: Activity, rowID: String, links: TaskMarkerLinks?) -> CLIAction? {
    guard let links else { return nil }
    let (listed, task) = (links.listed(), Self.task(act))
    guard listed.isShown, isPlanLine(act) || task.map(listed.contains) == true else { return nil }
    return CLIAction("Show in Tasks", "checklist", "task-marker-open-\(rowID)") { links.open(task) }
  }
  static func droppedNote(_ act: Activity) -> String {
    "\(act.detail("text").map { "\($0) \u{00B7} " } ?? "")No longer in the \(act.detail("list") == "The agent's tasks" ? "task list" : "plan")"
  }
}
