import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Renders markdown with code highlighting, tables, math, and safe links.
@MainActor public struct MarkdownView {
  private let text: String
  private let isStreaming: Bool
  private let linkedText: LinkedChatText?
  private var findQuery: String?
  var sharesCodeWrapPreference = false

  /// Creates a markdown view for `text` with optional streaming and Find highlighting.
  public init(_ text: String, isStreaming: Bool = false, highlighting query: String? = nil) {
    self.init(text, isStreaming: isStreaming, linkedText: nil)
    findQuery = query
  }

  init(_ text: String, isStreaming: Bool, linkedText: LinkedChatText?) {
    (self.linkedText, self.text, self.isStreaming) = (linkedText, text, isStreaming)
  }

  /// Creates a selectable document view that can be updated in place while streaming.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = NativeMarkdownContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates an existing markdown view with the latest text, appearance, and links.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? NativeMarkdownContent else { return }
    let markdown = linkedText?.markdown ?? text
    switch findQuery == nil ? context.markdownOutputRendering : .rich {
    case .plain:
      let spans = linkedText?.spans ?? []
      view.showCLI(spans.isEmpty ? .plain(text) : .linkedPlain(text, spans), in: context)
    case .styled:
      view.showCLI(
        isStreaming
          ? .blocks(CLIStyledMarkdown.withCursor(view.memo.blocks(for: markdown, isStreaming: true)))
          : .styled(markdown), in: context)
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
  private enum MarkdownFillsWidthOption: NativeContextKey { static let defaultValue = true }

  var markdownBlockIsOpen: Bool {
    get { self[MarkdownBlockIsOpenOption.self] }
    set { self[MarkdownBlockIsOpenOption.self] = newValue }
  }
  private enum MarkdownBlockIsOpenOption: NativeContextKey { static let defaultValue = false }
}

struct MarkdownBlocksView {
  let blocks: [MarkdownBlock]
  var precedingBlock: MarkdownBlock?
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
      let list = NativeStack(spacing: 4)
      let font = NativeFont.monospacedDigitSystemFont(
        ofSize: context.typeRamp.body, weight: .regular)
      let baseline =
        (context.typeRamp.bodyLineHeight - font.ascender + font.descender) / 2 + font.ascender
      for (index, item) in items.enumerated() {
        let task = item.task != .none
        let mark = task ? (item.task == .checked ? "☑" : "☐") : ordered ? "\(start + index)." : "•"
        let marker = contentLabel(mark, font: font, color: .secondaryText, lines: 1)
        if task { marker.configureAccessibility(label: item.task == .checked ? "Done" : "Not done") }
        let itemContext = context.setting(
          \.markdownBlockIsOpen, context.markdownBlockIsOpen && index == items.count - 1)
        list.append(
          MarkdownGutterLayout(
            gutter: .baselineMarker, spacing: 6, marker: marker,
            content: MarkdownBlocksView(blocks: item.blocks).makeView(in: itemContext),
            baseline: baseline))
      }
      return list
    case .table(let table):
      return MarkdownTableBlock(table: table).makeView(in: context, reusing: previous)
    case .image(let source, let alt):
      return MarkdownImageView(source: source, alt: alt).makeView(in: context, reusing: previous)
    case .math(let tex): return MathBlockView(tex: tex).makeView(in: context)
    case .videos(let videos): return MarkdownVideoRow(videos: videos).makeView(in: context)
    case .paragraph, .heading, .rule, .html:
      return MarkdownBlocksView(blocks: [block]).makeView(in: context)
    }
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
  private var control: BoundControl<NativeCodeBlock>?
  private var defaults = UserDefaults.standard
  private var observer: NativeDefaultsObservation?
  private var applyWrap: (() -> Void)?
  private var wraps: Bool {
    get { defaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true }
    set { defaults.set(newValue, forKey: codeBlockWordWrapKey) }
  }

