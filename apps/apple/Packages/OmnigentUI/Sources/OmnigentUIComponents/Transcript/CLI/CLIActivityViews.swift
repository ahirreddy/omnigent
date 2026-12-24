import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct CLIActivityLine: Equatable {
  let row: Row
  private func recovery(_ activity: Activity, in context: NativeViewContext) -> CLIAction? {
    guard let recovery = activity.recovery, let retry = context.conversationActions.retryFailedTurn
    else {
      return nil
    }
    let row = row
    return CLIAction(
      title: recovery.title, systemImage: "arrow.clockwise",
      identifier: "error-retry-\(row.id)", perform: { retry(row) })
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    guard let activity = row.activity,
      ![.sidechat, .unknown, .answeredDecision].contains(activity.kind)
    else {
      return ActivityRowView(row: row).makeView(in: context)
    }
    let expanded = RowDisclosure(context).binding("cli-activity-\(row.id)")
    if hasDetails {
      return ObservedContent(
        reading: { expanded.value },
        render: { _ in
          body(activity, expanded: expanded, in: context)
        })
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
          marker: activity.isFailure ? palette.failure : nil,
          isLive: row.isStreaming,
          glyph: activity.kind == .error ? CLIBullet.error : CLIBullet.glyph,
          spokenPrefix: activity.kind == .error ? "Error: " : ""
        ).makeView(in: context))
    }
    if activity.kind == .terminal {
      if let stdout = activity.detail("stdout"), !stdout.isEmpty {
        stack.append(CLIDetailText(text: stdout).makeView(in: context))
      }
      if let stderr = activity.detail("stderr"), !stderr.isEmpty {
        stack.append(CLIDetailText(text: stderr, color: \.failure).makeView(in: context))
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
    return stack.cliActions(actions(activity, expanded: expanded, in: context), in: context).named(
      identifier(activity))
  }

  nonisolated static func markerLine(
    _ activity: Activity, isStreaming: Bool, palette: CLIPalette
  ) -> CLILineText? {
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
    default:
      return nil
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

  /// Always visible, as in chat: it may be the turn's only way to recover.
  private func isOutputOnly(_ activity: Activity) -> Bool {
    let printed = ["stdout", "stderr"].contains { activity.detail($0)?.isEmpty == false }
    return printed && activity.detail("input")?.isEmpty != false
  }

  /// What a shell-mode command printed, on the branch under it; its errors in the failure color.

  private func details(_ activity: Activity, in context: NativeViewContext) -> NativeView {
    let rich = context.transcriptAppearance.outputRendering == .rich
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(leading: rich ? 0 : CLIFontSize(context).character * 2))
    switch activity.kind {
    case .reasoning, .systemNotice:
      stack.append(
        CLIDetailText(text: CLIWork.detailText(of: activity) ?? "").makeView(in: context))
    default:
      if rich {
        return DetailSectionsView(sections: activity.details, rowID: row.id).makeView(in: context)
      }
      for section in activity.details {
        stack.append(CLIDetailText(text: "\(section.title)\n\(section.text)").makeView(in: context))
      }
    }
    return stack
  }

  private var hasDetails: Bool {
    guard let activity = row.activity else { return false }
    switch activity.kind {
    case .reasoning, .systemNotice: return CLIWork.detailText(of: activity) != nil
    // A shell command's output always shows under it; a marker has nothing to open.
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

  private func toggleIdentifier(_ activity: Activity) -> String {
    switch activity.kind {
    case .reasoning: "reasoning-toggle-\(row.id)"
    case .compaction: "compaction-toggle-\(row.id)"
    case .systemNotice: "system-notice-toggle-\(row.id)"
    default: "activity-toggle-\(row.id)"
    }
  }

  private func actions(
    _ activity: Activity, expanded: NativeValue<Bool>, in context: NativeViewContext
  ) -> [CLIAction] {
    var actions: [CLIAction] = []

    if hasDetails {
      actions.append(
        CLIAction(
          title: expanded.value ? "Hide details" : "Show details",
          systemImage: expanded.value ? "chevron.up" : "chevron.down",
          identifier: toggleIdentifier(activity), perform: { expanded.value.toggle() }))
    }
    let routes = context.conversationActions
    if let session = TranscriptMarker.childSession(activity),
      let open = routes.openChild ?? routes.openSession
    {
      actions.append(
        CLIAction(
          title: "Open \(activity.summary)", systemImage: "arrow.up.forward.square",
          identifier: "subagent-marker-open-\(row.id)", perform: { open(session) }))
    }
    if let tasks = TranscriptMarker.tasksAction(
      activity, rowID: row.id, links: context.taskMarkerLinks)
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

/// A settled turn's tool work. Its lines show, as a terminal shows them; the hover actions
/// collapse them into one summary line ("Ran 3 shell commands, read 2 files").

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
      views: items.map {
        CLIItemView(item: $0, decorations: decorations).makeView(in: context)
      })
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

struct CLIFooterLine {
  let text: String

  func makeView(in context: NativeViewContext) -> NativeView {
    contentLabel(text, font: context.cliFont(), color: context.cliPalette.dim.color)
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
    // Touch has no Esc; Stop sits in the composer.
    let hint = layout == .card ? "esc to interrupt" : nil
    let detail = [startedAt.map { TurnElapsed.elapsed(since: $0, now: now) }, hint]
      .compactMap(\.self)
    if !detail.isEmpty {
      line.append(" (\(detail.joined(separator: " \u{2022} ")))", palette.dim)
    }
    return line
  }
}

// MARK: - CLILines

/// Builds one colored terminal line from parts.
nonisolated struct CLILineText: Hashable, Sendable {
  struct Part: Hashable, Sendable {
    var text: String
    var color: SRGB?
    var bold: Bool
    /// Text that brings its own colors (highlighted code), drawn as it is.
    var styled: AttributedString?
    /// The text is a shell command, highlighted as one.
    var isShell = false
  }

  var parts: [Part] = []

  mutating func append(_ text: String, _ color: SRGB? = nil, bold: Bool = false) {
    parts.append(Part(text: text, color: color, bold: bold))
  }

  /// Appends text that is already colored.
  mutating func append(styled: AttributedString) {
    parts.append(
      Part(text: String(styled.characters), color: nil, bold: false, styled: styled))
  }

  /// Appends a shell command, highlighted as the Codex CLI colors one.
  @MainActor
  mutating func append(shell text: String, _ palette: CLIPalette) {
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
    let label = contentLabel(
      "", font: cliFont(), color: cliPalette.body.color, lines: lines, selectable: true)
    let text = CLITextBuilder(style: cliTextStyle).text(line)
    #if os(macOS)
      label.attributedStringValue = text
    #else
      label.attributedText = text
    #endif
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

/// Keep the text's full proposed width. Its marker occupies the transcript's reserved gutter.
final class CLIMarkedContent: NativeSlot {
  let marker: NativeView
  let width: CGFloat

  init(_ content: NativeView, marker: NativeView, in context: NativeViewContext) {
    self.marker = marker
    width = CLIFontSize(context).character * CGFloat(CLIMetrics.markerColumns)
    super.init(frame: .zero)
    self.content = content
    #if os(macOS)
      clipsToBounds = false
      marker.setAccessibilityElement(false)
    #else
      marker.isAccessibilityElement = false
    #endif
    addSubview(marker)
  }

  @available(*, unavailable)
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
  /// An error's marker.
  static let error = "\u{25A0}"
  /// A failed edit's marker.
  static let failed = "\u{2718}"
}

struct CLIOutputTree {
  let text: String
  var color: KeyPath<CLIPalette, SRGB> = \.dim
  /// How many lines show while `showsAll` is off.
  let limit: Int
  @NativeValue var showsAll: Bool
  nonisolated static func more(_ hidden: Int) -> String {
    "\u{2026} +\(hidden) \(hidden == 1 ? "line" : "lines")"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { showsAll },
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
            showsAll = true
          }
          stack.append(
            NativeStack(
              insets: .init(leading: size.character * 2), alignment: .start, views: [button]))
        }
        return stack
      })
  }
}

struct CLIDetailText {
  let text: String
  var color: KeyPath<CLIPalette, SRGB> = \.dim
  var maxLines = 40

  func makeView(in context: NativeViewContext) -> NativeView {
    let choice = RowDisclosure(context)
    return CLIOutputTree(
      text: text, color: color, limit: maxLines,
      showsAll: choice.binding("cli-detail-\(text.hashValue)")
    ).makeView(in: context)
  }
}
