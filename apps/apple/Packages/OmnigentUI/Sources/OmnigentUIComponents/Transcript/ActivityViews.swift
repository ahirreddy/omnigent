import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated extension ActivityKind {
  var systemImage: String {
    switch self {
    case .toolCall, .toolResult: "wrench.and.screwdriver"
    case .nativeTool: "sparkles"
    case .reasoning: "brain"
    case .compaction: "arrow.down.right.and.arrow.up.left"
    case .command: "command"
    case .terminal: "apple.terminal"
    case .routing: "arrow.triangle.branch"
    case .resource: "shippingbox"
    case .error: "exclamationmark.octagon"
    case .unknown: "questionmark.square.dashed"
    case .retry: "arrow.clockwise"
    case .file: "doc.badge.plus"
    case .policy: "hand.raised"
    case .clientTask: "laptopcomputer"
    case .browser: "globe"
    case .sidechat: "bubble.left.and.text.bubble.right"
    case .systemNotice: "info.circle"
    case .subagentMarker: "cpu"
    case .taskMarker: "checklist"
    case .answeredDecision: "checkmark.circle"
    }
  }

  var displayName: String {
    switch self {
    case .toolCall: "Tool call"
    case .toolResult: "Tool result"
    case .nativeTool: "Native tool"
    case .reasoning: "Reasoning"
    case .compaction: "Compaction"
    case .command: "Command"
    case .terminal: "Terminal"
    case .routing: "Routing"
    case .resource: "Resource"
    case .error: "Error"
    case .unknown: "Unsupported item"
    case .retry: "Retry"
    case .file: "File"
    case .policy: "Policy"
    case .clientTask: "Client task"
    case .browser: "Browser"
    case .sidechat: "Side question"
    case .systemNotice: "System"
    case .subagentMarker: "Sub-agent"
    case .taskMarker: "Task"
    case .answeredDecision: "Answered request"
    }
  }
}

/// A tool's file and the session viewer that opens it.
struct ToolFileAction {
  let verb: String
  let path: String
  let open: () -> Void
}

/// A header that toggles a detail area, with an icon, a title, trailing accessories and a
/// rotating chevron.
struct ExpandableHeader {
  let isExpanded: NativeValue<Bool>
  let systemImage: String
  var tint: ThemeColor = .secondary
  let title: String
  var fileAction: ToolFileAction?
  var titleSuffix: String?
  var titleLead: String?
  var titleLineLimit = 2
  var monospacedTitle = false
  var subtitle: String?
  var monospacedSubtitle = false
  var isEnabled = true
  var identifier: String?
  var accessory: NativeView?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      alignment: .center)
    let icon = contentIcon(systemImage, size: Theme.Control.icon, color: tint.resolve(in: context))
    let trailing = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    if let accessory { trailing.append(accessory) }
    if isEnabled {
      trailing.append(contentIcon(isExpanded.value ? "chevron.down" : "chevron.right", size: 12))
    }
    let heading = [titleLead, title, titleSuffix].compactMap { $0 }.joined(separator: " ")
    let subtitleLabel = subtitle.flatMap { value -> NativeView? in
      guard !value.isEmpty, isExpanded.value || !isEnabled else { return nil }
      return contentLabel(
        value, font: monospacedSubtitle ? Theme.codeFont : context.font(.caption1),
        color: .secondaryText, lines: 1)
    }
    if let fileAction, isEnabled {
      let wrapper = NativeStack(.vertical)
      let name = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, alignment: .center,
        views: [
          icon, contentLabel(fileAction.verb, font: context.font(.callout), color: .secondaryText),
        ])
      row.append(pressable(name, title: fileAction.verb, in: context))
      let file = ContentAction(fileAction.path, in: context, action: { fileAction.open() })
      file.describeContent("Open file \(fileAction.path)")
      file.explain(fileAction.path)
      #if os(macOS)
        file.cell?.lineBreakMode = .byTruncatingHead
      #else
        file.titleLabel?.lineBreakMode = .byTruncatingHead
      #endif
      row.append(file, share: 1)
      let toggle = pressable(trailing, title: "\(fileAction.verb) \(fileAction.path)", in: context)
      toggle.button.identify(identifier)
      row.append(toggle)
      wrapper.append(row)
      if let subtitleLabel { wrapper.append(subtitleLabel) }
      return wrapper
    }
    row.append(icon)
    row.append(headingText(subtitleLabel, in: context), share: 1)
    row.append(trailing)
    guard isEnabled else { return row }
    let control = pressable(row, title: heading, in: context)
    control.button.identify(identifier)
    return control
  }

  private func headingText(_ subtitleLabel: NativeView?, in context: NativeViewContext)
    -> NativeView
  {
    let text = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    let titleLine = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    titleLine.append(
      contentLabel(
        [titleLead, title].compactMap { $0 }.joined(separator: " "),
        font: monospacedTitle ? Theme.codeFont : context.font(.callout), color: .secondaryText,
        lines: titleLineLimit), share: 1)
    if let titleSuffix {
      titleLine.append(
        contentLabel(titleSuffix, font: context.font(.caption1), color: .secondaryText, lines: 1))
    }
    text.append(titleLine)
    if let subtitleLabel { text.append(subtitleLabel) }
    return text
  }

  private func pressable(_ content: NativeView, title: String, in context: NativeViewContext)
    -> PressableContent
  {
    let header = PressableContent(content, label: title, in: context) { isExpanded.value.toggle() }
    header.button.explain("Shows details")
    #if os(macOS)
      header.button.setAccessibilityValue(isExpanded.value ? "Expanded" : "Collapsed")
    #else
      header.button.accessibilityValue = isExpanded.value ? "Expanded" : "Collapsed"
    #endif
    return header
  }
}

