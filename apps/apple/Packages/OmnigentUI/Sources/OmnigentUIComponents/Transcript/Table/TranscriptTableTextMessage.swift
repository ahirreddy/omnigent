import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private typealias Acc = TranscriptTableAccessory
private typealias Doc = MessageTextDocument
private typealias Palette = MessageTextPalette
private typealias Split = MessageTextSplit
private typealias Splits = MessageTextSplits
private typealias StreamBldr = MessageTextStreamBuilder
private typealias TextMsg = TranscriptTableTextMessage
private typealias Metrics = TranscriptTableTextMetrics
private typealias Expansions = CLIWorkExpansions

struct TranscriptTableTextMessage {
  enum Role { case user, answer }
  enum Entry {
    case accessory(TranscriptTableAccessory)
    case piece(MessageTextPiece)
    case empty
  }
  enum PromptFold { case collapsed, expanded }
  struct Run {
    var id: Int
    var gapAbove: CGFloat
    var blocks: [MarkdownBlock]
    var inlineMath: [String]
  }
  let role: Role
  let row: Row
  let decoration: MessageDecoration
  let markdown: String
  let split: MessageTextSplit
  let entries: [Entry]
  var promptFold: PromptFold?
  var originFold: PromptFold?
  var belowBubble: TranscriptTableAccessory?
  var avatar: String?
  var speaker: String? {
    role == .user ? (decoration.showsAvatar ? "\(row.author ?? "Someone") said" : "You said") : nil
  }
  var tableForLookahead: (piece: Int, table: MarkdownTable)? {
    guard role == .answer, markdown.utf8.count <= 8 * 1024 else { return nil }
    let limit = 48
    for piece in split.pieces {
      guard case .block(.table(let tbl)) = piece.content else { continue }
      guard tbl.rows.count <= limit,
        tbl.rows.reduce(tbl.header.count, { $0 + $1.count }) <= limit
      else { return nil }
      return (piece.id, tbl)
    }
    return nil
  }
  func textWidth(_ metrics: TranscriptTableTextMetrics, layoutWidth: LayoutWidth) -> CGFloat {
    role == .answer
      ? metrics.columnWidth : metrics.promptWidth(layoutWidth, besideAvatar: avatar != nil)
  }
  private static func promptStatus(_ msg: Row, decoration: MessageDecoration) -> Acc? {
    msg.startupDelivery.map(Acc.startupDelivery) ?? (msg.interrupted ? .interrupted : nil)
      ?? (msg.awaitingAgentSince == nil ? decoration.promptState.map(Acc.promptState) : nil)
  }
  static func make(
    _ row: TranscriptTableRow, ramp: TypeRamp, expandsPrompt: Bool = false,
    expandsOrigin: Bool = false, commands: [SlashCommand] = [], attachmentOnlyAnswers: Bool = false,
    awaitingPrompts: Bool = false
  ) -> Self? {
    guard case .segment(let entry) = row.content, case .item(.message(let msg)) = entry.segment,
      !msg.isStreaming,
      msg.awaitingAgentSince == nil
        || (awaitingPrompts && msg.role == .user && msg.originSessionId == nil)
    else { return nil }
    let dec = entry.decorations[msg.id] ?? MessageDecoration()
    let atts: [Entry] = msg.attachments.isEmpty ? [] : [.accessory(.attachments(msg.attachments))]
    let unsup: [Entry] = msg.activity.map { [.accessory(.unsupported($0))] } ?? []
    var made: Self
    switch msg.role {
    case .assistant:
      guard !msg.text.isEmpty || (attachmentOnlyAnswers && !atts.isEmpty) else { return nil }
      let bodyText = dec.linkedText?.markdown ?? msg.text
      let text = Self.pieces(of: bodyText, ramp: ramp)
      let intr: [Entry] = msg.interrupted ? [.accessory(.interrupted)] : []
      made = Self(
        role: .answer, row: msg, decoration: dec, markdown: bodyText,
        split: Splits.shared.split(bodyText, ramp: ramp),
        entries: (text.isEmpty ? [.empty] : text) + atts + unsup + intr)
    case .user:
      let body = promptBody(
        msg, ramp: ramp, expands: expandsPrompt, commands: commands,
        references: dec.promptReferences)
      made = Self(
        role: .user, row: msg, decoration: dec, markdown: body.markdown,
        split: Splits.shared.split(body.markdown, ramp: ramp),
        entries: atts + body.entries + unsup, promptFold: body.fold)
      made = made.fromSession(msg.originSessionId, expands: expandsOrigin, ramp: ramp)
      made.belowBubble = promptStatus(msg, decoration: dec)
      if dec.showsAvatar { made.avatar = msg.author }
    case .tool: return nil
    }
    return made.entries.contains { if case .empty = $0 { false } else { true } } ? made : nil
  }
  private struct PromptBody {
    var markdown: String
    var entries: [Entry]
    var fold: PromptFold?
  }
  private static func promptBody(
    _ msg: Row, ramp: TypeRamp, expands: Bool, commands: [SlashCommand],
    references: ChatPullRequestReferences?
  ) -> PromptBody {
    if let reply = QuestionReplyMarkdown.text(msg.questionReplies) {
      return PromptBody(markdown: reply, entries: pieces(of: reply, ramp: ramp))
    }
    let prompt = UserPrompt.parse(msg.text)
    var (bodyText, fold, toggle, subject) = (
      prompt.text, nil as PromptFold?, [] as [Entry], [] as [Entry]
    )
    if let col = UserPrompt.collapsed(prompt.text) {
      fold = expands ? .expanded : .collapsed
      if !expands { bodyText = col + "\u{2026}" }
      let title = expands ? UserPrompt.collapseTitle : UserPrompt.expandTitle(prompt.text)
      toggle = [.accessory(.promptToggle(title: title, collapses: expands))]
    }
    if msg.originSessionId == nil, var design = DesignRequest.parse(prompt.text) {
      if fold == .collapsed { design = design.clipped(to: UserPrompt.collapseThreshold) }
      (bodyText, subject) = (design.request, [.accessory(.designSubject(design))])
    } else if msg.originSessionId == nil, msg.attachments.isEmpty {
      bodyText = PromptCommand.marked(bodyText, commands: commands)
    }
    bodyText = references?.resolve(bodyText)?.markdown ?? bodyText
    let mentions: [Entry] = prompt.mentions.isEmpty ? [] : [.accessory(.mentions(prompt.mentions))]
    var body = mentions + pieces(of: bodyText, ramp: ramp) + subject + toggle
    if body.isEmpty, !msg.text.isEmpty { body = [.empty] }
    return PromptBody(markdown: bodyText, entries: body, fold: fold)
  }
  private func fromSession(_ origin: String?, expands: Bool, ramp: TypeRamp) -> Self {
    guard let origin else { return self }
    if expands {
      return Self(
        role: role, row: row, decoration: decoration, markdown: markdown, split: split,
        entries: [.accessory(.origin(sessionID: origin))] + entries, promptFold: promptFold,
        originFold: .expanded)
    }
    return Self(
      role: role, row: row, decoration: decoration, markdown: "",
      split: Splits.shared.split("", ramp: ramp),
      entries: [
        .accessory(.collapsedOrigin(sessionID: origin, preview: SessionOrigin.preview(row.text)))
      ], originFold: .collapsed)
  }
  private static func pieces(of markdown: String, ramp: TypeRamp) -> [Entry] {
    markdown.isEmpty ? [] : Splits.shared.split(markdown, ramp: ramp).pieces.map(Entry.piece)
  }
  var accessories: [TranscriptTableAccessory] {
    entries.compactMap { if case .accessory(let acc) = $0 { acc } else { nil } }
      + (belowBubble.map { [$0] } ?? [])
  }
  var gaps: [CGFloat] {
    var (gaps, afterPiece) = ([] as [CGFloat], false)
    for entry in entries {
      switch entry {
      case .piece(let piece):
        gaps.append(piece.gapAbove + (gaps.isEmpty || afterPiece ? 0 : Gap.small))
        afterPiece = true
      case .accessory, .empty:
        gaps.append(gaps.isEmpty ? 0 : Gap.small)
        afterPiece = false
      }
    }
    return gaps
  }
  var runs: [Run] {
    split.pieces.compactMap { piece in
      guard case .text(let blocks) = piece.content else { return nil }
      return Run(
        id: piece.id, gapAbove: piece.gapAbove, blocks: blocks, inlineMath: piece.inlineMath)
    }
  }
}
struct TranscriptTableTextMetrics: Equatable {
  static let avatarLane: CGFloat = 24 + Gap.small
  var columnX, columnWidth: CGFloat
  let hasHinge: Bool
  init(
    width: CGFloat, layoutWidth: LayoutWidth, maxWidth: CGFloat, snap: CGFloat = 0,
    ceiling: CGFloat = .infinity, hasHinge: Bool = false, isRightToLeft: Bool = false
  ) {
    self.hasHinge = hasHinge
    let sides = TranscriptColumnInsets(layoutWidth: layoutWidth, hasHinge: hasHinge)
    let limit = layoutWidth == .compact ? CGFloat.infinity : maxWidth
    var col = max(0, min(limit, width - sides.leading - sides.trailing))
    if col >= ceiling {
      col = ceiling
    } else if snap > 0, col < limit {
      col = (col / snap).rounded(.down) * snap
    }
    columnWidth = col
    let centered = ((width - col - sides.leading - sides.trailing) / 2).rounded(.down)
    columnX = centered + (isRightToLeft ? sides.trailing : sides.leading)
  }
  static func bubbleLead(_ layoutWidth: LayoutWidth) -> CGFloat {
    (layoutWidth == .compact ? Gap.extraLarge : Gap.section) + Gap.small
  }
  func promptWidth(_ layoutWidth: LayoutWidth, besideAvatar: Bool = false) -> CGFloat {
    let lane = besideAvatar ? Self.avatarLane : 0
    let bubble = min(
      hasHinge ? .infinity : Theme.userMessageWidth,
      columnWidth - (hasHinge ? 0 : Self.bubbleLead(layoutWidth)) - lane)
    return max(0, bubble - 2 * Gap.bubbleHorizontal(hasHinge: hasHinge))
  }
}
extension MarkdownBlock {
  nonisolated var isTranscriptProse: Bool {
    switch self {
    case .paragraph, .heading: true
    case .list(_, _, let items):
      items.allSatisfy { $0.task == .none && $0.blocks.allSatisfy(\.isTranscriptProse) }
    default: false
    }
  }
}
@MainActor final class TranscriptTableStreamingText {
  @MainActor private final class Stream {
    let memo = MarkdownRenderMemo()
    var (source, serial, split) = (nil as String?, -1, nil as Split?)
    var closed: [Int: (blocks: [MarkdownBlock], document: Doc)] = [:]
    var (builder, document) = (nil as StreamBldr?, nil as Doc?)
  }
  private var streams: [String: Stream] = [:]
  func removeFinished(in model: TranscriptTableModel) {
    for id in streams.keys {
      guard let idx = model.index(of: id), case .segment(let entry) = model.rows[idx].content,
        case .item(.message(let msg)) = entry.segment, msg.isStreaming
      else {
        streams.removeValue(forKey: id)
        continue
      }
    }
  }
  func message(for row: TranscriptTableRow, ramp: TypeRamp, serial: Int)
    -> TranscriptTableTextMessage?
  {
    guard case .segment(let entry) = row.content, case .item(.message(let msg)) = entry.segment,
      msg.role == .assistant, msg.isStreaming, !msg.interrupted, msg.awaitingAgentSince == nil,
      msg.activity == nil, msg.attachments.isEmpty
    else { return nil }
    let dec = entry.decorations[msg.id] ?? MessageDecoration()
    if msg.text.isEmpty {
      streams[row.id] = nil
      return TextMsg(
        role: .answer, row: msg, decoration: dec, markdown: "", split: Split([], ramp: ramp),
        entries: [.accessory(.preparing)])
    }
    let text = dec.linkedText?.markdown ?? msg.text
    let stream = streams[row.id] ?? Stream()
    streams[row.id] = stream
    if stream.source != text || stream.serial != serial {
      let blocks = stream.memo.blocks(for: text, isStreaming: true)
      let next = Split(blocks, ramp: ramp)
      let oldCount = stream.split?.pieces.count ?? 0
      stream.split = !next.pieces.isEmpty && next.pieces.allSatisfy(Self.supports) ? next : nil
      if stream.serial != serial || stream.split == nil {
        (stream.builder, stream.closed) = (nil, [:])
      } else if next.pieces.count < oldCount, !stream.closed.isEmpty {
        stream.closed = stream.closed.filter { $0.key < next.pieces.count - 1 }
      }
      (stream.source, stream.serial, stream.document) = (text, serial, nil)
    }
    guard let split = stream.split else { return nil }
    return TextMsg(
      role: .answer, row: msg, decoration: dec, markdown: text, split: split,
      entries: split.pieces.map(TextMsg.Entry.piece) + [.accessory(.responding)])
  }
  private static func supports(_ piece: MessageTextPiece) -> Bool {
    switch piece.content {
    case .text: return piece.inlineMath.isEmpty
    #if os(macOS)
      case .block(.table(let tbl)): return MacMarkdownTable.supports(tbl)
    #endif
    case .block: return false
    }
  }
  #if os(iOS)
    func document(for msg: TextMsg, palette: Palette) -> Doc? {
      msg.runs.first.map { document(for: $0.blocks, piece: $0.id, in: msg, palette: palette) }
    }
  #endif
  func document(
    for blocks: [MarkdownBlock], piece: Int, in msg: TranscriptTableTextMessage,
    palette: MessageTextPalette
  ) -> MessageTextDocument {
    let stream = streams[msg.row.id]
    if piece != msg.split.pieces.last?.id {
      if let cached = stream?.closed[piece], cached.blocks == blocks { return cached.document }
      var bldr = MessageTextBuilder(palette: palette)
      let made = bldr.document(blocks)
      stream?.closed[piece] = (blocks, made)
      return made
    }
    if let doc = stream?.document { return doc }
    let bldr = stream?.builder ?? StreamBldr(palette: palette)
    let made = bldr.document(blocks)
    stream?.builder = bldr
    stream?.document = made
    return made
  }
}
final class TranscriptSecondaryProse: NSObject {
  fileprivate let environment: TranscriptTableEnvironment
  private let (usesSecondaryColor, currentPalette): (Bool, () -> Palette?)
  private var (memo, builder, source) = (
    nil as MarkdownRenderMemo?, nil as StreamBldr?, nil as String?
  )
  fileprivate var (document, view) = (nil as Doc?, nil as SecondaryProseView?)
  init(
    environment: TranscriptTableEnvironment, usesSecondaryColor: Bool = true,
    palette: @escaping () -> MessageTextPalette?
  ) {
    (self.usesSecondaryColor, self.environment, currentPalette) = (
      usesSecondaryColor, environment, palette
    )
  }
  convenience init(style: TranscriptNativeTextStyle) {
    self.init(environment: style.environment) {
      style.isEnabled && style.environment.values?.markdownOutputRendering == .rich
        ? style.palette : nil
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
    (view, document, builder, source) = (nil, nil, nil, nil)
  }
  func show(
    _ text: String?, streaming: Bool, in parent: NativeView, at origin: CGPoint, width: CGFloat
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
    let hgt = presentDocument(
      next, palette: palette, streaming: streaming, appends: appends, in: parent, width: width)
    view?.frame = CGRect(origin: origin, size: cgSize(width, hgt))
    (document, source) = (next, text)
    return hgt
  }
  private func formatted(_ text: String, streaming: Bool, palette: Palette) -> Doc? {
    if let document, text == source, streaming == document.endsOpen { return document }
    let memo = self.memo ?? MarkdownRenderMemo()
    self.memo = memo
    let blocks = memo.blocks(for: text, isStreaming: streaming)
    guard Self.supports(blocks) else { return nil }
    let ink = usesSecondaryColor ? palette.secondaryProse : palette
    if streaming {
      let fmt = builder ?? StreamBldr(palette: ink)
      builder = fmt
      return fmt.document(blocks)
    }
    builder = nil
    var fmt = MessageTextBuilder(palette: ink)
    return fmt.document(blocks)
  }
}
#if os(macOS)
  private typealias SecondaryProseView = MessageTextContentView
  extension TranscriptSecondaryProse {
    fileprivate func presentDocument(
      _ next: Doc, palette _: Palette, streaming: Bool, appends: Bool, in parent: NativeView,
      width: CGFloat
    ) -> CGFloat {
      let field = view ?? MessageTextContentView(document: next, isStreaming: streaming)
      if view == nil {
        field.openURL = { [weak environment] in environment?.openLink($0) }
        parent.addSubview(field)
        view = field
      }
      field.updateTranscript(next, streaming: streaming, appends: appends)
      return field.fittingSize(for: width, fillsWidth: true).height
    }
  }
#else
  private typealias SecondaryProseView = MessageTextSelectionView
  extension TranscriptSecondaryProse: UITextViewDelegate {
    fileprivate func presentDocument(
      _ next: Doc, palette: Palette, streaming _: Bool, appends: Bool, in parent: NativeView,
      width: CGFloat
    ) -> CGFloat {
      let field = view ?? MessageTextSelectionView(usingTextLayoutManager: true)
      if view == nil {
        field.configureForTranscript(delegate: self)
        field.linkTextAttributes = [
          .foregroundColor: palette.link, .underlineStyle: singleUnderline,
        ]
        parent.addSubview(field)
        view = field
      }
      field.updateTranscript(next, replacing: document, appends: appends)
      return ceil(field.sizeThatFits(cgSize(width, .greatestFiniteMagnitude)).height)
    }
    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.environment.openLink(url) }
    }
  }
