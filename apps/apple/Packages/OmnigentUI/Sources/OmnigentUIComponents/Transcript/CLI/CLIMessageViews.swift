import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  private enum MarkdownOutputRenderingOption: NativeContextKey {
    static let defaultValue = OutputRendering.rich
  }
  var markdownOutputRendering: OutputRendering {
    get { self[MarkdownOutputRenderingOption.self] }
    set { self[MarkdownOutputRenderingOption.self] = newValue }
  }
}

struct CLIOutputText {
  let text: String
  let isStreaming: Bool
  var linkedText: LinkedChatText?
  func makeView(in context: NativeViewContext) -> NativeView {
    switch context.transcriptAppearance.outputRendering {
    case .plain:
      return CLISourceText(
        text: text, isStreaming: isStreaming, referenceSpans: linkedText?.spans ?? []
      ).makeView(in: context)
    case .styled:
      return CLIStyledMarkdown(text: linkedText?.markdown ?? text, isStreaming: isStreaming)
        .makeView(in: context)
    case .rich:
      let body = MarkdownView(text, isStreaming: isStreaming, linkedText: linkedText).makeView(
        in: context)
      guard isStreaming else { return body }
      return NativeStack(.vertical, views: [body, Self.cursor(in: context)])
    }
  }
  static func cursor(in context: NativeViewContext) -> NativeView {
    contentLabel(
      CLICursor.glyph, font: context.cliFont(),
      color: context.cliPalette.body.color.applyingOpacity(0.75))
  }
}

struct CLIUserBand: Equatable {
  let row: Row
  let decoration: MessageDecoration
  func makeView(in context: NativeViewContext) -> NativeView {
    let awaiting = row.awaitingAgentSince != nil
    let host = MessageActionsHost(
      row: row, pinned: awaiting, showsOnTouch: decoration.showsActions || awaiting, in: context
    ) { values, focus in
      let band = NativeStack(
        .vertical, insets: .init(horizontal: 0, vertical: CLIMetrics.bandPadding))
      band.backdrop = ThemeBackdrop(
        .card(tint: .system(values.cliPalette.band.color)), in: values, radius: 0)
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      if let origin = row.originSessionId {
        stack.append(originContent(origin, in: values))
      } else if !row.text.isEmpty {
        stack.append(prompt(in: values))
      }
      appendMessageDetails(row, to: stack, in: values)
      if let outcome = row.startupDelivery {
        stack.append(StartupDeliveryLabel(outcome: outcome, rowID: row.id).makeView(in: values))
      }
      band.append(
        CLIMarkedContent(
          stack, marker: values.cliMarker("›", color: values.cliPalette.prompt), in: values))
      let actions = MessageActionRow(
        row: row, actions: values.conversationActions, timestamp: decoration.timestamp, focus: focus
      ).makeView(in: values)
      if awaiting {
        band.fade(0.7)
        return NativeStack(.vertical, spacing: Theme.Spacing.extraSmall, views: [band, actions])
      }
      return attachCLIActions(actions, to: band, in: values)
    }
    host.describeContent(speaker)
    return host.named("message-\(row.id)")
  }
  private func originContent(_ session: String, in context: NativeViewContext) -> NativeView {
    let expanded = RowDisclosure(context).binding(SessionOrigin.disclosureKey(row.id))
    return ObservedContent(
      reading: { expanded.value },
      render: { shown in
        guard shown else {
          return CollapsedSessionMessage(
            sessionID: session, preview: SessionOrigin.preview(row.text)
          ) { expanded.value = true }.makeView(in: context)
        }
        let header = SessionOriginHeader(sessionID: session) { expanded.value = false }.makeView(
          in: context)
        if row.text.isEmpty { return header }
        return NativeStack(
          .vertical, spacing: Theme.Spacing.small, views: [header, prompt(in: context)])
      })
  }
  private func prompt(in context: NativeViewContext) -> NativeView {
    CLIUserText(
      text: UserPrompt.source(row), references: decoration.promptReferences,
      tintsCommand: row.originSessionId == nil && row.attachments.isEmpty
        && QuestionReplyMarkdown.text(row.questionReplies) == nil
    ).makeView(in: context)
  }
  private var speaker: String {
    if row.originSessionId != nil { return "Another session said" }
    return decoration.showsAvatar ? "\(row.author ?? "Someone") said" : "You said"
  }
}