struct ActivityStatusView {
  let isRunning: Bool
  let isFailure: Bool
  var status: String?

  var state: State {
    if isRunning { return .running }
    if isFailure { return .failed }
    if let status, ["cancelled", "canceled"].contains(status.lowercased()) { return .cancelled }
    return .completed
  }

  enum State {
    case running, failed, cancelled, completed

    var symbol: String {
      switch self {
      case .running: "circle.dotted"
      case .failed: "xmark.circle.fill"
      case .cancelled: "minus.circle"
      case .completed: "checkmark.circle"
      }
    }

    var label: LocalizedStringResource {
      switch self {
      case .running: "Running"
      case .failed: "Failed"
      case .cancelled: "Cancelled"
      case .completed: "Completed"
      }
    }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let color: NativeColor = state == .failed ? Theme.failure.resolve(in: context) : .secondaryText
    let icon = contentIcon(state.symbol, color: color)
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

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    for section in sections.prefix(max(0, maxSections)) {
      let box = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
      let header = NativeStack(.horizontal, alignment: .center)
      header.append(
        contentLabel(
          section.title.uppercased(), font: context.font(.caption1, weight: .semibold),
          color: .secondaryText), share: 1)
      if !section.isCode {
        header.append(
          ContentAction("Copy \(section.title)", symbol: "doc.on.doc", iconOnly: true, in: context)
          {
            context.copyWithConfirmation(section.text, confirmation: "Copied")
          })
      }
      box.append(header)
      if section.isCode {
        if let diff = DiffSummary.parse(section.text) {
          box.append(DiffView(diff: diff).makeView(in: context))
        } else {
          box.append(
            CodeBlockView(code: section.text, language: nil, maxLines: 30).makeView(in: context))
        }
      } else {
        box.append(contentLabel(section.text, font: context.font(.callout), selectable: true))
      }
      stack.append(box.named("activity-detail-\(rowID)-\(section.id)"))
    }
    if sections.count > maxSections {
      stack.append(
        contentLabel(
          "\(sections.count - maxSections) more sections are available in the web app.",
          font: context.font(.caption1), color: .secondaryText))
    }
    return stack
  }
}

// MARK: - ActivityRowViews

struct ActivityRowView: Equatable {
  let row: Row

  func makeView(in context: NativeViewContext) -> NativeView {
    if row.activity != nil, let step = TranscriptWorkedContent.Step(.activity(row)) {
      return TranscriptInlineStep(step, in: context)
    }
    let activity = row.activity ?? Activity(kind: .unknown, title: "Activity", summary: row.text)
    switch activity.kind {
    case .reasoning: return ReasoningRowView(row: row, activity: activity).makeView(in: context)
    case .terminal: return terminal(activity, in: context)
    case .error: return ErrorRowView(row: row, activity: activity).makeView(in: context)
    case .retry: return retry(activity, in: context)
    case .sidechat: return sideChat(activity, in: context)
    case .answeredDecision:
      return AnsweredDecisionRow(row: row, activity: activity).makeView(in: context)
    case .systemNotice:
      return SystemNoticeRowView(row: row, activity: activity).makeView(in: context)
    case .subagentMarker, .taskMarker:
      return ActivityMarkerRowView(row: row, activity: activity).makeView(in: context)
    case .unknown, .compaction, .routing, .command, .resource, .file, .policy, .clientTask,
      .browser,
      .toolCall, .toolResult, .nativeTool:
      return recorded(activity, in: context)
    }
  }