#endif
nonisolated struct TranscriptTableCLIText: Sendable {
  enum Kind: Sendable { case answer, prompt, footer, work }
  let kind: Kind
  let spec: CLITextSpec
  var message: Row?
  var decoration = MessageDecoration()
  var work: CLIWork?
  var group: String?
  @MainActor static func make(
    _ row: TranscriptTableRow, rendering: OutputRendering, palette: CLIPalette,
    expansions: CLIWorkExpansions
  ) -> Self? {
    guard rendering != .rich, case .block(let entry) = row.content else { return nil }
    switch entry.block {
    case .footer(_, let text): return text.isEmpty ? nil : Self(kind: .footer, spec: .footer(text))
    case .segment(.item(.message(let msg))):
      return settledMessage(
        msg, decoration: entry.decorations[msg.id] ?? MessageDecoration(), rendering: rendering)
    case .segment(.worked(let id, _, let items, let isLive)):
      return isLive ? nil : work(items, group: id, palette: palette, expansions: expansions)
    case .segment(.item(let item)):
      return work([item], group: nil, palette: palette, expansions: expansions)
    }
  }
  @MainActor static func settledMessage(
    _ msg: Row, decoration: MessageDecoration, rendering: OutputRendering
  ) -> Self? {
    guard decoration.promptReferences?.resolve(msg.text) == nil, !msg.isStreaming,
      !msg.text.isEmpty,
      msg.attachments.isEmpty, msg.awaitingAgentSince == nil, msg.activity == nil, !msg.interrupted,
      msg.startupDelivery == nil, msg.originSessionId == nil,
      let spec = spec(of: msg, rendering: rendering, linked: decoration.linkedText)
    else { return nil }
    return Self(
      kind: msg.role == .user ? .prompt : .answer, spec: spec, message: msg, decoration: decoration)
  }
  @MainActor private static func work(
    _ items: [TranscriptItem], group: String?, palette: CLIPalette, expansions: Expansions
  ) -> Self? {
    CLIWork.make(items, group: group, palette: palette, expansions: expansions).map {
      Self(kind: .work, spec: .work($0.spec), work: $0, group: group)
    }
  }
  private static func spec(of msg: Row, rendering: OutputRendering, linked: LinkedChatText?)
    -> CLITextSpec?
  {
    switch (msg.role, rendering) {
    case (.assistant, .plain):
      linked.map { .linkedPlain(msg.text, $0.spans) } ?? .plain(msg.text)
    case (.assistant, .styled):
      MarkdownCache.shared.blocks(for: linked?.markdown ?? msg.text).isEmpty
        ? nil : .styled(linked?.markdown ?? msg.text)
    case (.user, _):
      UserPrompt.runs(UserPrompt.source(msg)).isEmpty ? nil : .prompt(UserPrompt.source(msg))
    case (.assistant, .rich), (.tool, _): nil
    }
  }
}
nonisolated enum CLIWorkTarget: Sendable {
  case steps([CLIToolStep])
  case activity(Row)
}
nonisolated struct CLIWork: Sendable {
  var spec: CLIWorkSpec
  var targets: [String: CLIWorkTarget]
  @MainActor static func make(
    _ items: [TranscriptItem], group: String?, palette: CLIPalette, expansions: CLIWorkExpansions
  ) -> Self? {
    if let group, expansions.isCollapsed(group) {
      return Self(
        spec: CLIWorkSpec(
          cells: [CLIWorkCell(id: group, line: CLIWorkGroup.summary(of: items), marker: nil)]),
        targets: [:])
    }
    var work = Self(spec: CLIWorkSpec(cells: []), targets: [:])
    for item in items {
      switch item {
      case .message, .toolFragment: return nil
      case .activity(let row):
        guard work.addActivity(row, palette: palette, expansions: expansions) else { return nil }
      case .tools(_, let entries):
        guard work.addTools(entries, palette: palette, expansions: expansions) else { return nil }
      }
    }
    return work.spec.cells.isEmpty ? nil : work
  }
  @MainActor private mutating func addActivity(
    _ row: Row, palette: CLIPalette, expansions: Expansions
  ) -> Bool {
    guard let act = row.activity, !row.isStreaming, row.attachments.isEmpty,
      let line = CLIActivityLine.markerLine(act, isStreaming: false, palette: palette)
    else { return false }
    var cell = CLIWorkCell(
      id: row.id, line: line, marker: act.isFailure ? palette.failure : nil, gap: .small)
    if expansions.isOpen(row.id), let text = Self.detailText(of: act) {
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
  static func detailText(of act: Activity) -> String? {
    switch act.kind {
    case .reasoning: ReasoningText.text(act)
    case .systemNotice: TranscriptMarker.noticeBody(act)
    default: nil
    }
  }
  @MainActor private mutating func addTools(
    _ entries: [ToolEntry], palette: CLIPalette, expansions: Expansions
  ) -> Bool {
    let hasAtts = entries.contains {
      !($0.call?.attachments.isEmpty ?? true) || !($0.result?.attachments.isEmpty ?? true)
    }
    guard !entries.contains(where: \.isRunning), !entries.contains(where: CLIAgentTool.isAgent),
      !hasAtts
    else { return false }
    for cell in CLIToolCell.cells(for: entries) {
      switch cell {
      case .explored(let steps): addExplored(steps, palette: palette, expansions: expansions)
      case .call(let step): addCall(step, palette: palette, expansions: expansions)
      }
    }
    return true
  }
  @MainActor private mutating func addExplored(
    _ steps: [CLIToolStep], palette: CLIPalette, expansions: Expansions
  ) {
    var hdr = CLILineText()
    hdr.append("Explored", bold: true)
    var cell = CLIWorkCell(id: "explored:\(steps.first?.id ?? "")", line: hdr, marker: nil)
    for (idx, line) in CLIExploredLine.lines(for: steps).enumerated() {
      let trees =
        expansions.isOpen(line.id)
        ? line.outputTrees(
          palette: palette, isOpen: expansions.isOpen, action: { "\(line.id)/\($0)" }) : []
      cell.details.append(.branch(line.text(palette), isFirst: idx == 0, id: line.id, trees: trees))
      targets[line.id] = .steps(line.steps)
    }
    spec.cells.append(cell)
  }
  @MainActor private mutating func addCall(
    _ step: CLIToolStep, palette: CLIPalette, expansions: Expansions
  ) {
    let files = step.files
    var cell = CLIWorkCell(
      id: step.id, line: step.line(files, palette: palette), marker: step.marker(palette),
      glyph: step.glyph)
    cell.details = step.workDetails(
      files: files, palette: palette, isOpen: expansions.isOpen(step.id), includeEmptyOutput: true)
    spec.cells.append(cell)
    targets[step.id] = .steps([step])
  }
}