struct CLIAssistantBlock: Equatable {
  let row: Row
  let decoration: MessageDecoration
  func makeView(in context: NativeViewContext) -> NativeView {
    MessageActionsHost(row: row, pinned: false, showsOnTouch: decoration.showsActions, in: context)
    { values, focus in
      let stack = NativeStack(.vertical, spacing: CLIFontSize(values).line)
      if row.text.isEmpty, row.isStreaming {
        let cursor = CLIOutputText.cursor(in: values)
        cursor.describeContent("Preparing a reply")
        stack.append(cursor)
      } else {
        stack.append(
          CLIOutputText(
            text: row.text, isStreaming: row.isStreaming, linkedText: decoration.linkedText
          ).makeView(in: values).named("message-text-\(row.id)"))
      }
      appendMessageDetails(row, to: stack, in: values)
      let body = CLIMarkedContent(
        stack, marker: values.cliMarker("•", color: values.cliPalette.bullet), in: values)
      guard !row.isStreaming else { return body }
      let actions = MessageActionRow(
        row: row, actions: values.conversationActions, timestamp: decoration.timestamp, focus: focus
      ).makeView(in: values)
      return attachCLIActions(actions, to: body, appendingTo: stack, in: values)
    }.named("message-\(row.id)")
  }
}

private func appendMessageDetails(_ row: Row, to stack: NativeStack, in context: NativeViewContext)
{
  if !row.attachments.isEmpty {
    stack.append(AttachmentStrip(attachments: row.attachments).makeView(in: context))
  }
  if let activity = row.activity {
    stack.append(UnsupportedContentView(activity: activity, rowID: row.id).makeView(in: context))
  }
  if row.interrupted {
    let label = contentLabel(
      "⎿ Interrupted", font: context.cliFont(), color: context.cliPalette.dim.color)
    label.describeContent("Interrupted")
    stack.append(label.named("message-interrupted-\(row.id)"))
  }
}

nonisolated enum CLIBlock: Hashable, Sendable, Identifiable {
  case segment(TurnSegment)
  case footer(id: String, text: String)
  var id: String {
    switch self {
    case .segment(let segment): segment.id
    case .footer(let id, _): "footer:\(id)"
    }
  }
}

nonisolated enum CLILayout {
  static func blocks(
    _ segments: [TurnSegment], durations: [String: TimeInterval], timestamps: [String: Date],
    isRunning: Bool, closesLastTurn: Bool = false, now: Date = Date()
  ) -> [CLIBlock] {
    var blocks: [CLIBlock] = []
    var turn: [TurnSegment] = []
    func flush(isLast: Bool) {
      guard !turn.isEmpty else { return }
      blocks += turn.map(CLIBlock.segment)
      let isLive = isLast && (isRunning || turn.contains(where: \.isStreaming))
      if !isLive, let last = turn.last,
        let text = footer(turn, durations: durations, timestamps: timestamps, now: now)
      {
        blocks.append(.footer(id: last.id, text: text))
      }
      turn.removeAll(keepingCapacity: true)
    }
    for segment in segments {
      if segment.isTurnBoundary {
        flush(isLast: false)
        blocks.append(.segment(segment))
      } else {
        turn.append(segment)
      }
    }
    flush(isLast: !closesLastTurn)
    return blocks
  }
  static func footer(
    _ turn: [TurnSegment], durations: [String: TimeInterval], timestamps: [String: Date], now: Date
  ) -> String? {
    let items = turn.flatMap(\.items)
    let duration = items.lazy.compactMap(\.responseID).compactMap { durations[$0] }.first
    let finished = items.flatMap(\.rows).reversed().lazy.compactMap {
      timestamps[$0.id] ?? $0.createdAt
    }.first
    let parts = [
      duration.map { "Worked for \(TurnLayout.duration($0))" },
      finished.map { MessageTimestamp.format($0, now: now) },
    ].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: " \u{2022} ")
  }
}