  private func retry(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let label = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    label.append(contentLabel(activity.title, font: context.font(.callout, weight: .medium)))
    if !activity.summary.isEmpty {
      label.append(
        contentLabel(activity.summary, font: context.font(.caption1), color: .secondaryText))
    }
    let icon =
      row.isStreaming
      ? LiveIndicator.makeView(in: context)
      : contentIcon("arrow.clockwise", color: Theme.warning.resolve(in: context))
    return TurnStatusRow.make(glyph: icon, label: label).named("retry-\(row.id)")
  }

  private func terminal(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let input = activity.detail("input")
    let stdout = activity.detail("stdout")
    let stderr = activity.detail("stderr")
    let hasOutput = stdout?.isEmpty == false || stderr?.isEmpty == false
    let expanded = RowDisclosure(context).binding("terminal-\(row.id)")
    let stack = ObservedContent {
      let card = NativeStack(.vertical)
      card.backdrop = ThemeBackdrop(
        .card(tint: .codeSurface, stroke: .border), in: context, radius: Theme.Radius.medium)
      let title =
        input.flatMap { $0.isEmpty ? nil : "$ \($0)" }
        ?? (hasOutput ? "Terminal output" : "Terminal (no output)")
      let header = ExpandableHeader(
        isExpanded: expanded, systemImage: "apple.terminal", tint: .success,
        title: title, titleLineLimit: 1, monospacedTitle: true, isEnabled: hasOutput,
        identifier: "terminal-toggle-\(row.id)",
        accessory: row.isStreaming ? LiveIndicator.makeView(in: context) : nil)
      card.append(header.makeView(in: context))
      if expanded.value {
        let output = NativeStack(
          .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
        for (line, color) in [(stdout, NativeColor.primaryText), (stderr, NativeColor.systemRed)] {
          guard let line, !line.isEmpty else { continue }
          let label = contentLabel(line, font: Theme.codeFont, color: color, selectable: true)
          output.append(NativeScrollPane(content: label, axis: .horizontal))
        }
        output.append(
          contentLabel(
            "Recorded output. Nothing runs on this device.", font: context.font(.caption2),
            color: .secondaryText))
        card.append(output)
      }
      return card
    }
    return ContentMenuHost(stack) { _ in
      var items: [TabMenuEntry] = []
      if let input {
        items.append(
          .action(.init(title: "Copy Command", symbol: "doc.on.doc") { Pasteboard.copy(input) }))
      }
      if let stdout {
        items.append(
          .action(.init(title: "Copy Output", symbol: "doc.on.doc") { Pasteboard.copy(stdout) }))
      }
      return items
    }.named("terminal-\(row.id)")
  }

  private func sideChat(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let box = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(contentIcon("bubble.left.and.text.bubble.right"))
    line.append(
      contentLabel(
        "Side question", font: context.font(.caption1, weight: .semibold), color: .secondaryText),
      share: 1)
    if let open = context.conversationActions.openSideChat {
      let button = ContentAction(
        "Open in Tab", symbol: "rectangle.portrait.and.arrow.right", iconOnly: true, in: context
      ) { open(row) }
      button.explain("Open this side question in its own tab")
      line.append(button.named("sidechat-open-tab-\(row.id)"))
    }
    box.append(line)
    if let question = activity.detail("question") {
      box.append(
        contentLabel(question, font: context.font(.body, weight: .medium), selectable: true))
    }
    if let answer = activity.detail("answer") {
      box.append(MarkdownView(answer).makeView(in: context))
    } else if !activity.summary.isEmpty {
      box.append(
        contentLabel(activity.summary, font: context.font(.callout), color: .secondaryText))
    }
    let group = NativeStack(.horizontal)
    group.append(contentDivider(vertical: true), fixed: 3)
    group.append(box, share: 1)
    return group.named("sidechat-\(row.id)")
  }

  private func recorded(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let unknown = activity.kind == .unknown
    let compacted = activity.kind == .compaction
    let prefix = unknown ? "unknown" : (compacted ? "compaction" : "activity")
    let key = "\(prefix)-\(row.id)"
    let disclosure = RowDisclosure(context).binding(key)
    let color: ThemeColor =
      if activity.isFailure { .failure } else if activity.kind == .policy {
        .warning
      } else if activity.kind == .routing { .system(.systemPurple) } else { .secondary }
    return ObservedContent {
      let stack = NativeStack(.vertical)
      let tail = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      if unknown || compacted {
        stack.backdrop = ThemeBackdrop(
          .card(stroke: .border), in: context, radius: Theme.Radius.medium)
      }
      if unknown {
        tail.append(
          contentLabel("Unsupported", font: context.font(.caption1), color: .secondaryText))
      } else if let status = activity.status, !status.isEmpty, !activity.isFailure {
        tail.append(
          contentLabel(
            status.replacingOccurrences(of: "_", with: " ").capitalized,
            font: context.font(.caption1), color: .secondaryText))
      }
      if activity.isFailure || row.isStreaming {
        tail.append(
          ActivityStatusView(isRunning: row.isStreaming, isFailure: activity.isFailure).makeView(
            in: context))
      }
      stack.append(
        ExpandableHeader(
          isExpanded: disclosure, systemImage: activity.kind.systemImage, tint: color,
          title: unknown && activity.title.isEmpty ? "Unsupported item" : activity.title,
          subtitle: unknown && activity.summary.isEmpty
            ? "This item type is not supported in the app yet." : activity.summary,
          monospacedSubtitle: activity.kind == .command,
          isEnabled: !activity.details.isEmpty || !row.attachments.isEmpty,
          identifier: "\(prefix)-toggle-\(row.id)", accessory: tail
        ).makeView(in: context))
      if disclosure.value {
        stack.append(details(activity, in: context))
      }
      return stack.named(key)
    }
  }

  private func details(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let details = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    if [.browser, .clientTask].contains(activity.kind) {
      details.append(
        contentLabel(
          "Recorded activity only. Nothing runs on this device.", font: context.font(.caption1),
          color: .secondaryText))
    }
    details.append(
      DetailSectionsView(sections: activity.details, rowID: row.id).makeView(in: context))
    if !row.attachments.isEmpty {
      details.append(AttachmentStrip(attachments: row.attachments).makeView(in: context))
    }
    return details
  }
}

nonisolated extension FailureRecovery {
  /// The error row's recovery button, in both transcript styles.
  var title: String { self == .continue ? "Retry" : "Resume" }
  var help: String {
    self == .continue ? "Continue the turn from where it stopped" : "Restart the agent and continue"
  }
}

// MARK: - AnsweredDecisionRow

struct AnsweredDecisionRow {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    stack.append(makeHeader(in: context))
    for detail in activity.details {
      if detail.id == "plan" {
        stack.append(
          contentDisclosure(
            detail.title, expanded: RowDisclosure(context).binding("answer-plan-\(row.id)"),
            in: context
          ) {
            MarkdownView(detail.text).makeView(in: context)
          })
      } else {
        stack.append(
          contentLabel(detail.title, font: context.font(.caption1), color: .secondaryText))
        if detail.id.hasPrefix("question-") {
          stack.append(SubmittedAnswerText(values: [detail.text]).makeView(in: context))
        } else {
          stack.append(contentLabel(detail.text, font: context.font(.callout), selectable: true))
        }
      }
    }
    return stack.named("answered-decision-\(row.id)")
  }

