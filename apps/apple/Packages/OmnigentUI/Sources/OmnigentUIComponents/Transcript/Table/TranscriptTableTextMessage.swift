import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A chat message split into TextKit runs, standalone Markdown blocks and accessories.
struct TranscriptTableTextMessage {
    enum Role {
      case user
      case answer
    }

    let role: Role
    let row: Row
    let decoration: MessageDecoration
    /// The markdown shown: the answer's text, the prompt's without its mentions, or a reply's
    /// text (``QuestionReplyMarkdown``).
    let markdown: String
    let split: MessageTextSplit
    /// Text pieces and message accessories in display order.
    let entries: [Entry]

    /// Limit speculative layout to one small grid. Larger tables wait for normal measurement.
    var tableForLookahead: (piece: Int, table: MarkdownTable)? {
      guard role == .answer, markdown.utf8.count <= 8 * 1024 else { return nil }
      let cellLimit = 48
      for piece in split.pieces {
        guard case .block(.table(let table)) = piece.content else { continue }
        guard table.rows.count <= cellLimit,
          table.rows.reduce(table.header.count, { $0 + $1.count }) <= cellLimit
        else { return nil }
        return (piece.id, table)
      }
      return nil
    }

    /// One thing the message stacks.
    enum Entry {
      /// A control or status beside the text, such as a prompt toggle or attachment.
      case accessory(TranscriptTableAccessory)
      /// A TextKit run or a Markdown block with its own view.
      case piece(MessageTextPiece)
      /// A prompt's body that shows nothing (its text was only upload markers): it takes no
      /// height, and its stack still spaces it.
      case empty
    }

    /// Whether a prompt over ``UserPrompt/collapseThreshold`` characters shows whole.
    enum PromptFold {
      case collapsed
      case expanded
    }

    /// A long prompt's fold; `nil` for any other message.
    var promptFold: PromptFold?
    /// A message from another session's fold: it starts collapsed to its sender and first line.
    var originFold: PromptFold?
    /// What shows under a prompt's bubble, at the column's trailing edge: its Interrupted line.
    var belowBubble: TranscriptTableAccessory?
    /// The author whose initials show beside a shared session's prompt.
    var avatar: String?

    /// Who said it, as VoiceOver hears the message: "You said", or a shared session author's
    /// name; `nil` for an answer.
    var speaker: String? {
      guard role == .user else { return nil }
      return decoration.showsAvatar ? "\(row.author ?? "Someone") said" : "You said"
    }

    /// The width the message's text and parts lay out at: the column's for an answer, the
    /// bubble's inside for a prompt, beside its avatar if it has one.
    func textWidth(_ metrics: TranscriptTableTextMetrics, layoutWidth: LayoutWidth) -> CGFloat {
      switch role {
      case .answer: metrics.columnWidth
      case .user: metrics.promptWidth(layoutWidth, besideAvatar: avatar != nil)
      }
    }

    private static func promptStatus(_ message: Row) -> TranscriptTableAccessory? {
      if let outcome = message.startupDelivery { return .startupDelivery(outcome) }
      return message.interrupted ? .interrupted : nil
    }