extension TurnSegment {
  nonisolated var isUserMessage: Bool {
    if case .item(let item) = self { return item.isUserMessage }
    return false
  }
  nonisolated var isTurnBoundary: Bool {
    if case .item(let item) = self { return item.isTurnBoundary }
    return false
  }
  nonisolated var isStreaming: Bool {
    switch self {
    case .item(let item): item.isStreaming
    case .worked(_, _, let items, let isLive): isLive || items.contains(where: \.isStreaming)
    }
  }
  nonisolated var items: [TranscriptItem] {
    switch self {
    case .item(let item): [item]
    case .worked(_, _, let items, _): items
    }
  }
}

struct CLIBlockView: Equatable {
  let block: CLIBlock
  let decorations: [String: MessageDecoration]
  func makeView(in context: NativeViewContext) -> NativeView {
    var values = context
    values.markdownOutputRendering = context.transcriptAppearance.outputRendering
    let content: NativeView =
      switch block {
      case .segment(.item(let item)):
        CLIItemView(item: item, decorations: decorations).makeView(in: values)
      case .segment(.worked(let id, _, let items, let isLive)):
        CLIWorkGroup(id: id, items: items, isLive: isLive, decorations: decorations).makeView(
          in: values)
      case .footer(_, let text):
        contentLabel(text, font: values.cliFont(), color: values.cliPalette.dim.color)
      }
    return content.countsRenders("row")
  }
}

struct CLIAction: Identifiable {
  let title: String
  let systemImage: String
  let identifier: String
  let perform: @MainActor () -> Void
  var id: String { identifier }
  var entry: TabMenuEntry {
    .action(.init(title: title, symbol: systemImage, identifier: identifier, run: perform))
  }
}

#if os(macOS)
  private func attachCLIActions(
    _ actions: NativeView, to body: NativeView, appendingTo stack: NativeStack? = nil,
    in values: NativeViewContext
  ) -> NativeView { CLIActionOverlay(body, buttons: actions) }
  extension NativeView {
    func cliActions(
      _ actions: [CLIAction], trailingClearance: CGFloat = 0, in context: NativeViewContext
    ) -> NativeView {
      guard !actions.isEmpty else { return self }
      let controls = NativeStack(
        .horizontal, spacing: Theme.Spacing.tiny,
        insets: .init(horizontal: Theme.Spacing.extraSmall, vertical: 0))
      controls.backdrop = ThemeBackdrop(
        .card(
          tint: .system(context.cliPalette.composerBand.color),
          stroke: .system(context.cliPalette.rule.color)), in: context, radius: 6)
      for action in actions {
        controls.append(
          ContentAction(
            action.title, symbol: action.systemImage, iconOnly: true, in: context,
            action: action.perform
          ).named(action.identifier))
      }
      let view = CLIActionOverlay(
        self, actions: actions, buttons: controls, trailingClearance: trailingClearance)
      view.hidesUntilFocused = true
      return view
    }
  }

  final class CLIActionOverlay: ContentMenuHost {
    private let buttons: NativeView
    private let trailingClearance: CGFloat
    var hidesUntilFocused = false { didSet { buttons.isHidden = hidesUntilFocused } }
    init(
      _ body: NativeView, actions: [CLIAction] = [], buttons: NativeView,
      trailingClearance: CGFloat = 0
    ) {
      (self.buttons, self.trailingClearance) = (buttons, trailingClearance)
      super.init(body) { _ in actions.map(\.entry) }
      addSubview(buttons)
    }
    required init?(coder: NSCoder) { nil }
    override func arrange(in rect: CGRect) {
      super.arrange(in: rect)
      let fit = buttons.contentSizeThatFits(width: max(0, rect.width - trailingClearance))
      buttons.place(
        in: CGRect(
          x: isLayoutRightToLeft
            ? rect.minX + trailingClearance : rect.maxX - fit.width - trailingClearance,
          y: rect.minY, width: fit.width, height: fit.height))
    }
    override var acceptsFirstResponder: Bool { hidesUntilFocused }
    override func becomeFirstResponder() -> Bool {
      buttons.isHidden = false
      requestLayout()
      return true
    }
    override func resignFirstResponder() -> Bool {
      Task { @MainActor [weak self] in
        guard let self, hidesUntilFocused else { return }
        buttons.isHidden =
          (unsafe window?.firstResponder as? NativeView)?.isDescendant(of: self) != true
      }
      return true
    }
  }
