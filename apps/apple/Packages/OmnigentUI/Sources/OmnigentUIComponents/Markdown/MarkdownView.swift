import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Renders markdown text: paragraphs, headings, lists and task lists, block quotes, GFM tables,
/// syntax-highlighted fenced code with a copy button, rules, math, and workspace and `data:`
/// images. Text is selectable; links open only for `http(s)`, `mailto` and, with
/// ``WorkspaceFileLinks`` in the environment, workspace files that exist.
@MainActor public struct MarkdownView {
  private let text: String
  private let isStreaming: Bool
  private let linkedText: LinkedChatText?
  private var findQuery: String?
  var sharesCodeWrapPreference = false

  /// Creates the view.
  /// - Parameters:
  ///   - text: Markdown source.
  ///   - isStreaming: The text is still growing: each update parses only its open block.
  ///   - query: The workspace editor’s current Find query.
  public init(_ text: String, isStreaming: Bool = false, highlighting query: String? = nil) {
    self.init(text, isStreaming: isStreaming, linkedText: nil)
    self.findQuery = query
  }

  init(_ text: String, isStreaming: Bool, linkedText: LinkedChatText?) {
    self.linkedText = linkedText
    self.text = text
    self.isStreaming = isStreaming
  }

  /// Creates a selectable document that can be updated in place as the answer streams.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = NativeMarkdownContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates the retained document with the newest text, appearance and link destinations.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? NativeMarkdownContent else { return }
    let markdown = linkedText?.markdown ?? text
    switch findQuery == nil ? context.markdownOutputRendering : .rich {
    case .plain:
      let spans = linkedText?.spans ?? []
      view.showCLI(spans.isEmpty ? .plain(text) : .linkedPlain(text, spans), in: context)
    case .styled:
      if isStreaming {
        let blocks = view.memo.blocks(for: markdown, isStreaming: true)
        view.showCLI(.blocks(CLIStyledMarkdown.withCursor(blocks)), in: context)
      } else {
        view.showCLI(.styled(markdown), in: context)
      }
    case .rich:
      let blocks = view.memo.blocks(for: markdown, isStreaming: isStreaming)
      let marked = findQuery.map { query in blocks.map { $0.highlighting(query) } } ?? blocks
      view.show(
        blocks: marked, source: findQuery == nil ? markdown : nil, previous: nil,
        isStreaming: isStreaming, sharesCodeWrapPreference: sharesCodeWrapPreference, in: context)
    }
  }
}

extension NativeViewContext {
  var markdownFillsWidth: Bool {
    get { self[MarkdownFillsWidthOption.self] }
    set { self[MarkdownFillsWidthOption.self] = newValue }
  }

  private enum MarkdownFillsWidthOption: NativeContextKey {
    static let defaultValue: Bool = true
  }
  /// The block below is the one a stream is still writing.
  var markdownBlockIsOpen: Bool {
    get { self[MarkdownBlockIsOpenOption.self] }
    set { self[MarkdownBlockIsOpenOption.self] = newValue }
  }

  private enum MarkdownBlockIsOpenOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

struct MarkdownBlocksView {
  let blocks: [MarkdownBlock]
  /// The preceding block when rendering a group from a longer document.
  var precedingBlock: MarkdownBlock?
  /// The last block is still being streamed.
  var lastIsOpen = false
  func makeView(in context: NativeViewContext) -> NativeView {
    let view = NativeMarkdownContent(frame: .zero)
    view.show(
      blocks: blocks, source: nil, previous: precedingBlock,
      isStreaming: lastIsOpen || context.markdownBlockIsOpen, in: context)
    return view
  }
}

struct MarkdownBlockView {
  let block: MarkdownBlock