    /// The message row `row` shows, when a text cell can draw all of it at `ramp`.
    /// - Parameters:
    ///   - row: The row.
    ///   - ramp: The reading ramp the text splits at.
    ///   - expandsPrompt: A long prompt shows whole; it starts collapsed.
    ///   - expandsOrigin: A message from another session shows whole; it starts collapsed.
    ///   - commands: The session's commands, whose leading one a prompt tints.
    ///   - attachmentOnlyAnswers: The renderer can lay out a reply consisting entirely of attachments.
    ///   - awaitingPrompts: The renderer provides the pending prompt's caption and action row.
    /// - Returns: A text-cell message, or `nil` when another renderer should handle the row.
    static func make(
      _ row: TranscriptTableRow, ramp: TypeRamp, expandsPrompt: Bool = false,
      expandsOrigin: Bool = false, commands: [SlashCommand] = [],
      attachmentOnlyAnswers: Bool = false, awaitingPrompts: Bool = false
    ) -> Self? {
      guard case .segment(let entry) = row.content,
        case .item(.message(let message)) =
          entry.segment
      else { return nil }
      guard !message.isStreaming,
        message.awaitingAgentSince == nil
          || (awaitingPrompts && message.role == .user && message.originSessionId == nil)
      else { return nil }
      let decoration = entry.decorations[message.id] ?? MessageDecoration()
      let attachments: [Entry] =
        message.attachments.isEmpty ? [] : [.accessory(.attachments(message.attachments))]
      // Content this app can't show follows the text and attachments, in a bubble or not.
      let unsupported: [Entry] = message.activity.map { [.accessory(.unsupported($0))] } ?? []
      var made: Self
      switch message.role {
      case .assistant:
        guard !message.text.isEmpty || (attachmentOnlyAnswers && !attachments.isEmpty) else {
          return nil
        }
        let markdown = decoration.linkedText?.markdown ?? message.text
        let text = Self.pieces(of: markdown, ramp: ramp)
        let interrupted: [Entry] = message.interrupted ? [.accessory(.interrupted)] : []
        made = Self(
          role: .answer, row: message, decoration: decoration, markdown: markdown,
          split: MessageTextSplits.shared.split(markdown, ramp: ramp),
          entries: (text.isEmpty ? [.empty] : text) + attachments + unsupported + interrupted)
      case .user:
        // Attachments lead the bubble, then the body, then content this app can't show.
        let body = promptBody(
          message, ramp: ramp, expands: expandsPrompt, commands: commands,
          references: decoration.promptReferences)
        made = Self(
          role: .user, row: message, decoration: decoration, markdown: body.markdown,
          split: MessageTextSplits.shared.split(body.markdown, ramp: ramp),
          entries: attachments + body.entries + unsupported, promptFold: body.fold)
        made = made.fromSession(message.originSessionId, expands: expandsOrigin, ramp: ramp)
        made.belowBubble = promptStatus(message)
        // A shared session shows another author's initials beside their prompt.
        if decoration.showsAvatar { made.avatar = message.author }
      case .tool:
        return nil
      }
      // Leave rows without visible content to the full row layout.
      guard made.entries.contains(where: { if case .empty = $0 { false } else { true } }) else {
        return nil
      }
      return made
    }

    /// A user's prompt's body: the markdown it shows, what it stacks and a long prompt's fold.
    private struct PromptBody {
      var markdown: String
      var entries: [Entry]
      var fold: PromptFold?
    }

    /// A user's prompt's body as ``UserPromptBody`` stacks it: its mentions' chips, its text
    /// and a long prompt's toggle. A prompt of attachments alone has no body.
    private static func promptBody(
      _ message: Row, ramp: TypeRamp, expands: Bool, commands: [SlashCommand],
      references: ChatPullRequestReferences?
    ) -> PromptBody {
      // A reply to an agent's questions: each answer under its quoted question, in one run.
      if let reply = QuestionReplyMarkdown.text(message.questionReplies) {
        return PromptBody(markdown: reply, entries: pieces(of: reply, ramp: ramp))
      }
      let prompt = UserPrompt.parse(message.text)
      var markdown = prompt.text
      var fold: PromptFold?
      var toggle: [Entry] = []
      // A long prompt shows its start and "Show full prompt" until the reader expands it.
      if let collapsed = UserPrompt.collapsed(prompt.text) {
        fold = expands ? .expanded : .collapsed
        if !expands { markdown = collapsed + "\u{2026}" }
        let title = expands ? UserPrompt.collapseTitle : UserPrompt.expandTitle(prompt.text)
        toggle = [.accessory(.promptToggle(title: title, collapses: expands))]
      }
      // A design-tool message shows its words and what it was about; another session's stays.
      var subject: [Entry] = []
      if message.originSessionId == nil, var design = DesignRequest.parse(prompt.text) {
        if fold == .collapsed { design = design.clipped(to: UserPrompt.collapseThreshold) }
        markdown = design.request
        subject = [.accessory(.designSubject(design))]
      } else if message.originSessionId == nil, message.attachments.isEmpty {
        markdown = PromptCommand.marked(markdown, commands: commands)
      }
      markdown = references?.resolve(markdown)?.markdown ?? markdown
      let mentions: [Entry] =
        prompt.mentions.isEmpty ? [] : [.accessory(.mentions(prompt.mentions))]
      var body = mentions + pieces(of: markdown, ramp: ramp) + subject + toggle
      if body.isEmpty, !message.text.isEmpty { body = [.empty] }
      return PromptBody(markdown: markdown, entries: body, fold: fold)
    }