  func show(_ block: CodeBlockView, _ context: NativeViewContext) {
    if defaults !== context.settingsDefaults { (observer, defaults) = (nil, context.settingsDefaults) }
    var current = wraps
    render(block, in: context)
    applyWrap = { [weak self] in
      guard let self, current != wraps else { return }
      current = wraps
      render(block, in: context)
    }
    guard observer == nil else { return }
    observer = NativeDefaultsObservation(defaults) { [weak self] in self?.applyWrap?() }
  }

  private func render(_ block: CodeBlockView, in context: NativeViewContext) {
    let binding = NativeValue(
      get: { [weak self] in self?.wraps ?? true }, set: { [weak self] in self?.wraps = $0 })
    let panel = NativeCodeBlock(
      code: block.code, language: block.language, maxLines: block.maxLines, wraps: binding,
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

  private var lastSourcePieceID: Int? {
    split.pieces.last { if case .block(.videos) = $0.content { false } else { true } }?.id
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
    (self.source, self.context, self.isStreaming) = (source, context, isStreaming)
    revision &+= 1
    let ramp = context.typeRamp
    #if os(macOS)
      let separatesControls = sharesCodeWrapPreference
    #else
      let separatesControls = true
    #endif
    split =
      source.flatMap {
        isStreaming
          ? nil : MessageTextSplits.shared.split($0, ramp: ramp, separatesControls: separatesControls)
      }
      ?? MessageTextSplit(blocks, ramp: ramp, separatesControls: separatesControls)
    if let previous, let first = blocks.first, let piece = split.pieces.first {
      split.pieces[0] = MessageTextPiece(
        id: piece.id, gapAbove: ramp.spacing(above: first, after: previous),
        content: piece.content, inlineMath: piece.inlineMath)
    }
    if let links = context.workspaceFileLinks {
      self.context.openURL = links.openURLAction(fallback: context.openURL)
    }
    let last = lastSourcePieceID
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
          }, blocks: blocks, linked: linked, math: readyMath(piece.inlineMath), code: code,
          fillsWidth: context.markdownFillsWidth, isStreaming: isStreaming, lastBlockIsOpen: open)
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
            Piece(gap: piece.gapAbove, view: view, block: block, open: open, revision: revision))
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
        completed[request] = try? await RichBlockRenderer.shared.render(request)
      }
      guard let self, !Task.isCancelled, !completed.isEmpty else { return }
      ready.merge(completed) { _, new in new }
      let last = lastSourcePieceID
      observation.observe { [weak self] in self?.render(last: last) }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, place: false)
  }
  override func arrange(in rect: CGRect) { _ = measure(width: rect.width, place: true) }

  private func measure(width: CGFloat?, place: Bool) -> CGSize {
    var size = CGSize.zero
    let fillsWidth = context.markdownFillsWidth
    for piece in pieces {
      let content = piece.view.contentSizeThatFits(width: width)
      size.height += piece.gap
      if place {
        let length = fillsWidth ? width ?? content.width : content.width
        piece.view.place(
          x: isLayoutRightToLeft ? (width ?? length) - length : 0, y: size.height, width: length,
          height: content.height)
      }
      size.width = max(size.width, content.width)
      size.height += content.height
    }
    if fillsWidth, let width { size.width = width }
    return size
  }
}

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
    (self.gutter, self.spacing, self.marker, body, self.baseline) = (
      gutter, spacing, marker, content, baseline
    )
    super.init(frame: .zero)
    addSubview(marker)
    addSubview(body)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    layoutContent(limit.width, placing: false)
  }
  override func arrange(in rect: CGRect) { _ = layoutContent(rect.width, placing: true) }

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
        x: isLayoutRightToLeft ? width - mark.width : 0, y: max(0, offset), width: mark.width,
        height: rule ? height : mark.height)
      body.place(
        x: isLayoutRightToLeft ? 0 : leading, y: max(0, -offset), width: proposal,
        height: content.height)
    }
    return CGSize(width: leading + content.width, height: height)
  }
}

