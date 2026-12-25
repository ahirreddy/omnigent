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
  private enum RenderingKey: NativeContextKey { static let defaultValue = OutputRendering.rich }
  var markdownOutputRendering: OutputRendering {
    get { self[RenderingKey.self] }
    set { self[RenderingKey.self] = newValue }
  }
  var cliTextStyle: CLITextStyle { CLITextStyle(resolved: self, points: CLIFontSize(self).points) }
  func cliMarker(_ glyph: String, color: SRGB, live: Bool = false) -> NativeView {
    live
      ? LoopingIndicator(
        shape: .glyph(glyph, size: CLIFontSize(self).points),
        motion: .fade(low: 0.25, duration: 0.6), color: .system(color.color)
      ).makeView(in: self) : contentLabel(glyph, font: cliFont(), color: color.color, lines: 1)
  }
}
nonisolated enum CLIBlock: Hashable, Sendable, Identifiable {
  case segment(TurnSegment)
  case footer(id: String, text: String)
  var id: String {
    switch self {
    case .segment(let seg): seg.id
    case .footer(let id, _): "footer:\(id)"
    }
  }
}
nonisolated enum CLILayout {
  static func blocks(
    _ segments: [TurnSegment], durations: [String: TimeInterval], timestamps: [String: Date],
    isRunning: Bool, closesLastTurn: Bool = false, now: Date = Date()
  ) -> [CLIBlock] {
    var (out, turn) = ([] as [CLIBlock], [] as [TurnSegment])
    func flush(isLast: Bool) {
      guard !turn.isEmpty else { return }
      out += turn.map(CLIBlock.segment)
      let live = isLast && (isRunning || turn.contains(where: \.isStreaming))
      if !live, let last = turn.last,
        let txt = footer(turn, durations: durations, timestamps: timestamps, now: now)
      {
        out.append(.footer(id: last.id, text: txt))
      }
      turn.removeAll(keepingCapacity: true)
    }
    for seg in segments {
      if !seg.isTurnBoundary {
        turn.append(seg)
      } else {
        flush(isLast: false)
        out.append(.segment(seg))
      }
    }
    flush(isLast: !closesLastTurn)
    return out
  }
  static func footer(
    _ turn: [TurnSegment], durations: [String: TimeInterval], timestamps: [String: Date], now: Date
  ) -> String? {
    let items = turn.flatMap(\.items)
    let dur = items.lazy.compactMap(\.responseID).compactMap { durations[$0] }.first
    let end = items.flatMap(\.rows).reversed().lazy.compactMap { timestamps[$0.id] ?? $0.createdAt }
      .first
    let parts = [
      dur.map { "Worked for \(TurnLayout.duration($0))" },
      end.map { MessageTimestamp.format($0, now: now) },
    ].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: " • ")
  }
}
extension TurnSegment {
  private nonisolated var one: TranscriptItem? {
    if case .item(let val) = self { val } else { nil }
  }
  nonisolated var isUserMessage: Bool { one?.isUserMessage == true }
  nonisolated var isTurnBoundary: Bool { one?.isTurnBoundary == true }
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
  func makeView(in ctx: TabCtx) -> NativeView {
    let vals = ctx.setting(\.markdownOutputRendering, ctx.transcriptAppearance.outputRendering)
    let content: NativeView =
      switch block {
      case .segment(.item(let item)): cliItemView(item, decor: decorations, in: vals)
      case .segment(.worked(let id, _, let items, let isLive)):
        CLIWorkGroup(id: id, items: items, isLive: isLive, decorations: decorations)
          .makeView(in: vals)
      case .footer(_, let txt):
        contentLabel(txt, font: vals.cliFont(), color: vals.cliPalette.dim.color)
      }
    return content.countsRenders("row")
  }
}
struct CLIAction: Identifiable {
  let title, systemImage, identifier: String
  let perform: @MainActor () -> Void
  var id: String { identifier }
  var entry: TabMenuEntry { .item(title, symbol: systemImage, id: identifier, run: perform) }
}
extension CLIAction {
  init(_ title: String, _ symbol: String, _ id: String, _ perform: @escaping @MainActor () -> Void)
  { self.init(title: title, systemImage: symbol, identifier: id, perform: perform) }
}
#if os(macOS)
  private func attachCLIActions(
    _ actions: NativeView, to body: NativeView, stack _: NativeStack? = nil, in _: TabCtx
  ) -> NativeView { CLIActionOverlay(body, buttons: actions) }
  extension NativeView {
    func cliActions(_ actions: [CLIAction], trailingClearance: CGFloat = 0, in ctx: TabCtx)
      -> NativeView
    {
      guard !actions.isEmpty else { return self }
      let buttons = actions.map {
        ctx.button(
          $0.title, symbol: $0.systemImage, iconOnly: true, id: $0.identifier, action: $0.perform)
      }
      let pal = ctx.cliPalette
      let style = ThemeBackdrop.Style.card(
        tint: .system(pal.composerBand.color), stroke: .system(pal.rule.color))
      let bar = hRow(Gap.tiny, insets: .edges(Gap.extraSmall, 0), alignment: .fill, buttons)
        .card(style, radius: 6, in: ctx)
      return CLIActionOverlay(self, actions: actions, buttons: bar, clear: trailingClearance)
        .tabWith { $0.hidesUntilFocused = true }
    }
  }
  private final class CLIActionOverlay: ContentMenuHost {
    private let (buttons, clear): (NativeView, CGFloat)
    var hidesUntilFocused = false { didSet { buttons.isHidden = hidesUntilFocused } }
    init(_ body: NativeView, actions: [CLIAction] = [], buttons: NativeView, clear: CGFloat = 0) {
      (self.buttons, self.clear) = (buttons, clear)
      super.init(body) { _ in actions.map(\.entry) }
      addSubview(buttons)
    }
    required init?(coder: NSCoder) { nil }
    override func arrange(in rect: CGRect) {
      super.arrange(in: rect)
      let fit = buttons.contentSizeThatFits(width: max(0, rect.width - clear))
      let lead = isLayoutRightToLeft ? rect.minX + clear : rect.maxX - fit.width - clear
      buttons.place(x: lead, y: rect.minY, width: fit.width, height: fit.height)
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
    _ actions: NativeView, to body: NativeView, stack: NativeStack? = nil, in vals: TabCtx
  ) -> NativeView {
    guard vals.messageActionsRevealed else { return body }
    if let stack {
      stack.append(actions)
      return body
    }
    return vCol(0, [body, actions])
  }
  extension NativeView {
    func cliActions(_ actions: [CLIAction], trailingClearance: CGFloat = 0, in ctx: TabCtx)
      -> NativeView
    {
      guard !actions.isEmpty else { return self }
      let btn: NativeView =
        if actions.count == 1, let act = actions.first {
          ctx.button(
            act.title, symbol: act.systemImage, iconOnly: true, id: "\(act.identifier)-touch",
            action: act.perform)
        } else {
          contentMenu("Actions", in: ctx) { actions.map(\.entry) }
            .named("\(actions.first?.identifier ?? "cli")-more")
        }
      let stack = hRow(0, alignment: .start)
      stack.append(self, share: 1)
      stack.append(btn, fixed: Theme.Control.target)
      return ContentMenuHost(stack) { _ in actions.map(\.entry) }
    }
  }
#endif
struct CLIActivityLine: Equatable {
  let row: Row
  func makeView(in ctx: TabCtx) -> NativeView {
    guard let act = row.activity, ![.sidechat, .unknown, .answeredDecision].contains(act.kind)
    else { return ActivityRowView(row: row).makeView(in: ctx) }
    let open = ctx.disc("cli-activity-\(row.id)")
    guard Self.hasDetails(for: act) else { return body(act, open: .constant(false), in: ctx) }
    return ObservedContent({ open.value }, { _ in body(act, open: open, in: ctx) })
  }
  private func body(_ act: Activity, open: NativeValue<Bool>, in ctx: TabCtx) -> NativeView {
    let (pal, stack) = (ctx.cliPalette, vCol(Gap.extraSmall))
    let outputOnly =
      ["stdout", "stderr"].contains { act.detail($0)?.isEmpty == false }
      && act.detail("input")?.isEmpty != false
    if act.kind != .terminal || !outputOnly {
      let glyph = act.kind == .error ? CLIBullet.error : CLIBullet.glyph
      let view = cliBullet(
        line(act, pal: pal), marker: act.isFailure ? pal.failure : nil, live: row.isStreaming,
        glyph: glyph, spoken: act.kind == .error ? "Error: " : "", in: ctx)
      stack.append(view)
    }
    if act.kind == .terminal {
      for (key, col) in [("stdout", \CLIPalette.dim), ("stderr", \.failure)] {
        if let txt = act.detail(key), !txt.isEmpty {
          stack.append(cliOutputTree(txt, color: col, in: ctx))
        }
      }
    }
    let inset = ContentInsets(leading: CLIFontSize(ctx).character * 2)
    if let rec = act.recovery, let retry = ctx.conversationActions.retryFailedTurn {
      let id = "error-retry-\(row.id)"
      let btn = ctx.button(rec.title, symbol: "arrow.clockwise", help: rec.help, id: id) {
        retry(row)
      }
      stack.append(hRow(0, insets: inset, alignment: .fill, [btn]))
    }
    if act.kind == .error {
      stack.append(vCol(0, insets: inset, [errorRecoveryLinks(row, act, in: ctx)]))
    }
    if open.value { stack.append(details(act, in: ctx)) }
    let ctls = Self.actions(for: row, isExpanded: open.value, in: ctx) { open.value.toggle() }
    return stack.cliActions(ctls, in: ctx).named("\(Self.prefix(act.kind))-\(row.id)")
  }
  nonisolated static func markerLine(_ act: Activity, isStreaming: Bool, palette pal: CLIPalette)
    -> CLILineText?
  {
    var line = CLILineText()
    switch act.kind {
    case .reasoning:
      if let preview = ReasoningText.preview(act, isStreaming: isStreaming) {
        line.append("Thinking:", pal.dim, bold: true)
        line.append(" \(preview)", pal.dim)
      } else {
        line.append(isStreaming ? "Thinking…" : "Thought", pal.dim)
      }
    case .systemNotice:
      line.append("System:", pal.dim, bold: true)
      line.append(" \(act.title)", pal.dim)
    case .subagentMarker, .taskMarker:
      line.append(act.title, TranscriptMarker.waitsForReader(act) ? pal.needsYou : pal.dim)
      if !act.summary.isEmpty {
        line.append(" ")
        line.append(act.summary, pal.strong)
      }
    default: return nil
    }
    return line
  }
  private func line(_ act: Activity, pal: CLIPalette) -> CLILineText {
    if let hit = Self.markerLine(act, isStreaming: row.isStreaming, palette: pal) { return hit }
    var line = CLILineText()
    switch act.kind {
    case .terminal:
      line.append("You ran", bold: true)
      line.append(" ")
      line.append(shell: act.detail("input") ?? act.summary)
    case .error: line.append(act.summary.isEmpty ? act.title : act.summary, pal.failure)
    default:
      line.append(act.displayTitle, act.isFailure ? pal.failure : nil, bold: true)
      if !act.summary.isEmpty {
        line.append(" ")
        line.append(act.summary, act.kind == .command ? pal.path : pal.dim)
      }
      if let status = act.status, !status.isEmpty, !act.isFailure, act.kind != .reasoning {
        line.append(" · \(status.replacingOccurrences(of: "_", with: " "))", pal.dim)
      }
    }
    return line
  }
  private func details(_ act: Activity, in ctx: TabCtx) -> NativeView {
    let rich = ctx.transcriptAppearance.outputRendering == .rich
    if rich, ![.reasoning, .systemNotice].contains(act.kind) {
      return DetailSectionsView(sections: act.details, rowID: row.id).makeView(in: ctx)
    }
    let texts =
      [.reasoning, .systemNotice].contains(act.kind)
      ? [CLIWork.detailText(of: act) ?? ""] : act.details.map { "\($0.title)\n\($0.text)" }
    let insets = ContentInsets(leading: rich ? 0 : CLIFontSize(ctx).character * 2)
    return vCol(Gap.small, insets: insets, texts.map { cliOutputTree($0, in: ctx) })
  }
  static func hasDetails(for act: Activity?) -> Bool {
    guard let act else { return false }
    if [.reasoning, .systemNotice].contains(act.kind) { return CLIWork.detailText(of: act) != nil }
    return ![.terminal, .subagentMarker, .taskMarker].contains(act.kind) && !act.details.isEmpty
  }
  private static let prefixes: [ActivityKind: String] = [
    .reasoning: "reasoning", .terminal: "terminal", .error: "error", .retry: "retry",
    .compaction: "compaction", .systemNotice: "system-notice", .subagentMarker: "subagent-marker",
    .taskMarker: "task-marker",
  ]
  private static func prefix(_ kind: ActivityKind) -> String { prefixes[kind] ?? "activity" }
  static func actions(
    for row: Row, isExpanded: Bool, in ctx: TabCtx?, toggle: @escaping @MainActor () -> Void
  ) -> [CLIAction] {
    guard let act = row.activity else { return [] }
    let pre =
      [.reasoning, .compaction, .systemNotice].contains(act.kind) ? prefix(act.kind) : "activity"
    let routes = ctx?.conversationActions
    let copy =
      act.kind == .terminal
      ? act.detail("input") ?? act.summary : (row.text.isEmpty ? act.summary : row.text)
    return [
      hasDetails(for: act)
        ? CLIAction(
          isExpanded ? "Hide details" : "Show details", isExpanded ? "chevron.up" : "chevron.down",
          "\(pre)-toggle-\(row.id)", toggle) : nil,
      TranscriptMarker.childSession(act).flatMap { ses in
        (routes?.openChild ?? routes?.openSession).map { open in
          CLIAction(
            "Open \(act.summary)", "arrow.up.forward.square", "subagent-marker-open-\(row.id)"
          ) { open(ses) }
        }
      },
      TranscriptMarker.tasksAction(act, rowID: row.id, links: ctx?.taskMarkerLinks),
      copy.isEmpty
        ? nil
        : CLIAction(
          act.kind == .error ? "Copy error" : "Copy", "doc.on.doc", "activity-copy-\(row.id)"
        ) { Pasteboard.copy(copy) },
    ].compactMap(\.self)
  }
}
struct CLIWorkGroup: Equatable {
  let id: String
  let items: [TranscriptItem]
  let isLive: Bool
  let decorations: [String: MessageDecoration]
  func makeView(in ctx: TabCtx) -> NativeView {
    let firstID = items.first?.id ?? "empty"
    if isLive { return contents(in: ctx).named("worked-\(firstID)") }
    let folded = ctx.disc("cli-work-\(id)")
    return ObservedContent(
      { folded.value },
      { collapsed in
        let body = collapsed ? cliBullet(Self.summary(of: items), in: ctx) : contents(in: ctx)
        let toggle = CLIAction(
          collapsed ? "Expand work" : "Collapse work", collapsed ? "chevron.down" : "chevron.up",
          "worked-fold-\(firstID)"
        ) { folded.value.toggle() }
        return body.cliActions([toggle], trailingClearance: Self.lineClusterWidth, in: ctx)
      }
    ).named("worked-\(firstID)")
  }
  private func contents(in ctx: TabCtx) -> NativeView {
    vCol(CLIMetrics.blockGap, items.map { cliItemView($0, decor: decorations, in: ctx) })
  }
  private static let lineClusterWidth = 3 * Theme.Control.target + 3 * Gap.tiny + 2 * Gap.extraSmall
  nonisolated static func summary(of items: [TranscriptItem]) -> CLILineText {
    let titles: [String] = items.flatMap { item -> [String] in
      guard case .tools(_, let list) = item else { return [] }
      return list.map { $0.primary?.activity?.title ?? "" }
    }
    var line = CLILineText()
    line.append(titles.isEmpty ? "Worked" : ToolRunSummary.text(for: titles))
    line.append(" …")
    return line
  }
}
private func cliItemView(
  _ item: TranscriptItem, decor: [String: MessageDecoration], in ctx: TabCtx
) -> NativeView {
  switch item {
  case .toolFragment(let frag): return frag.makeView(in: ctx)
  case .tools(_, let entries): return cliToolLines(entries, in: ctx)
  case .activity(let row): return CLIActivityLine(row: row).makeView(in: ctx)
  case .message(let row):
    let dec = decor[row.id] ?? .init()
    let (isUser, awaiting) = (row.role == .user, row.role == .user && row.awaitingAgentSince != nil)
    let host = MessageActionsHost(
      row: row, pinned: awaiting, showsOnTouch: dec.showsActions || awaiting, in: ctx
    ) { vals, focus in
      let (pal, stack) = (vals.cliPalette, vCol(isUser ? Gap.small : CLIFontSize(vals).line))
      let cursor = {
        contentLabel(
          CLICursor.glyph, font: vals.cliFont(), color: pal.body.color.applyingOpacity(0.75))
      }
      let prompt = {
        let tints =
          row.originSessionId == nil && row.attachments.isEmpty
          && QuestionReplyMarkdown.text(row.questionReplies) == nil
        return cliUserText(
          UserPrompt.source(row), refs: dec.promptReferences, tintsCommand: tints, in: vals)
      }
      if isUser {
        if let origin = row.originSessionId {
          let open = vals.disc(SessionOrigin.disclosureKey(row.id))
          let slot = ObservedContent(
            { open.value },
            { shown in
              guard shown else {
                let prev = SessionOrigin.preview(row.text)
                return CollapsedSessionMessage(sessionID: origin, preview: prev) {
                  open.value = true
                }.makeView(in: vals)
              }
              let head = SessionOriginHeader(sessionID: origin) { open.value = false }.makeView(
                in: vals)
              return row.text.isEmpty ? head : vCol([head, prompt()])
            })
          stack.append(slot)
        } else if !row.text.isEmpty {
          stack.append(prompt())
        }
      } else if row.text.isEmpty, row.isStreaming {
        stack.append(cursor().tabWith { $0.describeContent("Preparing a reply") })
      } else {
        let linked = dec.linkedText
        let body: NativeView
        switch vals.transcriptAppearance.outputRendering {
        case .plain:
          body = cliSourceText(
            row.text, streaming: row.isStreaming, refs: linked?.spans ?? [], in: vals)
        case .styled:
          body = CLIStyledMarkdown(
            text: linked?.markdown ?? row.text, isStreaming: row.isStreaming
          ).makeView(in: vals)
        case .rich:
          let view = MarkdownView(row.text, isStreaming: row.isStreaming, linkedText: linked)
            .makeView(in: vals)
          body = row.isStreaming ? vCol(0, [view, cursor()]) : view
        }
        stack.append(body.named("message-text-\(row.id)"))
      }
      if !row.attachments.isEmpty {
        stack.append(AttachmentStrip(attachments: row.attachments).makeView(in: vals))
      }
      if let act = row.activity {
        stack.append(UnsupportedContentView(activity: act, rowID: row.id).makeView(in: vals))
      }
      if row.interrupted {
        let stop = contentLabel("⎿ Interrupted", font: vals.cliFont(), color: pal.dim.color)
        stop.describeContent("Interrupted")
        stack.append(stop.named("message-interrupted-\(row.id)"))
      }
      if isUser, let outcome = row.startupDelivery {
        stack.append(StartupDeliveryLabel(outcome: outcome, rowID: row.id).makeView(in: vals))
      }
      let mark = vals.cliMarker(isUser ? "›" : "•", color: isUser ? pal.prompt : pal.bullet)
      let marked = CLIMarkedContent(stack, marker: mark, in: vals)
      guard isUser || !row.isStreaming else { return marked }
      let actions = MessageActionRow(
        row: row, actions: vals.conversationActions, timestamp: dec.timestamp, focus: focus
      ).makeView(in: vals)
      guard isUser else { return attachCLIActions(actions, to: marked, stack: stack, in: vals) }
      let band = vCol(0, insets: .edges(0, CLIMetrics.bandPadding), [marked])
        .card(.card(tint: .system(pal.band.color)), radius: 0, in: vals)
      if awaiting {
        band.fade(0.7)
        return vCol(Gap.extraSmall, [band, actions])
      }
      return attachCLIActions(actions, to: band, in: vals)
    }
    if isUser {
      let who = dec.showsAvatar ? "\(row.author ?? "Someone") said" : "You said"
      host.describeContent(row.originSessionId != nil ? "Another session said" : who)
    }
    return host.named("message-\(row.id)")
  }
}
struct CLIWorkingLine {
  let isBlocked: Bool
  var startedAt: Date?
  func makeView(in ctx: TabCtx) -> NativeView {
    let pal = ctx.cliPalette
    let mark = ctx.cliMarker(
      CLIBullet.glyph, color: isBlocked ? pal.needsYou : pal.marker, live: !isBlocked)
    let color = isBlocked ? pal.needsYou.color : pal.body.color
    let label = ElapsedTimeline(
      start: isBlocked ? nil : startedAt, font: ctx.cliFont(), color: color
    ) {
      Self.line(
        isBlocked: isBlocked, startedAt: startedAt, now: $0, layout: ctx.composerLayoutStyle,
        palette: pal
      ).plain
    }
    return CLIMarkedContent(label, marker: mark, in: ctx).named("transcript-working")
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
    let detail = [
      startedAt.map { TurnElapsed.elapsed(since: $0, now: now) },
      layout == .card ? "esc to interrupt" : nil,
    ].compactMap(\.self)
    if !detail.isEmpty { line.append(" (\(detail.joined(separator: " • ")))", palette.dim) }
    return line
  }
}
nonisolated struct CLILineText: Hashable, Sendable {
  struct Part: Hashable, Sendable {
    var text: String
    var color: SRGB?
    var bold = false
    var isShell = false
  }
  var parts: [Part] = []
  mutating func append(_ text: String, _ color: SRGB? = nil, bold: Bool = false) {
    parts.append(Part(text: text, color: color, bold: bold))
  }
  mutating func append(shell text: String) { parts.append(Part(text: text, isShell: true)) }
  mutating func appendCounts(_ added: Int, _ removed: Int, _ pal: CLIPalette) {
    parts += [
      Part(text: " ("), Part(text: "+\(added)", color: pal.added), Part(text: " "),
      Part(text: "-\(removed)", color: pal.failure), Part(text: ")"),
    ]
  }
  var plain: String { parts.map(\.text).joined() }
}
final class CLIMarkedContent: NativeSlot {
  let (marker, width): (NativeView, CGFloat)
  init(_ content: NativeView, marker: NativeView, in ctx: TabCtx) {
    (self.marker, width) = (marker, CLIFontSize(ctx).character * CGFloat(CLIMetrics.markerColumns))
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
    let lead = isLayoutRightToLeft ? rect.maxX : rect.minX - width
    marker.place(x: lead, y: rect.minY, width: min(width, size.width), height: size.height)
  }
}
func cliBullet(
  _ line: CLILineText, marker: SRGB? = nil, live: Bool = false, glyph: String = CLIBullet.glyph,
  spoken: String = "", in ctx: TabCtx
) -> NativeView {
  let lbl = NativeLabel(attributed: AttributedString(), selectable: true)
  (lbl.font, lbl.textColor, lbl.maximumNumberOfLines, lbl.attributedText) = (
    ctx.cliFont(), ctx.cliPalette.body.color, 0, CLITextBuilder(style: ctx.cliTextStyle).text(line)
  )
  let mark = ctx.cliMarker(glyph, color: marker ?? ctx.cliPalette.bullet, live: live)
  return CLIMarkedContent(lbl, marker: mark, in: ctx).tabWith {
    $0.describeContent(spoken + line.plain)
  }
}
nonisolated enum CLIBullet { static let (glyph, error, failed) = ("•", "■", "✘") }
nonisolated func cliMoreLabel(_ num: Int) -> String { "… +\(num) line\(num == 1 ? "" : "s")" }
func cliOutputTree(
  _ text: String, color: KeyPath<CLIPalette, SRGB> = \.dim, limit: Int = 40, in ctx: TabCtx
) -> NativeView {
  let showsAll = ctx.disc("cli-detail-\(text.hashValue)")
  return ObservedContent(
    { showsAll.value },
    { expanded in
      let lines = text.rawLines
      let isCut = !expanded && lines.count > limit
      let shown = isCut ? lines.prefix(limit).nlJoined : text
      let size = CLIFontSize(ctx)
      let lead = contentLabel("└ ", font: ctx.cliFont(), color: ctx.cliPalette.dim.color)
      let src = cliSourceText(shown, tintsMD: false, color: color, in: ctx)
      let row = NativeStack.iconRow(lead, fixed: size.character * 2, src, spacing: 0)
      let more =
        isCut
        ? vCol(
          0, insets: .init(leading: size.character * 2), alignment: .start,
          [ContentAction(cliMoreLabel(lines.count - limit), in: ctx) { showsAll.value = true }])
        : nil
      return vCol(size.lineSpacing, [row, more])
    })
}