    /// The prompt as a message another session sent, when `origin` names it: its sender over it,
    /// or, collapsed (as it starts), its sender and first line in place of its text.
    private func fromSession(_ origin: String?, expands: Bool, ramp: TypeRamp) -> Self {
      guard let origin else { return self }
      guard !expands else {
        return Self(
          role: role, row: row, decoration: decoration, markdown: markdown, split: split,
          entries: [.accessory(.origin(sessionID: origin))] + entries, promptFold: promptFold,
          originFold: .expanded)
      }
      let preview = SessionOrigin.preview(row.text)
      return Self(
        role: role, row: row, decoration: decoration, markdown: "",
        split: MessageTextSplits.shared.split("", ramp: ramp),
        entries: [.accessory(.collapsedOrigin(sessionID: origin, preview: preview))],
        originFold: .collapsed)
    }

    /// The pieces `markdown` splits into at `ramp`.
    private static func pieces(of markdown: String, ramp: TypeRamp) -> [Entry] {
      guard !markdown.isEmpty else { return [] }
      return MessageTextSplits.shared.split(markdown, ramp: ramp).pieces.map(Entry.piece)
    }

    /// Accessories in display order, including any status below the prompt bubble.
    var accessories: [TranscriptTableAccessory] {
      let stacked = entries.compactMap { entry -> TranscriptTableAccessory? in
        if case .accessory(let accessory) = entry { return accessory }
        return nil
      }
      return stacked + (belowBubble.map { [$0] } ?? [])
    }

    /// The gap above each entry, as the row's stacks space them: a small gap between any two,
    /// and a piece of text its own gap after another piece.
    var gaps: [CGFloat] {
      var gaps: [CGFloat] = []
      var afterPiece = false
      for entry in entries {
        switch entry {
        case .piece(let piece):
          gaps.append(piece.gapAbove + (gaps.isEmpty || afterPiece ? 0 : Theme.Spacing.small))
          afterPiece = true
        case .accessory, .empty:
          gaps.append(gaps.isEmpty ? 0 : Theme.Spacing.small)
          afterPiece = false
        }
      }
      return gaps
    }

    /// One run of text blocks, the gap above it and the inline math its paragraphs typeset.
    struct Run {
      var id: Int
      var gapAbove: CGFloat
      var blocks: [MarkdownBlock]
      var inlineMath: [String]
    }

    /// The text runs, top to bottom.
    var runs: [Run] {
      split.pieces.compactMap { piece in
        guard case .text(let blocks) = piece.content else { return nil }
        return Run(
          id: piece.id, gapAbove: piece.gapAbove, blocks: blocks, inlineMath: piece.inlineMath)
      }
    }
  }

  /// Where a text cell puts a message at a table width: the chat column, as
  /// ``TranscriptColumn`` places it, and the widths the text lays out at.
  struct TranscriptTableTextMetrics: Equatable {
    /// The column's leading edge and width in the cell.
    var columnX: CGFloat
    var columnWidth: CGFloat
    let hasHinge: Bool

    /// The column in a cell `width` wide. A column narrower than its limit snaps down to a
    /// multiple of `snap` (0 for none), so a width dragged a point at a time lays text out only
    /// now and then; one with room for `ceiling` takes exactly that.
    init(
      width: CGFloat, layoutWidth: LayoutWidth, maxWidth: CGFloat, snap: CGFloat = 0,
      ceiling: CGFloat = .infinity, hasHinge: Bool = false, isRightToLeft: Bool = false
    ) {
      self.hasHinge = hasHinge
      let sides = TranscriptColumnInsets(layoutWidth: layoutWidth, hasHinge: hasHinge)
      let limit = layoutWidth == .compact ? CGFloat.infinity : maxWidth
      var columnWidth = max(0, min(limit, width - sides.leading - sides.trailing))
      if columnWidth >= ceiling {
        columnWidth = ceiling
      } else if snap > 0, columnWidth < limit {
        columnWidth = (columnWidth / snap).rounded(.down) * snap
      }
      self.columnWidth = columnWidth
      let centered = ((width - columnWidth - sides.leading - sides.trailing) / 2).rounded(.down)
      columnX = centered + (isRightToLeft ? sides.trailing : sides.leading)
    }

    /// The space a bubble keeps on its leading side, as the stack's spacer does.
    static func bubbleLead(_ layoutWidth: LayoutWidth) -> CGFloat {
      (layoutWidth == .compact ? Theme.Spacing.extraLarge : Theme.Spacing.section)
        + Theme.Spacing.small
    }

    static let avatarLane: CGFloat = 24 + Theme.Spacing.small

    func promptWidth(_ layoutWidth: LayoutWidth, besideAvatar: Bool = false) -> CGFloat {
      let lane = besideAvatar ? Self.avatarLane : 0
      let bubble = min(
        hasHinge ? .infinity : Theme.userMessageWidth,
        columnWidth - (hasHinge ? 0 : Self.bubbleLead(layoutWidth)) - lane)
      return max(0, bubble - 2 * Theme.Spacing.bubbleHorizontal(hasHinge: hasHinge))
    }
  }