nonisolated enum QuestionReplyMarkdown {
  static let prefix = "\u{0}omnigent-question-reply\u{0}"
  static let quotePrefix = "\u{21AA} Re: "

  static func text(_ replies: [QuestionReply]) -> String? {
    guard !replies.isEmpty,
      let data = try? JSONEncoder().encode(replies.map { [$0.question, $0.answer] })
    else { return nil }
    return String(bytes: data, encoding: .utf8).map { prefix + $0 }
  }

  static func replies(in text: String) -> [QuestionReply] {
    guard text.hasPrefix(prefix),
      let pairs = try? JSONDecoder().decode(
        [[String?]].self, from: Data(text.dropFirst(prefix.count).utf8))
    else { return [] }
    var replies: [QuestionReply] = []
    for pair in pairs {
      guard pair.count == 2, let answer = pair[1] else { return [] }
      replies.append(QuestionReply(question: pair[0], answer: answer))
    }
    return replies
  }

  static func blocks(_ replies: [QuestionReply]) -> [MarkdownBlock] {
    replies.flatMap { reply -> [MarkdownBlock] in
      let answer = MarkdownParser.parse(reply.answer)
      return reply.question.map { [.paragraph(quote($0))] + answer } ?? answer
    }
  }

  static func quote(_ question: String) -> AttributedString {
    var quote = AttributedString(quotePrefix + question)
    quote[QuestionReplyQuoteAttribute.self] = true
    return quote
  }
}

nonisolated enum QuestionReplyQuoteAttribute: AttributedStringKey {
  typealias Value = Bool
  static let name = "omnigent.questionReplyQuote"
}

nonisolated extension AttributedString {
  var isQuestionReplyQuote: Bool { runs.first?[QuestionReplyQuoteAttribute.self] == true }
}

nonisolated extension TypeRamp {
  static let questionQuoteScale: CGFloat = 0.85
  static let questionQuoteBelow: CGFloat = 4
  var questionQuote: CGFloat { (body * Self.questionQuoteScale).rounded() }
  var questionQuoteLineHeight: CGFloat { Self.snapped(questionQuote * 1.25) }
}

struct MessageMarkdown {
  let text: String
  var isStreaming = false
  var fillsWidth = true
  var linkedText: LinkedChatText?

  func makeView(in context: NativeViewContext) -> NativeView {
    MarkdownView(text, isStreaming: isStreaming, linkedText: linkedText)
      .makeView(in: context.setting(\.markdownFillsWidth, fillsWidth))
  }
}

struct MessageTextBlocksView: NativeControlConfiguration {
  typealias Control = NativeMessageRun
  typealias Coordinator = Void

  let source: MessageTextSource?
  let blocks: [MarkdownBlock]
  let linked: [URL?]
  var math: [String: RenderedRichBlock] = [:]
  let code: MessageCodeFont
  let fillsWidth: Bool
  var isStreaming = false
  var lastBlockIsOpen = false

  func makeControl(context: Context) -> Control { Control(frame: .zero) }

  func refresh(_ view: Control, context: Context) {
    let environment = context.environment
    let style = MessageTextStyle(environment: environment, code: code)
    let document: MessageTextDocument
    if let source, !isStreaming {
      document = Self.document(
        source: source, blocks: blocks, linked: linked, math: math, style: style,
        links: environment.workspaceFileLinks)
    } else {
      var builder = MessageTextBuilder(palette: MessageTextPalette(style))
      (builder.typesetMath, builder.lastBlockIsOpen) = (math, lastBlockIsOpen)
      let shown =
        !isStreaming
        ? environment.workspaceFileLinks.map { links in blocks.map { $0.linking(with: links) } }
          ?? blocks : blocks
      document = builder.document(shown)
    }
    view.show(
      document, fillsWidth: fillsWidth, isStreaming: isStreaming,
      copyFileCitation: environment.copyFileCitation, openURL: environment.openURL)
  }

  func measure(_ limit: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.fittingSize(for: limit.width)
  }

  static func releaseControl(_ view: Control, coordinator: Void) { view.releaseContent() }