  func makeHeader(in context: NativeViewContext) -> NativeStack {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(contentIcon(activity.status == "declined" ? "xmark.circle" : "checkmark.circle"))
    line.append(
      contentLabel(activity.title, font: context.font(.callout, weight: .semibold)), share: 1)
    let harness = HarnessAppearance(harness: row.agent)
    if harness.identifier != "fallback" {
      line.append(contentLabel(harness.label, font: context.font(.caption1), color: .secondaryText))
    }
    return line
  }
}

// MARK: - ErrorRowView

/// A failed turn's card, as the web's error block: the core's headline (the runner's title or
/// the failure code's sentence), the message, why it failed and the next step, then the actions
/// the failure allows (Retry or Resume, a fork for failures only a new session gets past, copying
/// the recovery command). Notices and spent budgets read neutral instead of as failures.
struct ErrorRowView {
  let row: Row
  let activity: Activity
  static func forkLabel(code: String?) -> String? {
    switch code {
    case "workspace_missing": "Continue in Another Directory\u{2026}"
    case "session_agent_missing", "codex_compaction_model_failed": "Fork Session\u{2026}"
    default: nil
    }
  }

  /// The workspace is gone: the fork continues in another directory.
  static func isWorkspaceMissing(_ activity: Activity) -> Bool {
    activity.detail("code") == "workspace_missing"
  }