// MARK: - TranscriptStreamingAnswer

extension MarkdownBlock {
    /// Selectable prose without the controls and layers required by richer blocks.
    nonisolated var isTranscriptProse: Bool {
      switch self {
      case .paragraph, .heading: true
      case .list(_, _, let items):
        items.allSatisfy { $0.task == .none && $0.blocks.allSatisfy(\.isTranscriptProse) }
      default: false
      }
    }
  }

  /// Each streaming answer's incremental parse and most recent TextKit document.
  @MainActor
  final class TranscriptTableStreamingText {
    @MainActor
    private final class Stream {
      let memo = MarkdownRenderMemo()
      var source: String?
      var serial = -1
      var split: MessageTextSplit?
      // Only the last prose piece is still growing. Earlier pieces can reuse their finished documents.
      var closed: [Int: (blocks: [MarkdownBlock], document: MessageTextDocument)] = [:]
      var builder: MessageTextStreamBuilder?
      var document: MessageTextDocument?
    }
    private var streams: [String: Stream] = [:]

    func removeFinished(in model: TranscriptTableModel) {
      for id in streams.keys {
        guard let index = model.index(of: id), case .segment(let entry) = model.rows[index].content,
          case .item(.message(let message)) = entry.segment, message.isStreaming
        else {
          streams.removeValue(forKey: id)
          continue
        }
      }
    }

    func message(for row: TranscriptTableRow, ramp: TypeRamp, serial: Int)
      -> TranscriptTableTextMessage?
    {
      guard case .segment(let entry) = row.content,
        case .item(.message(let message)) = entry.segment, message.role == .assistant,
        message.isStreaming, !message.interrupted,
        message.awaitingAgentSince == nil, message.activity == nil, message.attachments.isEmpty
      else { return nil }
      let decoration = entry.decorations[message.id] ?? MessageDecoration()
      if message.text.isEmpty {
        streams[row.id] = nil
        return TranscriptTableTextMessage(
          role: .answer, row: message, decoration: decoration, markdown: "",
          split: MessageTextSplit([], ramp: ramp), entries: [.accessory(.preparing)])
      }
      let text = decoration.linkedText?.markdown ?? message.text
      let stream: Stream
      if let current = streams[row.id] {
        stream = current
      } else {
        stream = Stream()
        streams[row.id] = stream
      }
      if stream.source != text || stream.serial != serial {
        let blocks = stream.memo.blocks(for: text, isStreaming: true)
        let next = MessageTextSplit(blocks, ramp: ramp)
        let oldCount = stream.split?.pieces.count ?? 0
        stream.split = !next.pieces.isEmpty && next.pieces.allSatisfy(Self.supports) ? next : nil
        if stream.serial != serial || stream.split == nil {
          stream.builder = nil
          stream.closed.removeAll()
        } else if next.pieces.count < oldCount, !stream.closed.isEmpty {
          stream.closed = stream.closed.filter { $0.key < next.pieces.count - 1 }
        }
        stream.source = text
        stream.serial = serial
        stream.document = nil
      }
      guard let split = stream.split else { return nil }
      return TranscriptTableTextMessage(
        role: .answer, row: message, decoration: decoration, markdown: text, split: split,
        entries: split.pieces.map(TranscriptTableTextMessage.Entry.piece) + [
          .accessory(.responding)
        ])
    }

    private static func supports(_ piece: MessageTextPiece) -> Bool {
      switch piece.content {
      case .text: return piece.inlineMath.isEmpty
      #if os(macOS)
        case .block(.table(let table)): return MacMarkdownTable.supports(table)
      #endif
      case .block: return false
      }
    }

    #if os(iOS)
      func document(for message: TranscriptTableTextMessage, palette: MessageTextPalette)
        -> MessageTextDocument?
      {
        guard let run = message.runs.first else { return nil }
        return document(for: run.blocks, piece: run.id, in: message, palette: palette)
      }
    #endif

    func document(
      for blocks: [MarkdownBlock], piece: Int, in message: TranscriptTableTextMessage,
      palette: MessageTextPalette
    ) -> MessageTextDocument {
      let stream = streams[message.row.id]
      if piece != message.split.pieces.last?.id {
        if let cached = stream?.closed[piece], cached.blocks == blocks { return cached.document }
        var builder = MessageTextBuilder(palette: palette)
        let made = builder.document(blocks)
        stream?.closed[piece] = (blocks, made)
        return made
      }
      if let document = stream?.document { return document }
      let builder = stream?.builder ?? MessageTextStreamBuilder(palette: palette)
      stream?.builder = builder
      let made = builder.document(blocks)
      stream?.document = made
      return made
    }
  }

