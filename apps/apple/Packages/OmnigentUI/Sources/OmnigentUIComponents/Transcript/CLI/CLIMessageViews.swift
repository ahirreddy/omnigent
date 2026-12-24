import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  var markdownOutputRendering: OutputRendering {
    get { self[MarkdownOutputRenderingOption.self] }
    set { self[MarkdownOutputRenderingOption.self] = newValue }
  }

  private enum MarkdownOutputRenderingOption: NativeContextKey {
    static let defaultValue = OutputRendering.rich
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
          ) {
            expanded.value = true
          }.makeView(in: context)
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
          )
          .makeView(in: values).named("message-text-\(row.id)"))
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
  if row.interrupted { stack.append(CLIInterruptedLine(rowID: row.id).makeView(in: context)) }
}

struct CLIInterruptedLine {
  let rowID: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentLabel(
      "⎿ Interrupted", font: context.cliFont(), color: context.cliPalette.dim.color)
    label.describeContent("Interrupted")
    return label.named("message-interrupted-\(rowID)")
  }
}

// MARK: - CLITranscriptRows

/// One block of the CLI transcript: the folded segments, plus a "Worked for" footer under each
/// settled turn, where the Codex CLI puts it.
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
  /// Adds a footer after each settled turn (the segments between user messages) that reports a
  /// duration or a time. The live turn has none; its working line shows instead.
  /// `closesLastTurn` settles the last turn too: the segments end before a user message.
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

  /// "Worked for 12s • 9:47 PM", "Worked for 12s" or the time alone.
  static func footer(
    _ turn: [TurnSegment], durations: [String: TimeInterval], timestamps: [String: Date],
    now: Date
  ) -> String? {
    let items = turn.flatMap(\.items)
    let duration = items.lazy.compactMap(\.responseID).compactMap { durations[$0] }.first
    let finished = items.flatMap(\.rows).reversed().lazy.compactMap {
      timestamps[$0.id] ?? $0.createdAt
    }
    .first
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

  /// A user message or a notice, where a turn ends.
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

/// One CLI block; equatable so unchanged rows skip re-rendering while output streams.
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
        CLIFooterLine(text: text).makeView(in: values)
      }
    return content.countsRenders("row")
  }
}

// MARK: - CLIRevealedActions

/// One control a CLI block reveals on hover or focus, also offered in its context menu and as a
/// VoiceOver action.
struct CLIAction: Identifiable {
  let title: String
  let systemImage: String
  /// The button's accessibility identifier.
  let identifier: String
  let perform: @MainActor () -> Void

  var id: String { identifier }

  var entry: TabMenuEntry {
    .action(.init(title: title, symbol: systemImage, identifier: identifier, run: perform))
  }
}

struct CLITouchActionsButton {
  static let width: CGFloat = 28
  let actions: [CLIAction]

  func makeView(in context: NativeViewContext) -> NativeView {
    if actions.count == 1, let action = actions.first {
      return ContentAction(
        action.title, symbol: action.systemImage, iconOnly: true,
        in: context, action: action.perform
      ).named("\(action.identifier)-touch")
    }
    return contentMenu("Actions", in: context) { actions.map(\.entry) }
      .named("\(actions.first?.identifier ?? "cli")-more")
  }
}

#if os(macOS)
  private func attachCLIActions(
    _ actions: NativeView, to body: NativeView, appendingTo stack: NativeStack? = nil,
    in values: NativeViewContext
  ) -> NativeView {
    CLIActionOverlay(body, buttons: actions)
  }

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
      self.buttons = buttons
      self.trailingClearance = trailingClearance
      super.init(body) { _ in actions.map(\.entry) }
      addSubview(buttons)
    }

    @available(*, unavailable)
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
        let responder = unsafe window?.firstResponder as? NSView
        buttons.isHidden = responder?.isDescendant(of: self) != true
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
      let stack = NativeStack(.horizontal, alignment: .start)
      stack.append(self, share: 1)
      stack.append(
        CLITouchActionsButton(actions: actions).makeView(in: context), fixed: Theme.Control.target)
      return ContentMenuHost(stack) { _ in actions.map(\.entry) }
    }
  }
#endif