#else
  private func attachCLIActions(
    _ actions: NativeView, to body: NativeView, appendingTo stack: NativeStack? = nil,
    in values: NativeViewContext
  ) -> NativeView {
    guard values.messageActionsRevealed else { return body }
    if let stack {
      stack.append(actions)
      return body
    }
    return NativeStack(.vertical, views: [body, actions])
  }

  extension NativeView {
    func cliActions(
      _ actions: [CLIAction], trailingClearance: CGFloat = 0, in context: NativeViewContext
    ) -> NativeView {
      guard !actions.isEmpty else { return self }
      let button: NativeView =
        if actions.count == 1, let action = actions.first {
          ContentAction(
            action.title, symbol: action.systemImage, iconOnly: true, in: context,
            action: action.perform
          ).named("\(action.identifier)-touch")
        } else {
          contentMenu("Actions", in: context) { actions.map(\.entry) }.named(
            "\(actions.first?.identifier ?? "cli")-more")
        }
      let stack = NativeStack(.horizontal, alignment: .start)
      stack.append(self, share: 1)
      stack.append(button, fixed: Theme.Control.target)
      return ContentMenuHost(stack) { _ in actions.map(\.entry) }
    }
  }
#endif

struct CLIActivityLine: Equatable {
  let row: Row
  private func recovery(_ activity: Activity, in context: NativeViewContext) -> CLIAction? {
    guard let recovery = activity.recovery, let retry = context.conversationActions.retryFailedTurn
    else { return nil }
    let row = row
    return CLIAction(
      title: recovery.title, systemImage: "arrow.clockwise", identifier: "error-retry-\(row.id)",
      perform: { retry(row) })
  }
  func makeView(in context: NativeViewContext) -> NativeView {
    guard let activity = row.activity,
      ![.sidechat, .unknown, .answeredDecision].contains(activity.kind)
    else { return ActivityRowView(row: row).makeView(in: context) }
    let expanded = RowDisclosure(context).binding("cli-activity-\(row.id)")
    if hasDetails {
      return ObservedContent(
        reading: { expanded.value },
        render: { _ in body(activity, expanded: expanded, in: context) })
    }
    return body(activity, expanded: .constant(false), in: context)
  }
  private func body(
    _ activity: Activity, expanded: NativeValue<Bool>, in context: NativeViewContext
  ) -> NativeView {
    let palette = context.cliPalette
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
    if activity.kind != .terminal || !isOutputOnly(activity) {
      stack.append(
        CLIBulletLine(
          line: line(activity, palette: palette),
          marker: activity.isFailure ? palette.failure : nil, isLive: row.isStreaming,
          glyph: activity.kind == .error ? CLIBullet.error : CLIBullet.glyph,
          spokenPrefix: activity.kind == .error ? "Error: " : ""
        ).makeView(in: context))
    }
    if activity.kind == .terminal {
      if let stdout = activity.detail("stdout"), !stdout.isEmpty {
        stack.append(CLIOutputTree(text: stdout).makeView(in: context))
      }
      if let stderr = activity.detail("stderr"), !stderr.isEmpty {
        stack.append(CLIOutputTree(text: stderr, color: \.failure).makeView(in: context))
      }
    }
    let inset = ContentInsets(leading: CLIFontSize(context).character * 2)
    if let retry = recovery(activity, in: context) {
      let button = ContentAction(
        retry.title, symbol: retry.systemImage, in: context, action: retry.perform)
      button.explain(activity.recovery?.help ?? retry.title)
      stack.append(NativeStack(.horizontal, insets: inset, views: [button.named(retry.identifier)]))
    }
    if activity.kind == .error {
      stack.append(
        NativeStack(
          .vertical, insets: inset,
          views: [ErrorRecoveryLinks(row: row, activity: activity).makeView(in: context)]))
    }
    if expanded.value { stack.append(details(activity, in: context)) }
    return stack.cliActions(
      Self.actions(for: row, isExpanded: expanded.value, in: context) { expanded.value.toggle() },
      in: context
    ).named(identifier(activity))
  }
  nonisolated static func markerLine(_ activity: Activity, isStreaming: Bool, palette: CLIPalette)
    -> CLILineText?
  {
    var line = CLILineText()
    switch activity.kind {
    case .reasoning:
      if let preview = ReasoningText.preview(activity, isStreaming: isStreaming) {
        line.append("Thinking:", palette.dim, bold: true)
        line.append(" \(preview)", palette.dim)
      } else {
        line.append(isStreaming ? "Thinking\u{2026}" : "Thought", palette.dim)
      }
    case .systemNotice:
      line.append("System:", palette.dim, bold: true)
      line.append(" \(activity.title)", palette.dim)
    case .subagentMarker, .taskMarker:
      let waits = TranscriptMarker.waitsForReader(activity)
      line.append(activity.title, waits ? palette.needsYou : palette.dim)
      if !activity.summary.isEmpty {
        line.append(" ")
        line.append(activity.summary, palette.strong)
      }
    default: return nil
    }
    return line
  }
  private func line(_ activity: Activity, palette: CLIPalette) -> CLILineText {
    if let line = Self.markerLine(activity, isStreaming: row.isStreaming, palette: palette) {
      return line
    }
    var line = CLILineText()
    switch activity.kind {
    case .terminal:
      line.append("You ran", bold: true)
      line.append(" ")
      line.append(shell: activity.detail("input") ?? activity.summary, palette)
    case .error:
      line.append(activity.summary.isEmpty ? activity.title : activity.summary, palette.failure)
    default:
      line.append(activity.displayTitle, activity.isFailure ? palette.failure : nil, bold: true)
      if !activity.summary.isEmpty {
        line.append(" ")
        line.append(activity.summary, activity.kind == .command ? palette.path : palette.dim)
      }
      if let status = activity.status, !status.isEmpty, !activity.isFailure,
        activity.kind != .reasoning
      {
        line.append(" \u{00B7} \(status.replacingOccurrences(of: "_", with: " "))", palette.dim)
      }
    }
    return line
  }
  private func isOutputOnly(_ activity: Activity) -> Bool {
    let printed = ["stdout", "stderr"].contains { activity.detail($0)?.isEmpty == false }
    return printed && activity.detail("input")?.isEmpty != false
  }
  private func details(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let rich = context.transcriptAppearance.outputRendering == .rich
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(leading: rich ? 0 : CLIFontSize(context).character * 2))
    switch activity.kind {
    case .reasoning, .systemNotice:
      stack.append(
        CLIOutputTree(text: CLIWork.detailText(of: activity) ?? "").makeView(in: context))
    default:
      if rich {
        return DetailSectionsView(sections: activity.details, rowID: row.id).makeView(in: context)
      }
      for section in activity.details {
        stack.append(CLIOutputTree(text: "\(section.title)\n\(section.text)").makeView(in: context))
      }
    }
    return stack
  }
  private var hasDetails: Bool { Self.hasDetails(for: row.activity) }
  static func hasDetails(for activity: Activity?) -> Bool {
    guard let activity else { return false }
    switch activity.kind {
    case .reasoning, .systemNotice: return CLIWork.detailText(of: activity) != nil
    case .terminal, .subagentMarker, .taskMarker: return false
    default: return !activity.details.isEmpty
    }
  }
  private func identifier(_ activity: Activity) -> String {
    switch activity.kind {
    case .reasoning: "reasoning-\(row.id)"
    case .terminal: "terminal-\(row.id)"
    case .error: "error-\(row.id)"
    case .retry: "retry-\(row.id)"
    case .compaction: "compaction-\(row.id)"
    case .systemNotice: "system-notice-\(row.id)"
    case .subagentMarker: "subagent-marker-\(row.id)"
    case .taskMarker: "task-marker-\(row.id)"
    default: "activity-\(row.id)"
    }
  }
  private static func toggleIdentifier(_ activity: Activity, rowID: String) -> String {
    switch activity.kind {
    case .reasoning: "reasoning-toggle-\(rowID)"
    case .compaction: "compaction-toggle-\(rowID)"
    case .systemNotice: "system-notice-toggle-\(rowID)"
    default: "activity-toggle-\(rowID)"
    }
  }
  static func actions(
    for row: Row, isExpanded: Bool, in context: NativeViewContext?,
    toggle: @escaping @MainActor () -> Void
  ) -> [CLIAction] {
    guard let activity = row.activity else { return [] }
    var actions: [CLIAction] = []
    if hasDetails(for: activity) {
      actions.append(
        CLIAction(
          title: isExpanded ? "Hide details" : "Show details",
          systemImage: isExpanded ? "chevron.up" : "chevron.down",
          identifier: toggleIdentifier(activity, rowID: row.id), perform: toggle))
    }
    let routes = context?.conversationActions
    if let session = TranscriptMarker.childSession(activity),
      let open = routes?.openChild ?? routes?.openSession
    {
      actions.append(
        CLIAction(
          title: "Open \(activity.summary)", systemImage: "arrow.up.forward.square",
          identifier: "subagent-marker-open-\(row.id)", perform: { open(session) }))
    }
    if let tasks = TranscriptMarker.tasksAction(
      activity, rowID: row.id, links: context?.taskMarkerLinks)
    {
      actions.append(tasks)
    }
    let copyText =
      activity.kind == .terminal
      ? activity.detail("input") ?? activity.summary
      : (row.text.isEmpty ? activity.summary : row.text)
    if !copyText.isEmpty {
      actions.append(
        CLIAction(
          title: activity.kind == .error ? "Copy error" : "Copy", systemImage: "doc.on.doc",
          identifier: "activity-copy-\(row.id)", perform: { Pasteboard.copy(copyText) }))
    }
    return actions
  }
}