// MARK: - TranscriptSecondaryProse

/// Selectable Markdown for task goals, review comments and streaming thoughts.
final class TranscriptSecondaryProse: NSObject {
    fileprivate let environment: TranscriptTableEnvironment
    private let usesSecondaryColor: Bool
    private let currentPalette: () -> MessageTextPalette?
    private var memo: MarkdownRenderMemo?
    private var builder: MessageTextStreamBuilder?
    fileprivate var document: MessageTextDocument?
    private var source: String?
    fileprivate var view: SecondaryProseView?

    init(
      environment: TranscriptTableEnvironment, usesSecondaryColor: Bool = true,
      palette: @escaping () -> MessageTextPalette?
    ) {
      self.usesSecondaryColor = usesSecondaryColor
      self.environment = environment
      currentPalette = palette
    }

    convenience init(style: TranscriptNativeTextStyle) {
      self.init(environment: style.environment) {
        guard style.isEnabled, style.environment.values?.markdownOutputRendering == .rich else {
          return nil
        }
        return style.palette
      }
    }

    static func supports(_ blocks: [MarkdownBlock]) -> Bool {
      !blocks.isEmpty && blocks.allSatisfy(\.isTranscriptProse)
        && MarkdownBlock.inlineMath(in: blocks).isEmpty
        && MarkdownBlock.citedPaths(in: blocks).isEmpty
    }

    var textView: NativeView? { view }

    func close() {
      memo = nil
      removeText()
    }

    private func removeText() {
      view?.removeFromSuperview()
      view = nil
      document = nil
      builder = nil
      source = nil
    }

    /// Returns nil for content that needs the full Markdown renderer.
    func show(
      _ text: String?, streaming: Bool, in parent: NativeView, at origin: CGPoint,
      width: CGFloat
    ) -> CGFloat? {
      guard let text, width > 0, let palette = currentPalette() else {
        close()
        return nil
      }
      if palette.style != document?.palette.style { removeText() }
      guard let next = formatted(text, streaming: streaming, palette: palette) else {
        removeText()
        return nil
      }
      if let view, next === document, width == view.frame.width {
        view.frame.origin = origin
        return view.frame.height
      }
      let appends = streaming && source.map { text.hasPrefix($0) } == true
      let height = presentDocument(
        next, palette: palette, streaming: streaming, appends: appends, in: parent, at: origin,
        width: width)
      document = next
      source = text
      return height
    }