  static func isNeutral(_ activity: Activity) -> Bool { activity.status == "info" }
  private var isNeutral: Bool { Self.isNeutral(activity) }
  private var tint: ThemeColor { isNeutral ? Theme.secondary : Theme.failure }
  /// The message under the headline, unless the headline already says it.
  static func message(for activity: Activity) -> String? {
    activity.summary.isEmpty || activity.summary == activity.title ? nil : activity.summary
  }
  /// The sections shown inline; the rest stay under Details.
  private static let inlineDetails: Set<String> = ["message", "cause", "remediation"]

  static func diagnostics(for activity: Activity) -> [DetailSection] {
    activity.details.filter { !inlineDetails.contains($0.id) }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let box = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    box.backdrop = ThemeBackdrop(
      .card(tint: tint, stroke: tint.opacity(0.35)), in: context, radius: Theme.Radius.medium)
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    line.append(
      contentIcon(
        isNeutral ? "info.circle.fill" : "exclamationmark.octagon.fill",
        color: tint.resolve(in: context)))
    let body = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
    body.append(contentLabel(activity.title, font: context.font(.callout, weight: .semibold)))
    if let message = Self.message(for: activity) {
      body.append(contentLabel(message, font: context.font(.callout), selectable: true))
    }
    if let cause = activity.detail("cause") {
      body.append(contentLabel(cause, font: context.font(.callout), color: .secondaryText))
    }
    if let remediation = activity.detail("remediation") {
      body.append(contentLabel(remediation, font: Theme.codeFont, selectable: true))
    }
    line.append(body, share: 1)
    line.append(
      contentCopy(row.text.isEmpty ? activity.summary : row.text, label: "Copy error", in: context))
    box.append(line)
    let actions = FlowLayout(spacing: Theme.Spacing.small)
    if let recovery = activity.recovery, let retry = context.conversationActions.retryFailedTurn {
      let button = ContentAction(recovery.title, in: context) { retry(row) }
      button.explain(recovery.help)
      actions.addSubview(button.named("error-retry-\(row.id)"))
    }
    let links = ErrorRecoveryLinks(row: row, activity: activity).makeView(in: context)
    if !links.subviews.isEmpty { actions.addSubview(links) }
    if let remediation = activity.detail("remediation") {
      actions.addSubview(
        contentCopy(remediation, label: "Copy Recovery Command", showsLabel: true, in: context)
          .named("error-copy-recovery-\(row.id)"))
    }
    if !actions.subviews.isEmpty { box.append(actions) }
    let diagnostics = Self.diagnostics(for: activity)
    if !diagnostics.isEmpty {
      box.append(
        contentDisclosure(
          "View Diagnostics", expanded: RowDisclosure(context).binding("error-\(row.id)"),
          in: context
        ) {
          DetailSectionsView(sections: diagnostics, rowID: row.id).makeView(in: context)
        })
    }
    box.describeContent("\(isNeutral ? "Notice" : "Error"): \(activity.title)")
    return box.named("error-\(row.id)")
  }
}

// MARK: - ErrorSignInActions

/// What asking the session's host for its live sign-in found.
nonisolated public enum SignInOutcome: Hashable, Sendable {
  /// The sign-in page opened; `code` is the one-time code it asks for, when there is one.
  case opened(code: String?)
  /// The terminal no longer waits on a sign-in.
  case notPending
  /// The host could not be reached.
  case failed(String)
}

/// A pending sign-in's actions on its error card (the web's `error-remediation-actions`): open
/// the link the terminal shows now, fetched at click time because a saved one goes stale, then
/// copy its one-time code.
struct ErrorSignInActions {
  let rowID: String
  let openSignIn: @MainActor () async -> SignInOutcome
  static let pendingCodes: Set<String> = ["databricks_sign_in_pending"]

  func makeView(in context: NativeViewContext) -> NativeView {
    SignInPanel(model: self, context: context)
  }