struct CLIWorkGroup: Equatable {
  let id: String
  let items: [TranscriptItem]
  let isLive: Bool
  let decorations: [String: MessageDecoration]
  func makeView(in context: NativeViewContext) -> NativeView {
    let folded = RowDisclosure(context).binding("cli-work-\(id)")
    if isLive { return contents(in: context).named("worked-\(items.first?.id ?? "empty")") }
    return ObservedContent(
      reading: { folded.value },
      render: { collapsed in
        let body =
          collapsed
          ? CLIBulletLine(line: Self.summary(of: items)).makeView(in: context)
          : contents(in: context)
        let toggle = CLIAction(
          title: collapsed ? "Expand work" : "Collapse work",
          systemImage: collapsed ? "chevron.down" : "chevron.up",
          identifier: "worked-fold-\(items.first?.id ?? "empty")",
          perform: { folded.value.toggle() })
        return body.cliActions([toggle], trailingClearance: Self.lineClusterWidth, in: context)
      }
    ).named("worked-\(items.first?.id ?? "empty")")
  }
  private func contents(in context: NativeViewContext) -> NativeView {
    NativeStack(
      .vertical, spacing: CLIMetrics.blockGap,
      views: items.map { CLIItemView(item: $0, decorations: decorations).makeView(in: context) })
  }
  private static let lineClusterWidth =
    3 * Theme.Control.target + 3 * Theme.Spacing.tiny + 2 * Theme.Spacing.extraSmall
  nonisolated static func summary(of items: [TranscriptItem]) -> CLILineText {
    var line = CLILineText()
    let titles = items.flatMap { item -> [String] in
      if case .tools(_, let entries) = item {
        return entries.map { $0.primary?.activity?.title ?? "" }
      }
      return []
    }
    line.append(titles.isEmpty ? "Worked" : ToolRunSummary.text(for: titles))
    line.append(" \u{2026}")
    return line
  }
}