  func makeView(in context: NativeViewContext, reusing previous: NativeView? = nil) -> NativeView {
    switch block {
    case .code(let language, let code):
      if CodeHighlighting.fenceName(language) == "mermaid" {
        return MermaidBlockView(source: code).makeView(in: context)
      }
      let configuration = CodeBlockView(code: code, language: language)
      if let panel = previous as? MarkdownCodePanel {
        configuration.update(panel, in: context)
        return panel
      }
      return configuration.makeView(in: context)
    case .quote(let blocks):
      return MarkdownGutterLayout(
        gutter: .fullHeightRule, spacing: 10,
        marker: ThemeBackdrop(.card(tint: .border), in: context, radius: 1),
        content: MarkdownBlocksView(blocks: blocks).makeView(in: context))
    case .list(let ordered, let start, let items):
      return list(ordered: ordered, start: start, items: items, in: context)
    case .table(let table):
      return MarkdownTableBlock(table: table).makeView(in: context, reusing: previous)
    case .image(let source, let alt):
      return MarkdownImageView(source: source, alt: alt).makeView(in: context, reusing: previous)
    case .math(let tex):
      return MathBlockView(tex: tex).makeView(in: context)
    case .videos(let videos):
      return MarkdownVideoRow(videos: videos).makeView(in: context)
    case .paragraph, .heading, .rule, .html:
      return MarkdownBlocksView(blocks: [block]).makeView(in: context)
    }
  }
  private func list(
    ordered: Bool, start: Int, items: [MarkdownListItem], in context: NativeViewContext
  ) -> NativeView {
    let list = NativeStack(spacing: 4)
    for (index, item) in items.enumerated() {
      let task = item.task != .none
      let mark = task ? (item.task == .checked ? "☑" : "☐") : ordered ? "\(start + index)." : "•"
      let font = NativeFont.monospacedDigitSystemFont(
        ofSize: context.typeRamp.body, weight: .regular)
      let marker = contentLabel(mark, font: font, color: .secondaryText, lines: 1)
      if task {
        let description = item.task == .checked ? "Done" : "Not done"
        #if os(macOS)
          marker.setAccessibilityLabel(description)
        #else
          marker.accessibilityLabel = description
        #endif
      }
      var itemContext = context
      itemContext.markdownBlockIsOpen = context.markdownBlockIsOpen && index == items.count - 1
      list.append(
        MarkdownGutterLayout(
          gutter: .baselineMarker, spacing: 6, marker: marker,
          content: MarkdownBlocksView(blocks: item.blocks).makeView(in: itemContext),
          baseline: (context.typeRamp.bodyLineHeight - font.ascender + font.descender) / 2
            + font.ascender))
    }
    return list
  }
}

let codeBlockWordWrapKey = "omnigent:code-block-word-wrap"

struct CodeBlockView {
  let code: String
  let language: String?
  var maxLines: Int?

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = MarkdownCodePanel(frame: .zero)
    update(panel, in: context)
    return panel
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? MarkdownCodePanel)?.show(self, context)
  }
}

private final class MarkdownCodePanel: NativeLayoutView {
  #if os(macOS)
    private typealias Panel = MacCodeBlock
  #else
    private typealias Panel = MobileBoundedCodeBlock
  #endif
  private var control: BoundControl<Panel>?
  private var defaults = UserDefaults.standard
  private var observer: NativeDefaultsObservation?
  private var applyWrap: (() -> Void)?
  private var wraps: Bool {
    get { defaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true }
    set { defaults.set(newValue, forKey: codeBlockWordWrapKey) }
  }

  func show(_ block: CodeBlockView, _ context: NativeViewContext) {
    if defaults !== context.settingsDefaults {
      observer = nil
      defaults = context.settingsDefaults
    }
    var current = wraps
    render(block, in: context)
    applyWrap = { [weak self] in
      guard let self, current != self.wraps else { return }
      current = self.wraps
      self.render(block, in: context)
    }
    guard observer == nil else { return }
    observer = NativeDefaultsObservation(defaults) { [weak self] in
      self?.applyWrap?()
    }
  }

  private func render(_ block: CodeBlockView, in context: NativeViewContext) {
    let binding = NativeValue(
      get: { [weak self] in self?.wraps ?? true }, set: { [weak self] in self?.wraps = $0 })
    #if os(macOS)
      let cap = block.maxLines
    #else
      let cap = block.maxLines ?? Int.max
    #endif
    let panel = Panel(
      code: block.code, language: block.language, maxLines: cap, wraps: binding,
      isOpen: context.markdownBlockIsOpen, codeFont: MessageCodeFont())
    if let control {
      control.apply(panel, in: context)
    } else {
      let content = panel.makeView(in: context)
      control = content
      addSubview(content)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    control?.preferredSize(in: limit) ?? .zero
  }
}

/// Keeps the runs of a streaming document in place as its open block grows.
final class NativeMarkdownContent: NativeLayoutView {
  let memo = MarkdownRenderMemo()
  private let observation = NativeObservation()
  private var resolution: Task<Void, Never>?
  private var typesetting: Task<Void, Never>?
  private var ready: [RichBlockRequest: RenderedRichBlock] = [:]
  private var requests: [RichBlockRequest] = []
  private var check: LinkCheck?
  private var context = NativeViewContext()
  private var split = MessageTextSplit([], ramp: .init(body: TypeRamp.defaultBody))
  private var source: String?
  private var isStreaming = false
  private var pieces: [Piece] = []
  private var revision = 0