    private func formatted(_ text: String, streaming: Bool, palette: MessageTextPalette)
      -> MessageTextDocument?
    {
      if let document, text == source, streaming == document.endsOpen { return document }
      let memo = self.memo ?? MarkdownRenderMemo()
      self.memo = memo
      let blocks = memo.blocks(for: text, isStreaming: streaming)
      guard Self.supports(blocks) else { return nil }
      let ink = usesSecondaryColor ? palette.secondaryProse : palette
      if streaming {
        let formatter = builder ?? MessageTextStreamBuilder(palette: ink)
        builder = formatter
        return formatter.document(blocks)
      }
      builder = nil
      var formatter = MessageTextBuilder(palette: ink)
      return formatter.document(blocks)
    }
  }

#if os(macOS)
  fileprivate typealias SecondaryProseView = MessageTextContentView

  extension TranscriptSecondaryProse {
    fileprivate func presentDocument(
      _ next: MessageTextDocument, palette _: MessageTextPalette, streaming: Bool, appends: Bool,
      in parent: NativeView, at origin: CGPoint, width: CGFloat
    ) -> CGFloat {
      let field = view ?? MessageTextContentView(document: next, isStreaming: streaming)
      if view == nil {
        field.openURL = { [weak environment] url in
          guard let values = environment?.values else { return }
          TranscriptTableTextCell.openURL(in: values)(url)
        }
        parent.addSubview(field)
        view = field
      }
      field.updateTranscript(next, streaming: streaming, appends: appends)
      let height = field.fittingSize(for: width, fillsWidth: true).height
      field.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
      return height
    }
  }