struct CLIItemView {
  let item: TranscriptItem
  let decorations: [String: MessageDecoration]
  func makeView(in context: NativeViewContext) -> NativeView {
    switch item {
    case .message(let row):
      let decoration = decorations[row.id] ?? MessageDecoration()
      if row.role == .user {
        return CLIUserBand(row: row, decoration: decoration).makeView(in: context)
      }
      return CLIAssistantBlock(row: row, decoration: decoration).makeView(in: context)
    case .toolFragment(let fragment):
      return ToolRunFragmentView(fragment: fragment).makeView(in: context)
    case .tools(_, let entries): return CLIToolLines(entries: entries).makeView(in: context)
    case .activity(let row): return CLIActivityLine(row: row).makeView(in: context)
    }
  }
}

struct CLIWorkingLine {
  let isBlocked: Bool
  var startedAt: Date?
  func makeView(in context: NativeViewContext) -> NativeView {
    let palette = context.cliPalette
    let marker = context.cliMarker(
      CLIBullet.glyph, color: isBlocked ? palette.needsYou : palette.marker, live: !isBlocked)
    let label = ElapsedTimeline(
      start: isBlocked ? nil : startedAt, font: context.cliFont(),
      color: isBlocked ? palette.needsYou.color : palette.body.color
    ) { now in
      Self.line(
        isBlocked: isBlocked, startedAt: startedAt, now: now, layout: context.composerLayoutStyle,
        palette: palette
      ).plain
    }
    return CLIMarkedContent(label, marker: marker, in: context).named("transcript-working")
  }
  static func line(
    isBlocked: Bool, startedAt: Date?, now: Date, layout: ComposerLayoutStyle, palette: CLIPalette
  ) -> CLILineText {
    var line = CLILineText()
    if isBlocked {
      line.append("Waiting for your response to the request below.", palette.needsYou)
      return line
    }
    line.append("Working", bold: true)
    let hint = layout == .card ? "esc to interrupt" : nil
    let detail = [startedAt.map { TurnElapsed.elapsed(since: $0, now: now) }, hint].compactMap(
      \.self)
    if !detail.isEmpty { line.append(" (\(detail.joined(separator: " \u{2022} ")))", palette.dim) }
    return line
  }
}