  private struct LinkCheck: Equatable {
    let links: ObjectIdentifier
    let scope: WorkspaceFileLinks.Scope
    let paths: [CitedPath]
  }

  private struct Piece {
    var gap: CGFloat
    var view: NativeView
    var block: MarkdownBlock?
    var open = false
    var revision = 0
  }

  isolated deinit {
    typesetting?.cancel()
    resolution?.cancel()
  }

  func showCLI(_ spec: CLITextSpec, in context: NativeViewContext) {
    observation.cancel()
    checkLinks(nil, paths: [])
    typeset([])
    self.context = context
    let cli = pieces.first?.view as? NativeCLIText ?? NativeCLIText(frame: .zero)
    cli.show(spec, in: context)
    install([Piece(gap: 0, view: cli)])
  }

  func show(
    blocks: [MarkdownBlock], source: String?, previous: MarkdownBlock?,
    isStreaming: Bool, sharesCodeWrapPreference: Bool = false, in context: NativeViewContext
  ) {
    self.source = source
    self.context = context
    self.isStreaming = isStreaming
    revision &+= 1
    let ramp = context.typeRamp
    #if os(macOS)
      // Keep regular messages selectable across code fences. Disclosure panels share wrap settings.
      let separatesControls = sharesCodeWrapPreference
    #else
      let separatesControls = true
    #endif
    if let source, !isStreaming {
      split = MessageTextSplits.shared.split(
        source, ramp: ramp, separatesControls: separatesControls)
    } else {
      split = MessageTextSplit(blocks, ramp: ramp, separatesControls: separatesControls)
    }
    if let previous, let first = blocks.first, let piece = split.pieces.first {
      split.pieces[0] = MessageTextPiece(
        id: piece.id, gapAbove: ramp.spacing(above: first, after: previous),
        content: piece.content, inlineMath: piece.inlineMath)
    }
    if let links = context.workspaceFileLinks {
      self.context.openURL = links.openURLAction(fallback: context.openURL)
    }
    let last = split.pieces.last { piece in
      if case .block(.videos) = piece.content { return false }
      return true
    }?.id
    var math = [RichBlockRequest]()
    for index in split.pieces.indices {
      if isStreaming, index == last, case .text(let blocks) = split.pieces[index].content {
        split.pieces[index].inlineMath = MarkdownBlock.inlineMath(in: blocks.dropLast())
      }
      for tex in split.pieces[index].inlineMath {
        let request = RichBlockRequest(kind: .math(display: false, size: ramp.body), source: tex)
        if !math.contains(request) { math.append(request) }
      }
    }
    typeset(math)
    observation.observe { [weak self] in self?.render(last: last) }
  }

  private func render(last: Int?) {
    let links = isStreaming ? nil : context.workspaceFileLinks
    checkLinks(links, paths: split.cited)
    let linked = links.map { links in split.cited.map { links.link(for: $0) } } ?? []
    let code = MessageCodeFont()
    var rendered: [Piece] = []
    for piece in split.pieces {
      let previous = pieces.indices.contains(piece.id) ? pieces[piece.id] : nil
      let open = isStreaming && piece.id == last
      switch piece.content {
      case .text(let blocks):
        let run = MessageTextBlocksView(
          source: source.map {
            MessageTextSource(
              text: $0, piece: piece.id,
              separatesControls: split.separatesControls && split.pieces.count > 1)
          },
          blocks: blocks, linked: linked, math: readyMath(piece.inlineMath), code: code,
          fillsWidth: context.markdownFillsWidth, isStreaming: isStreaming,
          lastBlockIsOpen: open)
        let view: BoundControl<MessageTextBlocksView>
        if let retained = previous?.view as? BoundControl<MessageTextBlocksView> {
          retained.apply(run, in: context)
          view = retained
        } else {
          view = run.makeView(in: context)
        }
        #if os(macOS)
          view.control.content?.wrappingChanged = { [weak self] in self?.invalidateMeasurement() }
        #endif
        rendered.append(Piece(gap: piece.gapAbove, view: view))
      case .block(let block):
        if let previous, previous.block == block, previous.open == open,
          previous.revision == revision, !(previous.view is TableCardView)
        {
          rendered.append(previous)
        } else {
          let view = MarkdownBlockView(block: block)
            .makeView(in: context.setting(\.markdownBlockIsOpen, open), reusing: previous?.view)
          rendered.append(
            Piece(
              gap: piece.gapAbove, view: view, block: block, open: open, revision: revision))
        }
      }
    }
    install(rendered)
  }