#else
  fileprivate typealias SecondaryProseView = MessageTextSelectionView

  extension TranscriptSecondaryProse: UITextViewDelegate {
    fileprivate func presentDocument(
      _ next: MessageTextDocument, palette: MessageTextPalette, streaming _: Bool, appends: Bool,
      in parent: NativeView, at origin: CGPoint, width: CGFloat
    ) -> CGFloat {
      let field = view ?? MessageTextSelectionView(usingTextLayoutManager: true)
      if view == nil {
        field.configureForTranscript(delegate: self)
        field.linkTextAttributes = [
          .foregroundColor: palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        parent.addSubview(field)
        view = field
      }
      field.updateTranscript(next, replacing: document, appends: appends)
      let height = ceil(
        field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      field.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
      return height
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem,
      defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.environment.openLink(url) }
    }
  }
#endif

// MARK: - TranscriptTableCLIText

/// A settled CLI answer, prompt, turn footer or tool run that TextKit can draw as one block.
/// Rich content, attachments, interruptions and sub-agents use the full row layout.
nonisolated struct TranscriptTableCLIText: Sendable {
  enum Kind: Sendable {
    case answer
    case prompt
    case footer
    case work
  }

  let kind: Kind
  let spec: CLITextSpec
  /// The message, for its actions; `nil` for a footer and tool work.
  var message: Row?
  var decoration = MessageDecoration()
  /// Tool work's regions' targets, and the Worked group the reader may collapse.
  var work: CLIWork?
  var group: String?

  /// The CLI text `row` shows, when a CLI text cell can draw all of it in `rendering`.
  @MainActor
  static func make(
    _ row: TranscriptTableRow, rendering: OutputRendering, palette: CLIPalette,
    expansions: CLIWorkExpansions
  ) -> Self? {
    guard rendering != .rich, case .block(let entry) = row.content else { return nil }
    switch entry.block {
    case .footer(_, let text):
      guard !text.isEmpty else { return nil }
      return Self(kind: .footer, spec: .footer(text))
    case .segment(.item(.message(let message))):
      return settledMessage(
        message, decoration: entry.decorations[message.id] ?? MessageDecoration(),
        rendering: rendering)
    case .segment(.worked(let id, _, let items, let isLive)):
      guard !isLive else { return nil }
      return work(items, group: id, palette: palette, expansions: expansions)
    case .segment(.item(let item)):
      return work([item], group: nil, palette: palette, expansions: expansions)
    }
  }

  @MainActor
  static func settledMessage(
    _ message: Row, decoration: MessageDecoration, rendering: OutputRendering
  )
    -> Self?
  {
    // The full prompt view keeps references linked across CLI quotes and commands.
    guard decoration.promptReferences?.resolve(message.text) == nil, !message.isStreaming,
      !message.text.isEmpty, message.attachments.isEmpty, message.awaitingAgentSince == nil,
      message.activity == nil, !message.interrupted, message.startupDelivery == nil,
      message.originSessionId == nil,
      let spec = spec(of: message, rendering: rendering, linked: decoration.linkedText)
    else { return nil }
    return Self(
      kind: message.role == .user ? .prompt : .answer, spec: spec, message: message,
      decoration: decoration)
  }

  @MainActor
  private static func work(
    _ items: [TranscriptItem], group: String?, palette: CLIPalette,
    expansions: CLIWorkExpansions
  ) -> Self? {
    guard let work = CLIWork.make(items, group: group, palette: palette, expansions: expansions)
    else { return nil }
    return Self(kind: .work, spec: .work(work.spec), work: work, group: group)
  }

  /// What a settled message draws as: an answer in its rendering, a prompt as typed.
  private static func spec(of message: Row, rendering: OutputRendering, linked: LinkedChatText?)
    -> CLITextSpec?
  {
    switch (message.role, rendering) {
    case (.assistant, .plain):
      return linked.map { .linkedPlain(message.text, $0.spans) } ?? .plain(message.text)
    case (.assistant, .styled):
      let markdown = linked?.markdown ?? message.text
      return MarkdownCache.shared.blocks(for: markdown).isEmpty ? nil : .styled(markdown)
    case (.user, _):
      let source = UserPrompt.source(message)
      return UserPrompt.runs(source).isEmpty ? nil : .prompt(source)
    case (.assistant, .rich), (.tool, _):
      return nil
    }
  }
}

// MARK: - TranscriptTableCLIWork

/// What the reader acts on in a turn's tool work: a tool call's or an explored line's steps, an
/// activity, by the id of its region in the text.
nonisolated enum CLIWorkTarget: Sendable {
  case steps([CLIToolStep])
  case activity(Row)
}

/// A turn's tool work as a CLI text cell draws it: what it draws, and what each of its regions
/// acts on.
nonisolated struct CLIWork: Sendable {
  var spec: CLIWorkSpec
  var targets: [String: CLIWorkTarget]

  /// The work `items` show, as ``CLIWorkGroup`` draws it, when a CLI text cell can draw all of
  /// it: settled tool calls (not a sub-agent's) without attachments, and reasoning. `group` is
  /// the Worked group the reader may collapse.
  @MainActor
  static func make(
    _ items: [TranscriptItem], group: String?, palette: CLIPalette,
    expansions: CLIWorkExpansions
  ) -> Self? {
    if let group, expansions.isCollapsed(group) {
      let summary = CLIWorkCell(id: group, line: CLIWorkGroup.summary(of: items), marker: nil)
      return Self(spec: CLIWorkSpec(cells: [summary]), targets: [:])
    }
    var work = Self(spec: CLIWorkSpec(cells: []), targets: [:])
    for item in items {
      switch item {
      case .message, .toolFragment:
        return nil
      case .activity(let row):
        guard work.addActivity(row, palette: palette, expansions: expansions) else { return nil }
      case .tools(_, let entries):
        guard work.addTools(entries, palette: palette, expansions: expansions) else {
          return nil
        }
      }
    }
    return work.spec.cells.isEmpty ? nil : work
  }

  /// A reasoning line, a notice or a marker, as ``CLIActivityLine`` draws it; what opens under
  /// it (a thought's text, a notice's body) once opened.
  @MainActor private mutating func addActivity(
    _ row: Row, palette: CLIPalette, expansions: CLIWorkExpansions
  ) -> Bool {
    guard let activity = row.activity, !row.isStreaming, row.attachments.isEmpty,
      let line = CLIActivityLine.markerLine(activity, isStreaming: false, palette: palette)
    else { return false }
    var cell = CLIWorkCell(
      id: row.id, line: line, marker: activity.isFailure ? palette.failure : nil, gap: .small)
    if expansions.isOpen(row.id), let text = Self.detailText(of: activity) {
      let action = row.id + "/details"
      cell.details.append(
        .tree(
          CLIWorkTree(
            text: text, color: palette.dim, limit: 40, showsAll: expansions.isOpen(action),
            action: action, indent: 2)))
    }
    spec.cells.append(cell)
    targets[row.id] = .activity(row)
    return true
  }

  /// What an activity line opens to: a thought's text or a notice's body; `nil` when it has
  /// nothing to open.
  static func detailText(of activity: Activity) -> String? {
    switch activity.kind {
    case .reasoning: ReasoningText.text(activity)
    case .systemNotice: TranscriptMarker.noticeBody(activity)
    default: nil
    }
  }

  /// A run of tool calls' cells, as ``CLIToolLines`` draws them.
  @MainActor private mutating func addTools(
    _ entries: [ToolEntry], palette: CLIPalette, expansions: CLIWorkExpansions
  ) -> Bool {
    let hasAttachments = entries.contains {
      !($0.call?.attachments.isEmpty ?? true) || !($0.result?.attachments.isEmpty ?? true)
    }
    guard !entries.contains(where: \.isRunning), !entries.contains(where: CLIAgentTool.isAgent),
      !hasAttachments
    else { return false }
    for cell in CLIToolCell.cells(for: entries) {
      switch cell {
      case .explored(let steps): addExplored(steps, palette: palette, expansions: expansions)
      case .call(let step): addCall(step, palette: palette, expansions: expansions)
      }
    }
    return true
  }

  /// "Explored", then a line for each search, listing and run of reads, each opening its
  /// calls' output.
  @MainActor private mutating func addExplored(
    _ steps: [CLIToolStep], palette: CLIPalette, expansions: CLIWorkExpansions
  ) {
    var header = CLILineText()
    header.append("Explored", bold: true)
    var cell = CLIWorkCell(id: "explored:\(steps.first?.id ?? "")", line: header, marker: nil)
    for (index, line) in CLIExploredLine.lines(for: steps).enumerated() {
      let trees: [CLIWorkTree] =
        expansions.isOpen(line.id)
        ? line.steps.map { step in
          let action = "\(line.id)/\(step.id)"
          return CLIWorkTree(
            text: step.output ?? "(no output)", color: palette.dim, limit: 40,
            showsAll: expansions.isOpen(action), action: action, indent: 2)
        } : []
      cell.details.append(
        .branch(line.text(palette), isFirst: index == 0, id: line.id, trees: trees))
      targets[line.id] = .steps(line.steps)
    }
    spec.cells.append(cell)
  }

  /// A tool call's cell, as ``CLIToolLine`` draws it: its line, then a command's lines and what
  /// it left on the branch.
  @MainActor private mutating func addCall(
    _ step: CLIToolStep, palette: CLIPalette, expansions: CLIWorkExpansions
  ) {
    let files = step.files
    let isOpen = expansions.isOpen(step.id)
    var cell = CLIWorkCell(
      id: step.id, line: step.line(files, palette: palette), marker: step.marker(palette),
      glyph: step.glyph)
    if case .command(let script) = step.call, !step.isEdit {
      let lines = Array(CLIShell.lines(script).dropFirst())
      if !lines.isEmpty {
        cell.details.append(
          .commandLines(
            lines, limit: CLIToolLine.commandLines, showsAll: isOpen, action: step.id))
      }
    }
    if case .plan(let note, let steps) = step.call {
      cell.details.append(.plan(note: note, steps: steps))
    } else if !files.isEmpty, !step.entry.isFailure {
      cell.details.append(
        .diff(
          files, limit: isOpen ? CLIDiffFiles.maxRows : CLIDiffFiles.previewRows,
          action: step.id))
    } else if let output = step.output {
      cell.details.append(
        .tree(
          CLIWorkTree(
            text: output, color: palette.dim, limit: CLIToolLine.previewLines, showsAll: isOpen,
            action: step.id)))
    } else {
      cell.details.append(
        .tree(
          CLIWorkTree(
            text: "(no output)", color: palette.dim, limit: 1, showsAll: true,
            action: step.id)))
    }
    spec.cells.append(cell)
    targets[step.id] = .steps([step])
  }
}