nonisolated struct CLILineText: Hashable, Sendable {
  struct Part: Hashable, Sendable {
    var text: String
    var color: SRGB?
    var bold: Bool
    var styled: AttributedString?
    var isShell = false
  }
  var parts: [Part] = []
  mutating func append(_ text: String, _ color: SRGB? = nil, bold: Bool = false) {
    parts.append(Part(text: text, color: color, bold: bold))
  }
  mutating func append(styled: AttributedString) {
    parts.append(Part(text: String(styled.characters), color: nil, bold: false, styled: styled))
  }
  @MainActor mutating func append(shell text: String, _ palette: CLIPalette) {
    parts.append(
      Part(
        text: text, color: nil, bold: false, styled: CLIShell.highlighted(text, palette),
        isShell: true))
  }
  var attributed: AttributedString {
    var result = AttributedString()
    for part in parts {
      var piece = part.styled ?? AttributedString(part.text)
      if let color = part.color { piece.foregroundColor = color.color }
      if part.bold { piece.inlinePresentationIntent = .stronglyEmphasized }
      result.append(piece)
    }
    return result
  }
  var plain: String { parts.map(\.text).joined() }
}

extension NativeViewContext {
  var cliTextStyle: CLITextStyle {
    CLITextStyle(
      points: CLIFontSize(self).points, scale: max(1, displayScale), palette: cliPalette,
      promptCommands: promptCommands, commandTint: SRGB(controlAccent))
  }
  func cliLine(_ line: CLILineText, lines: Int = 0) -> NativeView {
    let label = NativeLabel(attributed: AttributedString(), selectable: true)
    (label.font, label.textColor, label.maximumNumberOfLines, label.attributedText) = (
      cliFont(), cliPalette.body.color, lines, CLITextBuilder(style: cliTextStyle).text(line)
    )
    return label
  }
  func cliMarker(_ glyph: String, color: SRGB, live: Bool = false) -> NativeView {
    if live {
      return LoopingIndicator(
        shape: .glyph(glyph, size: CLIFontSize(self).points),
        motion: .fade(low: 0.25, duration: 0.6), color: .system(color.color)
      ).makeView(in: self)
    }
    return contentLabel(glyph, font: cliFont(), color: color.color, lines: 1)
  }
}