  static func document(
    source: MessageTextSource, blocks: [MarkdownBlock], linked: [URL?],
    math: [String: RenderedRichBlock] = [:], style: MessageTextStyle, links: WorkspaceFileLinks?
  ) -> MessageTextDocument {
    let key = MessageTextDocumentKey(
      text: source.text, piece: source.piece, style: style, linked: linked,
      math: math.keys.sorted(), separatesControls: source.separatesControls)
    return MessageTextDocuments.shared.document(for: key) {
      let shown = links.map { links in blocks.map { $0.linking(with: links) } } ?? blocks
      var builder = MessageTextBuilder(palette: MessageTextPalette(style))
      builder.typesetMath = math
      return builder.document(linked.isEmpty ? blocks : shown)
    }
  }
}

#if os(macOS)
  typealias NativeMessageRun = MessageTextHostView

  final class MessageTextViews {
    static let shared = MessageTextViews(limit: 96)
    private let limit: Int
    private var idle: [UInt64: MessageTextContentView] = [:]
    private var order: [UInt64] = []
    private(set) var made = 0
    private var style: MessageTextStyle?
    var idleCount: Int { idle.count }
    init(limit: Int) { self.limit = limit }

    func checkOut(_ document: MessageTextDocument) -> MessageTextContentView {
      dropOtherLooks(than: document.palette.style)
      if let view = idle.removeValue(forKey: document.serial) {
        order.removeAll { $0 == document.serial }
        return view
      }
      made += 1
      return MessageTextContentView(document: document)
    }

    private func dropOtherLooks(than style: MessageTextStyle) {
      defer { self.style = style }
      guard let last = self.style, !last.hasSameLook(as: style) else { return }
      for serial in order where idle[serial]?.document.palette.style.hasSameLook(as: style) == false
      { idle[serial] = nil }
      order.removeAll { idle[$0] == nil }
    }

    func checkIn(_ view: MessageTextContentView) {
      let serial = view.document.serial
      guard idle[serial] == nil else { return }
      idle[serial] = view
      order.append(serial)
      while order.count > limit { idle[order.removeFirst()] = nil }
    }
  }

  final class MessageTextHostView: NSView {
    private(set) var content: MessageTextContentView?
    private var fillsWidth = true
    override var isFlipped: Bool { true }

    func show(
      _ document: MessageTextDocument, fillsWidth: Bool, isStreaming: Bool = false,
      copyFileCitation: (@MainActor (String) -> Void)? = nil,
      openURL: @escaping @MainActor (URL) -> Void
    ) {
      self.fillsWidth = fillsWidth
      if let content, content.isStreaming, content.document !== document {
        content.show(document, isStreaming: isStreaming)
      }
      if content?.document !== document {
        releaseContent()
        let adopted =
          isStreaming
          ? MessageTextContentView(document: document, isStreaming: true)
          : MessageTextViews.shared.checkOut(document)
        adopted.frame = bounds
        addSubview(adopted)
        content = adopted
      }
      content?.openURL = openURL
      content?.copyFileCitation = copyFileCitation
    }

    func fittingSize(for width: CGFloat?) -> CGSize? {
      guard let content else { return nil }
      if fillsWidth, let width, width.isFinite, width >= MessageTextContentView.minimumWidth {
        MessageTextPrewarm.shared.note(palette: content.document.palette, width: width)
      }
      return content.fittingSize(for: width, fillsWidth: fillsWidth)
    }

    func releaseContent() {
      guard let content else { return }
      content.wrappingChanged = nil
      content.removeFromSuperview()
      if !content.isStreaming { MessageTextViews.shared.checkIn(content) }
      self.content = nil
    }

    override func layout() {
      super.layout()
      if let content, content.frame != bounds { content.frame = bounds }
    }
  }