  static func display(_ outcome: SignInOutcome, previousCode: String?) -> (String?, String?) {
    switch outcome {
    case .opened(let code):
      (code, nil)
    case .notPending:
      // A code fetched earlier belongs to a prompt that is gone.
      (nil, "No sign-in is pending in the terminal any more. Try sending your message again.")
    case .failed(let message):
      (previousCode, "Could not reach the host for a fresh link: \(message)")
    }
  }
}

/// The error card's sign-in link and fork, for the CLI transcript's error line, which shows
/// Retry on its own.
private final class SignInPanel: NativeSlot {
  private let model: ErrorSignInActions
  private let context: NativeViewContext
  private var request: Task<Void, Never>?
  private var code: String?
  private var note: String?

  init(model: ErrorSignInActions, context: NativeViewContext) {
    self.model = model
    self.context = context
    super.init(frame: .zero)
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  isolated deinit { request?.cancel() }

  private func refresh() {
    let box = NativeStack(.vertical, spacing: Theme.Spacing.small)
    let line = FlowLayout(spacing: Theme.Spacing.small)
    let button = ContentAction(
      request == nil ? "Open Sign-In Link" : "Fetching Link…", symbol: "arrow.up.forward.square",
      in: context
    ) { [weak self] in
      self?.fetch()
    }
    button.isEnabled = request == nil && context.isEnabled
    line.addSubview(button.named("error-sign-in-\(model.rowID)"))
    if let code {
      line.addSubview(
        contentCopy(code, label: "Copy Code \(code)", showsLabel: true, in: context).named(
          "error-sign-in-code-\(model.rowID)"))
    }
    box.append(line)
    if let note {
      box.append(
        contentLabel(note, font: context.font(.callout), color: .secondaryText).named(
          "error-sign-in-note-\(model.rowID)"))
    }
    content = box
  }

  private func fetch() {
    guard request == nil else { return }
    note = nil
    request = Task { [weak self, model] in
      let outcome = await model.openSignIn()
      guard let self, !Task.isCancelled else { return }
      self.request = nil
      (self.code, self.note) = ErrorSignInActions.display(outcome, previousCode: self.code)
      self.refresh()
    }
    refresh()
  }
}

struct ErrorRecoveryLinks {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let actions = context.conversationActions
    let code = activity.detail("code")
    let stack = FlowLayout(spacing: Theme.Spacing.small)
    if let open = actions.openSignIn, ErrorSignInActions.pendingCodes.contains(code ?? "") {
      stack.addSubview(ErrorSignInActions(rowID: row.id, openSignIn: open).makeView(in: context))
    }
    if let label = ErrorRowView.forkLabel(code: code), let fork = actions.forkToRecover {
      let elsewhere = ErrorRowView.isWorkspaceMissing(activity)
      stack.addSubview(
        ContentAction(label, symbol: elsewhere ? "folder" : "arrow.triangle.branch", in: context) {
          fork(elsewhere)
        }.named("error-fork-\(row.id)"))
    }
    return stack
  }
}

// MARK: - TranscriptMarkerViews