final class CLIMarkedContent: NativeSlot {
  let marker: NativeView
  let width: CGFloat
  init(_ content: NativeView, marker: NativeView, in context: NativeViewContext) {
    self.marker = marker
    width = CLIFontSize(context).character * CGFloat(CLIMetrics.markerColumns)
    super.init(frame: .zero)
    self.content = content
    marker.configureAccessibility(isElement: false)
    #if os(macOS)
      clipsToBounds = false
    #endif
    addSubview(marker)
  }
  required init?(coder: NSCoder) { nil }
  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let size = marker.contentSizeThatFits(width: width)
    marker.place(
      in: CGRect(
        x: isLayoutRightToLeft ? rect.maxX : rect.minX - width, y: rect.minY,
        width: min(width, size.width), height: size.height))
  }
}

struct CLIBulletLine {
  let line: CLILineText
  var marker: SRGB?
  var isLive = false
  var glyph = CLIBullet.glyph
  var spokenPrefix = ""
  func makeView(in context: NativeViewContext) -> NativeView {
    let mark = context.cliMarker(glyph, color: marker ?? context.cliPalette.bullet, live: isLive)
    let block = CLIMarkedContent(context.cliLine(line), marker: mark, in: context)
    block.describeContent(spokenPrefix + line.plain)
    return block
  }
}

nonisolated enum CLIBullet {
  static let glyph = "\u{2022}"
  static let error = "\u{25A0}"
  static let failed = "\u{2718}"
}

struct CLIOutputTree {
  let text: String
  var color: KeyPath<CLIPalette, SRGB> = \.dim
  var limit = 40
  nonisolated static func more(_ hidden: Int) -> String {
    "\u{2026} +\(hidden) \(hidden == 1 ? "line" : "lines")"
  }
  func makeView(in context: NativeViewContext) -> NativeView {
    let showsAll = RowDisclosure(context).binding("cli-detail-\(text.hashValue)")
    return ObservedContent(
      reading: { showsAll.value },
      render: { expanded in
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let isCut = !expanded && lines.count > limit
        let shown = isCut ? lines.prefix(limit).joined(separator: "\n") : text
        let size = CLIFontSize(context)
        let stack = NativeStack(spacing: size.lineSpacing)
        let row = NativeStack(.horizontal, alignment: .start)
        row.append(
          contentLabel("└ ", font: context.cliFont(), color: context.cliPalette.dim.color),
          fixed: size.character * 2)
        row.append(
          CLISourceText(text: shown, tintsMarkdown: false, color: color).makeView(in: context),
          share: 1)
        stack.append(row)
        if isCut {
          let button = ContentAction(Self.more(lines.count - limit), in: context) {
            showsAll.value = true
          }
          stack.append(
            NativeStack(
              insets: .init(leading: size.character * 2), alignment: .start, views: [button]))
        }
        return stack
      })
  }
}