#else
  typealias NativeMessageRun = MobileMessageRun

  final class MobileMessageRun: UIView, UITextViewDelegate {
    private let text = MessageTextSelectionView(usingTextLayoutManager: true)
    private var document: MessageTextDocument?
    private var fillsWidth = true
    private var openLink: (@MainActor (URL) -> Void)?
    private var copyCitation: (@MainActor (String) -> Void)?
    private var measured: Measurement?
    private var decorations: MessageTextLayersView?
    private var fragmentFit = MessageTextFragmentFit()
    private var streaming = false

    private struct Measurement {
      let width: CGFloat
      let size: CGSize
      let shapes: [MessageTextShape]
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      (
        text.isEditable, text.isScrollEnabled, text.backgroundColor, text.textContainerInset,
        text.textContainer.lineFragmentPadding, text.textContainer.widthTracksTextView,
        text.textContainer.heightTracksTextView, text.contentInsetAdjustmentBehavior, text.delegate
      ) = (false, false, .clear, .zero, 0, false, false, .never, self)
      addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(
      _ document: MessageTextDocument, fillsWidth: Bool, isStreaming: Bool = false,
      copyFileCitation: (@MainActor (String) -> Void)?,
      openURL: @escaping @MainActor (URL) -> Void
    ) {
      openLink = openURL
      copyCitation = copyFileCitation
      self.fillsWidth = fillsWidth
      guard self.document !== document || streaming != isStreaming else { return }
      let (previous, storage, selection) = (self.document, text.textStorage, text.selectedRange)
      let prefix =
        streaming
        ? previous.map {
          MessageTextDocument.unchangedPrefix(of: $0, and: document, upTo: storage.length)
        } ?? 0 : 0
      (self.document, streaming) = (document, isStreaming)
      text.linkTextAttributes = [
        .foregroundColor: document.palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
      ]
      let tail = NSRange(location: prefix, length: document.text.length - prefix)
      storage.replaceCharacters(
        in: NSRange(location: prefix, length: storage.length - prefix),
        with: document.text.attributedSubstring(from: tail))
      if selection.length > 0, NSMaxRange(selection) <= prefix { text.selectedRange = selection }
      fragmentFit.keep(through: prefix)
      measured = nil
      setNeedsLayout()
    }

    func fittingSize(for width: CGFloat?) -> CGSize? {
      guard let document else { return nil }
      let width = max(1, width ?? Theme.transcriptWidth)
      guard let fit = measure(document, at: width) else { return nil }
      return CGSize(
        width: fillsWidth || document.hasWideBlocks ? width : min(fit.size.width, width),
        height: fit.size.height)
    }

    private func measure(_ document: MessageTextDocument, at width: CGFloat) -> Measurement? {
      if let measured, measured.width == width { return measured }
      guard let manager = text.textLayoutManager else { return nil }
      let size = CGSize(width: width, height: 10_000_000)
      if text.textContainer.size != size { text.textContainer.size = size }
      let fit = fragmentFit.measure(
        manager, width: width, closedThrough: streaming ? document.tailStart : 0)
      let height = max(fit.height, fit.collector.bottom) + document.topInset
      let result = Measurement(
        width: width, size: CGSize(width: ceil(fit.usedWidth), height: ceil(height)),
        shapes: fit.collector.shapes)
      measured = result
      return result
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let document, bounds.width > 0 else { return }
      var width = bounds.width
      if !fillsWidth, !document.hasWideBlocks, let measured, measured.size.width <= width + 0.5,
        measured.width > width
      { width = measured.width }
      guard let fit = measure(document, at: width) else { return }
      let frame = CGRect(
        x: 0, y: document.topInset, width: bounds.width,
        height: max(0, bounds.height - document.topInset))
      text.place(in: frame)
      if fit.shapes.isEmpty {
        decorations?.removeFromSuperview()
        decorations = nil
      } else {
        let layers = decorations ?? MessageTextLayersView()
        if decorations == nil {
          insertSubview(layers, belowSubview: text)
          decorations = layers
        }
        layers.place(in: frame)
        layers.show(fit.shapes, palette: document.palette)
      }
    }

    func releaseContent() {
      openLink = nil
      copyCitation = nil
      decorations?.removeFromSuperview()
      (text.attributedText, measured, document, decorations, fragmentFit, streaming) = (
        nil, nil, nil, nil, MessageTextFragmentFit(), false
      )
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let document, let copyCitation else { return nil }
      return FileCitationMenu.selection(
        range, in: document.fileCitations, copy: copyCitation, suggestions: suggestedActions)
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.openLink?(url) }
    }
  }
#endif