  private func install(_ rendered: [Piece]) {
    for (index, piece) in pieces.enumerated()
    where !rendered.indices.contains(index) || rendered[index].view !== piece.view {
      piece.view.removeFromSuperview()
    }
    for (index, piece) in rendered.enumerated()
    where !pieces.indices.contains(index) || pieces[index].view !== piece.view {
      #if os(macOS)
        if let image = piece.view as? BoundControl<MacPullRequestImage> {
          image.control.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
        }
      #endif
      addSubview(piece.view)
    }
    pieces = rendered
    invalidateMeasurement()
  }

  private func checkLinks(_ links: WorkspaceFileLinks?, paths: [CitedPath]) {
    let next = links.map { LinkCheck(links: ObjectIdentifier($0), scope: $0.scope, paths: paths) }
    guard check != next else { return }
    check = next
    resolution?.cancel()
    guard let links, !paths.isEmpty else { return }
    resolution = Task { await links.check(paths) }
  }

  private func readyMath(_ spans: [String]) -> [String: RenderedRichBlock] {
    var images: [String: RenderedRichBlock] = [:]
    for tex in spans {
      let request = RichBlockRequest(
        kind: .math(display: false, size: context.typeRamp.body), source: tex)
      images[tex] = ready[request] ?? RichBlockRenderer.shared.cached(request)
    }
    return images
  }

  private func typeset(_ math: [RichBlockRequest]) {
    guard math != requests else { return }
    requests = math
    typesetting?.cancel()
    ready = ready.filter { math.contains($0.key) }
    let missing = math.filter { ready[$0] == nil && RichBlockRenderer.shared.cached($0) == nil }
    guard !missing.isEmpty else { return }
    typesetting = Task { [weak self] in
      var completed: [RichBlockRequest: RenderedRichBlock] = [:]
      for request in missing {
        guard !Task.isCancelled else { return }
        // Invalid TeX retains the Unicode text in the document.
        completed[request] = try? await RichBlockRenderer.shared.render(request)
      }
      guard let self, !Task.isCancelled, !completed.isEmpty else { return }
      ready.merge(completed) { _, new in new }
      let last = split.pieces.last { piece in
        if case .block(.videos) = piece.content { return false }
        return true
      }?.id
      observation.observe { [weak self] in self?.render(last: last) }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, place: false)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(width: rect.width, place: true)
  }

  private func measure(width: CGFloat?, place: Bool) -> CGSize {
    var size = CGSize.zero
    let fillsWidth = context.markdownFillsWidth
    for piece in pieces {
      let content = piece.view.contentSizeThatFits(width: width)
      size.height += piece.gap
      if place {
        let length = fillsWidth ? width ?? content.width : content.width
        let origin = isLayoutRightToLeft ? (width ?? length) - length : 0
        piece.view.place(
          in: CGRect(x: origin, y: size.height, width: length, height: content.height))
      }
      size.width = max(size.width, content.width)
      size.height += content.height
    }
    if fillsWidth, let width { size.width = width }
    return size
  }
}

/// One width proposal per nesting level, even for a list of block quotes with wide tables.
final class MarkdownGutterLayout: NativeLayoutView {
  enum Gutter { case baselineMarker, fullHeightRule }
  let gutter: Gutter
  let spacing: CGFloat
  let marker: NativeView
  let body: NativeView
  private let baseline: CGFloat?

  init(
    gutter: Gutter, spacing: CGFloat, marker: NativeView, content: NativeView,
    baseline: CGFloat? = nil
  ) {
    self.gutter = gutter
    self.spacing = spacing
    self.marker = marker
    self.body = content
    self.baseline = baseline
    super.init(frame: .zero)
    addSubview(marker)
    addSubview(body)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    layoutContent(limit.width, placing: false)
  }

  override func arrange(in rect: CGRect) {
    _ = layoutContent(rect.width, placing: true)
  }