/// What a marker row says, shared by the chat and CLI styles.
nonisolated enum TranscriptMarker {
  /// The symbol a `[System: …]` notice shows for its kind (the web's `SystemMessageView`).
  static func noticeSymbol(_ kind: String?) -> String {
    switch kind {
    case "task_completed": "checkmark.circle"
    case "task_failed": "exclamationmark.circle"
    case "task_cancelled", "interrupted": "nosign"
    case "timer_fired": "bell"
    case "terminal_idle": "apple.terminal"
    default: "info.circle"
    }
  }

  static let noticeLineLimit = 24

  static func noticeKey(_ rowID: String) -> String { "notice-\(rowID)" }

  /// A notice's body, when it has one worth opening.
  static func noticeBody(_ activity: Activity) -> String? {
    guard let body = activity.detail("body"),
      !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return body
  }

  /// The session a sub-agent marker opens.
  static func childSession(_ activity: Activity) -> String? {
    guard activity.kind == .subagentMarker else { return nil }
    return activity.detail("session")
  }

  /// A task marker that waits for the reader ("Waiting for you on …").
  static func waitsForReader(_ activity: Activity) -> Bool {
    activity.kind == .taskMarker && activity.status == "needs_input"
  }

  /// A plan line ("Made a plan: …"), which opens the Tasks tab.
  static func isPlanLine(_ activity: Activity) -> Bool {
    activity.kind == .taskMarker && activity.status == "plan"
  }

  /// The task a task marker is about.
  static func task(_ activity: Activity) -> String? {
    guard activity.kind == .taskMarker, !isPlanLine(activity) else { return nil }
    return activity.detail("task")
  }

  /// The CLI style's Show in Tasks for a plan line or a task the tab still lists.
  @MainActor
  static func tasksAction(_ activity: Activity, rowID: String, links: TaskMarkerLinks?)
    -> CLIAction?
  {
    guard let links else { return nil }
    let listed = links.listed()
    guard listed.isShown else { return nil }
    let task = Self.task(activity)
    guard isPlanLine(activity) || task.map(listed.contains) == true else { return nil }
    return CLIAction(
      title: "Show in Tasks", systemImage: "checklist",
      identifier: "task-marker-open-\(rowID)", perform: { links.open(task) })
  }

  /// Why a task marker links nowhere: its plan, or the agent's list, dropped the task.
  static func droppedNote(_ activity: Activity) -> String {
    let list = activity.detail("list") == "The agent's tasks" ? "task list" : "plan"
    let note = activity.detail("text").map { "\($0) \u{00B7} " } ?? ""
    return "\(note)No longer in the \(list)"
  }
}

/// A runtime `[System: …]` notice, as the web's `SystemMessageView` shows it: centered and
/// muted, its kind's symbol and "System: <label>", its body opening under it.
struct SystemNoticeRowView {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = TranscriptMarker.noticeBody(activity)
    let expanded = RowDisclosure(context).binding(TranscriptMarker.noticeKey(row.id))
    return ObservedContent {
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
      stack.append(
        ExpandableHeader(
          isExpanded: expanded, systemImage: TranscriptMarker.noticeSymbol(activity.status),
          title: activity.title, titleLead: "System:", isEnabled: body != nil,
          identifier: "system-notice-toggle-\(row.id)"
        ).makeView(in: context))
      if let body, expanded.value {
        let detail = NativeStack(
          .vertical, insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
        detail.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
        detail.append(
          contentLabel(
            body, font: context.font(.callout), color: .secondaryText,
            lines: TranscriptMarker.noticeLineLimit, selectable: true))
        stack.append(detail)
      }
      return stack.named("system-notice-\(row.id)")
    }
  }
}

struct ActivityMarkerRowView {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let links = context.taskMarkerLinks
    let actions = context.conversationActions
    return ObservedContent {
      let listed = links?.listed() ?? .hidden
      let color = TranscriptMarker.waitsForReader(activity) ? Theme.brandAccent : Theme.secondary
      let line = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.extraSmall),
        alignment: .center)
      line.append(contentDivider(), share: 1)
      line.append(contentIcon(activity.kind.systemImage))
      if TranscriptMarker.isPlanLine(activity), listed.isShown {
        let button = ContentAction(activity.title, in: context) { links?.open(nil) }
        button.explain("Show the tasks")
        line.append(button.named("task-marker-open-\(row.id)"))
      } else {
        line.append(
          contentLabel(
            activity.title, font: context.font(.callout), color: color.resolve(in: context)))
        if let task = TranscriptMarker.task(activity), listed.isShown {
          if listed.contains(task) {
            let button = ContentAction(activity.summary, in: context) { links?.open(task) }
            button.explain("Show \(activity.summary) in Tasks")
            line.append(button.named("task-marker-open-\(row.id)"))
          } else {
            let text = contentLabel(activity.summary, font: context.font(.callout))
            text.explain(TranscriptMarker.droppedNote(activity))
            line.append(text)
          }
        } else if !activity.summary.isEmpty {
          if let session = TranscriptMarker.childSession(activity),
            let open = actions.openChild ?? actions.openSession
          {
            let button = ContentAction(activity.summary, in: context) { open(session) }
            button.explain("Open \(activity.summary)")
            line.append(button.named("subagent-marker-open-\(row.id)"))
          } else {
            line.append(contentLabel(activity.summary, font: context.font(.callout)))
          }
        }
      }
      line.append(contentDivider(), share: 1)
      line.describeContent(row.text)
      return line.named(
        activity.kind == .subagentMarker ? "subagent-marker-\(row.id)" : "task-marker-\(row.id)")
    }
  }
}