  private func layoutContent(_ width: CGFloat?, placing: Bool) -> CGSize {
    let rule = gutter == .fullHeightRule
    let mark = rule ? CGSize(width: 3, height: 0) : marker.contentSizeThatFits()
    let leading = mark.width + spacing
    let proposal = width.map { max(0, $0 - leading) }
    let content = body.contentSizeThatFits(width: proposal)
    #if os(macOS)
      let start = marker.firstBaselineOffsetFromTop
    #else
      let start = (marker as? UILabel)?.font.ascender ?? 0
    #endif
    let offset = rule ? 0 : (baseline ?? start) - start
    let height = max(max(0, offset) + mark.height, max(0, -offset) + content.height)
    if placing, let width, let proposal {
      marker.place(
        in: CGRect(
          x: isLayoutRightToLeft ? width - mark.width : 0,
          y: max(0, offset), width: mark.width, height: rule ? height : mark.height))
      body.place(
        in: CGRect(
          x: isLayoutRightToLeft ? 0 : leading, y: max(0, -offset),
          width: proposal, height: content.height))
    }
    return CGSize(width: leading + content.width, height: height)
  }
}

/// A user's reply to Codex async questions (``Row/questionReplies``) as the text its prompt is
/// drawn from. Each answer reads under its question, `↪ Re: <question>`, as the web shows it;
/// the question is a small quoted line in the secondary color.
///
/// The text caches and prewarms key a message by one string and parse it again whenever they
/// need its blocks, so a reply's text is a prefix no message starts with followed by its
/// replies as JSON, and ``MarkdownParser`` reads it back into ``blocks(_:)``.
nonisolated enum QuestionReplyMarkdown {
  /// What starts a reply's text.
  static let prefix = "\u{0}omnigent-question-reply\u{0}"
  /// What the web puts before each question.
  static let quotePrefix = "\u{21AA} Re: "

  /// The text a reply's prompt is drawn from; `nil` for no replies.
  static func text(_ replies: [QuestionReply]) -> String? {
    guard !replies.isEmpty else { return nil }
    let pairs = replies.map { [$0.question, $0.answer] }
    let data: Data
    do {
      data = try JSONEncoder().encode(pairs)
    } catch {
      // Strings always encode; without the JSON the prompt draws as its plain text.
      return nil
    }
    return String(bytes: data, encoding: .utf8).map { prefix + $0 }
  }

  /// The replies `text` holds; none unless it is a reply's text.
  static func replies(in text: String) -> [QuestionReply] {
    guard text.hasPrefix(prefix) else { return [] }
    let json = Data(text.dropFirst(prefix.count).utf8)
    let pairs: [[String?]]
    do {
      pairs = try JSONDecoder().decode([[String?]].self, from: json)
    } catch {
      // Only ``text(_:)`` writes the prefix; anything else after it is ordinary text.
      return []
    }
    var replies: [QuestionReply] = []
    for pair in pairs {
      guard pair.count == 2, let answer = pair[1] else { return [] }
      replies.append(QuestionReply(question: pair[0], answer: answer))
    }
    return replies
  }

  /// The blocks of `replies`: each question as a quoted line, then its answer's markdown.
  static func blocks(_ replies: [QuestionReply]) -> [MarkdownBlock] {
    replies.flatMap { reply -> [MarkdownBlock] in
      let answer = MarkdownParser.parse(reply.answer)
      guard let question = reply.question else { return answer }
      return [.paragraph(quote(question))] + answer
    }
  }

  /// `↪ Re: <question>`, marked as a reply's quoted question.
  static func quote(_ question: String) -> AttributedString {
    var quote = AttributedString(quotePrefix + question)
    quote[QuestionReplyQuoteAttribute.self] = true
    return quote
  }
}

/// Marks a paragraph as a reply's quoted question, which draws small and secondary.
nonisolated enum QuestionReplyQuoteAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.questionReplyQuote"
}

nonisolated extension AttributedString {
  /// Whether it is a reply's quoted question (``QuestionReplyMarkdown/quote(_:)``).
  var isQuestionReplyQuote: Bool {
    runs.first?[QuestionReplyQuoteAttribute.self] == true
  }
}

nonisolated extension TypeRamp {
  /// A reply's quoted question, as a multiple of the body.
  static let questionQuoteScale: CGFloat = 0.85
  /// The gap between a reply's quoted question and its answer.
  static let questionQuoteBelow: CGFloat = 4

  /// A reply's quoted question's size.
  var questionQuote: CGFloat { (body * Self.questionQuoteScale).rounded() }

  /// A reply's quoted question's line height.
  var questionQuoteLineHeight: CGFloat { Self.snapped(questionQuote * 1.25) }
}
