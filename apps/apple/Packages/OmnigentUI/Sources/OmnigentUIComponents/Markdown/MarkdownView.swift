import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
extension NativeControlConfiguration {
  func applyOrMake(reusing prev: NativeView?, in ctx: TabCtx) -> BoundControl<Self> {
    if let reused = prev as? BoundControl<Self> {
      reused.apply(self, in: ctx)
      return reused
    }
    return makeView(in: ctx)
  }
}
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
    NativeMarkdownContent(frame: .zero).tabWith { update($0, in: context) }
  }
  /// Updates an existing markdown view with the latest text, appearance, and links.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? NativeMarkdownContent else { return }
    let source = linkedText?.markdown ?? text
    switch findQuery == nil ? context.markdownOutputRendering : .rich {
    case .plain:
      let spans = linkedText?.spans ?? []
      view.showCLI(spans.isEmpty ? .plain(text) : .linkedPlain(text, spans), in: context)
    case .styled:
      view.showCLI(
        isStreaming
          ? .blocks(CLIStyledMarkdown.withCursor(view.memo.blocks(for: source, isStreaming: true)))
          : .styled(source), in: context)
    case .rich:
      let blocks = view.memo.blocks(for: source, isStreaming: isStreaming)
      let marked = findQuery.map { qry in blocks.map { $0.highlighting(qry) } } ?? blocks
      view.show(
        blocks: marked, source: findQuery == nil ? source : nil, previous: nil,
        isStreaming: isStreaming, sharesCodeWrapPreference: sharesCodeWrapPreference, in: context)
    }
  }
}
extension NativeViewContext {
  var markdownFillsWidth: Bool {
    get { self[FillsWidthKey.self] }
    set { self[FillsWidthKey.self] = newValue }
  }
  var markdownBlockIsOpen: Bool {
    get { self[BlockIsOpenKey.self] }
    set { self[BlockIsOpenKey.self] = newValue }
  }
  private enum FillsWidthKey: NativeContextKey { static let defaultValue = true }
  private enum BlockIsOpenKey: NativeContextKey { static let defaultValue = false }
}
struct MarkdownBlocksView {
  let blocks: [MDBlock]
  var precedingBlock: MDBlock?
  var lastIsOpen = false
  func makeView(in ctx: TabCtx) -> NativeView {
    NativeMarkdownContent(frame: .zero).tabWith {
      $0.show(
        blocks: blocks, source: nil, previous: precedingBlock,
        isStreaming: lastIsOpen || ctx.markdownBlockIsOpen, in: ctx)
    }
  }
}
struct MarkdownBlockView {
  let block: MDBlock
  func makeView(in ctx: TabCtx, reusing prev: NativeView? = nil) -> NativeView {
    switch block {
    case .code(let lang, let code):
      if CodeHighlighting.fenceName(lang) == "mermaid" {
        return MermaidBlockView(source: code).makeView(in: ctx)
      }
      let cfg = CodeBlockView(code: code, language: lang)
      return (prev as? MarkdownCodePanel).map { $0.tabWith { cfg.update($0, in: ctx) } }
        ?? cfg.makeView(in: ctx)
    case .quote(let blocks):
      return MarkdownGutterLayout(
        gutter: .fullHeightRule, spacing: 10,
        marker: ThemeBackdrop(.card(tint: .border), in: ctx, radius: 1),
        content: MarkdownBlocksView(blocks: blocks).makeView(in: ctx))
    case .list(let ordered, let start, let items):
      let ramp = ctx.typeRamp
      let font = NativeFont.monospacedDigit(size: ramp.body, weight: .regular)
      let base = (ramp.bodyLineHeight - font.ascender + font.descender) / 2 + font.ascender
      return NativeStack(
        spacing: 4,
        views: items.enumerated().map { idx, item in
          let mark =
            item.task != .none
            ? (item.task == .checked ? "☑" : "☐") : ordered ? "\(start + idx)." : "•"
          let marker = contentLabel(mark, font: font, color: .secondaryText, lines: 1)
          if item.task != .none { marker.a11y(label: item.task == .checked ? "Done" : "Not done") }
          let body = MarkdownBlocksView(blocks: item.blocks).makeView(
            in: ctx.setting(
              \.markdownBlockIsOpen, ctx.markdownBlockIsOpen && idx == items.count - 1))
          return MarkdownGutterLayout(
            gutter: .baselineMarker, spacing: 6, marker: marker, content: body, baseline: base)
        })
    case .table(let tbl): return MarkdownTableBlock(table: tbl).makeView(in: ctx, reusing: prev)
    case .image(let src, let alt):
      return MarkdownImageView(source: src, alt: alt).makeView(in: ctx, reusing: prev)
    case .math(let tex): return MathBlockView(tex: tex).makeView(in: ctx)
    case .videos(let vids): return MarkdownVideoRow(videos: vids).makeView(in: ctx)
    case .paragraph, .heading, .rule, .html:
      return MarkdownBlocksView(blocks: [block]).makeView(in: ctx)
    }
  }
}
let codeBlockWordWrapKey = "omnigent:code-block-word-wrap"
struct CodeBlockView {
  let code: String
  let language: String?
  var maxLines: Int?
  func makeView(in ctx: TabCtx) -> NativeView {
    MarkdownCodePanel(frame: .zero).tabWith { update($0, in: ctx) }
  }
  func update(_ view: NativeView, in ctx: TabCtx) { (view as? MarkdownCodePanel)?.show(self, ctx) }
}
private final class MarkdownCodePanel: NativeSlot {
  private var defaults = UserDefaults.standard
  private var (observer, applyWrap) = (nil as NativeDefaultsObservation?, nil as (() -> Void)?)
  private var wraps: Bool {
    get { defaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true }
    set { defaults.set(newValue, forKey: codeBlockWordWrapKey) }
  }
  func show(_ block: CodeBlockView, _ ctx: TabCtx) {
    if defaults !== ctx.settingsDefaults { (observer, defaults) = (nil, ctx.settingsDefaults) }
    var cur = wraps
    render(block, in: ctx)
    applyWrap = { [weak self] in
      guard let self, cur != wraps else { return }
      cur = wraps
      render(block, in: ctx)
    }
    if observer == nil {
      observer = NativeDefaultsObservation(defaults) { [weak self] in self?.applyWrap?() }
    }
  }
  private func render(_ block: CodeBlockView, in ctx: TabCtx) {
    let wrapVal = NativeValue(
      get: { [weak self] in self?.wraps ?? true }, set: { [weak self] in self?.wraps = $0 })
    let panel = NativeCodeBlock(
      code: block.code, language: block.language, maxLines: block.maxLines, wraps: wrapVal,
      isOpen: ctx.markdownBlockIsOpen, codeFont: MessageCodeFont())
    let view = panel.applyOrMake(reusing: content, in: ctx)
    if content === view { invalidateMeasurement() } else { content = view }
  }
}
final class NativeMarkdownContent: NativeLayoutView {
  private struct LinkKey: Equatable {
    let first: ObjectIdentifier
    let second: WorkspaceFileLinks.Scope
    let third: [CitedPath]
  }
  private typealias Slot = (gap: CGFloat, view: NativeView, block: MDBlock?, open: Bool, rev: Int)
  let memo = MarkdownRenderMemo()
  private let observation = NativeObservation()
  private var (resolution, typesetting) = (nil as Task<Void, Never>?, nil as Task<Void, Never>?)
  private var (ready, requests, pieces) = ([:] as [RichReq: RichImg], [] as [RichReq], [] as [Slot])
  private var (check, context) = (nil as LinkKey?, TabCtx())
  private var split = MTSplit([], ramp: .init(body: TypeRamp.defaultBody))
  private var (source, isStreaming, revision) = (nil as String?, false, 0)
  isolated deinit {
    typesetting?.cancel()
    resolution?.cancel()
  }
  private func mathReq(_ tex: String) -> RichReq {
    .init(kind: .math(display: false, size: context.typeRamp.body), source: tex)
  }
  func showCLI(_ spec: CLITextSpec, in ctx: TabCtx) {
    observation.cancel()
    checkLinks(nil, paths: [])
    typeset([])
    context = ctx
    let cli = pieces.first?.view as? NativeCLIText ?? NativeCLIText(frame: .zero)
    cli.show(spec, in: ctx)
    install([(0, cli, nil, false, 0)])
  }
  func show(
    blocks: [MDBlock], source: String?, previous: MDBlock?, isStreaming: Bool,
    sharesCodeWrapPreference: Bool = false, in ctx: TabCtx
  ) {
    (self.source, context, self.isStreaming) = (source, ctx, isStreaming)
    revision &+= 1
    let (ramp, sep) = (ctx.typeRamp, platformValue(mac: sharesCodeWrapPreference, ios: true))
    split =
      source.flatMap {
        isStreaming ? nil : MessageTextSplits.shared.split($0, ramp: ramp, separatesControls: sep)
      } ?? MTSplit(blocks, ramp: ramp, separatesControls: sep)
    if let previous, let first = blocks.first, let piece = split.pieces.first {
      split.pieces[0] = MTPiece(
        id: piece.id, gapAbove: ramp.spacing(above: first, after: previous),
        content: piece.content, inlineMath: piece.inlineMath)
    }
    if let links = ctx.workspaceFileLinks {
      context.openURL = links.openURLAction(fallback: ctx.openURL)
    }
    let last = lastSourcePieceID
    var math: [RichReq] = []
    for idx in split.pieces.indices {
      if isStreaming, idx == last, case .text(let blks) = split.pieces[idx].content {
        split.pieces[idx].inlineMath = MDBlock.inlineMath(in: blks.dropLast())
      }
      for tex in split.pieces[idx].inlineMath {
        let req = mathReq(tex)
        if !math.contains(req) { math.append(req) }
      }
    }
    typeset(math)
    observation.observe { [weak self] in self?.render(last: last) }
  }
  private var lastSourcePieceID: Int? {
    split.pieces.last { if case .block(.videos) = $0.content { false } else { true } }?.id
  }
  private func render(last: Int?) {
    let links = isStreaming ? nil : context.workspaceFileLinks
    checkLinks(links, paths: split.cited)
    let (linked, code) = (
      links.map { lks in split.cited.map(lks.link(for:)) } ?? [], MessageCodeFont()
    )
    install(
      split.pieces.map { piece -> Slot in
        let (prev, open) = (
          pieces.indices.contains(piece.id) ? pieces[piece.id] : nil,
          isStreaming && piece.id == last
        )
        switch piece.content {
        case .text(let blocks):
          let sep = split.separatesControls && split.pieces.count > 1
          let src = source.map {
            MessageTextSource(text: $0, piece: piece.id, separatesControls: sep)
          }
          let math = Dictionary(
            uniqueKeysWithValues: piece.inlineMath.compactMap { tex -> (String, RichImg)? in
              let req = mathReq(tex)
              return (ready[req] ?? RichBlockRenderer.shared.cached(req)).map { (tex, $0) }
            })
          let run = MessageTextBlocksView(
            source: src, blocks: blocks, linked: linked, math: math, code: code,
            fillsWidth: context.markdownFillsWidth, isStreaming: isStreaming, lastBlockIsOpen: open)
          let view = run.applyOrMake(reusing: prev?.view, in: context)
          #if os(macOS)
            view.control.content?.wrappingChanged = { [weak self] in self?.invalidateMeasurement() }
          #endif
          return (piece.gapAbove, view, nil, false, 0)
        case .block(let block):
          if let prev, prev.block == block, prev.open == open, prev.rev == revision,
            !(prev.view is TableCardView)
          {
            return prev
          }
          let view = MarkdownBlockView(block: block).makeView(
            in: context.setting(\.markdownBlockIsOpen, open), reusing: prev?.view)
          return (piece.gapAbove, view, block, open, revision)
        }
      })
  }
  private func install(_ rendered: [Slot]) {
    for (idx, piece) in pieces.enumerated()
    where !rendered.indices.contains(idx) || rendered[idx].view !== piece.view {
      piece.view.removeFromSuperview()
    }
    for (idx, piece) in rendered.enumerated()
    where !pieces.indices.contains(idx) || pieces[idx].view !== piece.view {
      addSubview(piece.view)
    }
    pieces = rendered
    invalidateMeasurement()
  }
  private func checkLinks(_ links: WorkspaceFileLinks?, paths: [CitedPath]) {
    let next = links.map { LinkKey(first: ObjectIdentifier($0), second: $0.scope, third: paths) }
    guard check != next else { return }
    check = next
    resolution?.cancel()
    if let links, !paths.isEmpty { resolution = Task { await links.check(paths) } }
  }
  private func typeset(_ math: [RichReq]) {
    guard math != requests else { return }
    requests = math
    typesetting?.cancel()
    ready = ready.filter { math.contains($0.key) }
    let missing = math.filter { ready[$0] == nil && RichBlockRenderer.shared.cached($0) == nil }
    guard !missing.isEmpty else { return }
    typesetting = Task { [weak self] in
      var done: [RichReq: RichImg] = [:]
      for req in missing {
        guard !Task.isCancelled else { return }
        done[req] = try? await RichBlockRenderer.shared.render(req)
      }
      guard let self, !Task.isCancelled, !done.isEmpty else { return }
      ready.merge(done) { _, new in new }
      let last = lastSourcePieceID
      observation.observe { [weak self] in self?.render(last: last) }
    }
  }
  override func preferredSize(in limit: CtrlLimit) -> CGSize {
    measure(width: limit.width, place: false)
  }
  override func arrange(in rect: CGRect) { _ = measure(width: rect.width, place: true) }
  private func measure(width: CGFloat?, place: Bool) -> CGSize {
    var (size, fills) = (CGSize.zero, context.markdownFillsWidth)
    for piece in pieces {
      let content = piece.view.contentSizeThatFits(width: width)
      size.height += piece.gap
      if place {
        let len = fills ? width ?? content.width : content.width
        piece.view.place(
          x: isLayoutRightToLeft ? (width ?? len) - len : 0, y: size.height, width: len,
          height: content.height)
      }
      (size.width, size.height) = (max(size.width, content.width), size.height + content.height)
    }
    return fills ? cgSize(width ?? size.width, size.height) : size
  }
}
final class MarkdownGutterLayout: NativeLayoutView {
  enum Gutter { case baselineMarker, fullHeightRule }
  let gutter: Gutter
  let spacing: CGFloat
  let marker, body: NativeView
  private let baseline: CGFloat?
  init(
    gutter: Gutter, spacing: CGFloat, marker: NativeView, content: NativeView,
    baseline: CGFloat? = nil
  ) {
    (self.gutter, self.spacing, self.marker, body, self.baseline) = (
      gutter, spacing, marker, content, baseline
    )
    super.init(frame: .zero)
    addSubviews([marker, body])
  }
  override func preferredSize(in limit: CtrlLimit) -> CGSize {
    layoutContent(limit.width, placing: false)
  }
  override func arrange(in rect: CGRect) { _ = layoutContent(rect.width, placing: true) }
  private func layoutContent(_ width: CGFloat?, placing: Bool) -> CGSize {
    let rule = gutter == .fullHeightRule
    let mark = rule ? cgSize(3, 0) : marker.contentSizeThatFits()
    let leading = mark.width + spacing
    let prop = width.map { max(0, $0 - leading) }
    let content = body.contentSizeThatFits(width: prop)
    #if os(macOS)
      let start = marker.firstBaselineOffsetFromTop
    #else
      let start = (marker as? UILabel)?.font.ascender ?? 0
    #endif
    let off = rule ? 0 : (baseline ?? start) - start
    let hgt = max(max(0, off) + mark.height, max(0, -off) + content.height)
    if placing, let width, let prop {
      marker.place(
        x: isLayoutRightToLeft ? width - mark.width : 0, y: max(0, off), width: mark.width,
        height: rule ? hgt : mark.height)
      body.place(
        x: isLayoutRightToLeft ? 0 : leading, y: max(0, -off), width: prop, height: content.height)
    }
    return cgSize(leading + content.width, hgt)
  }
}
nonisolated enum QuestionReplyMarkdown {
  static let (prefix, quotePrefix) = ("\u{0}omnigent-question-reply\u{0}", "\u{21AA} Re: ")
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
    var res: [QuestionReply] = []
    for pair in pairs {
      guard pair.count == 2, let ans = pair[1] else { return [] }
      res.append(.init(question: pair[0], answer: ans))
    }
    return res
  }
  static func blocks(_ replies: [QuestionReply]) -> [MDBlock] {
    replies.flatMap { reply -> [MDBlock] in
      let ans = MarkdownParser.parse(reply.answer)
      return reply.question.map { [.paragraph(quote($0))] + ans } ?? ans
    }
  }
  static func quote(_ question: String) -> AStr {
    var quote = AStr(quotePrefix + question)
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
  static let (questionQuoteScale, questionQuoteBelow) = (CGFloat(0.85), CGFloat(4))
  var questionQuote: CGFloat { (body * Self.questionQuoteScale).rounded() }
  var questionQuoteLineHeight: CGFloat { Self.snapped(questionQuote * 1.25) }
}
struct MessageMarkdown {
  let text: String
  var isStreaming = false
  var fillsWidth = true
  var linkedText: LinkedChatText?
  func makeView(in ctx: TabCtx) -> NativeView {
    MarkdownView(text, isStreaming: isStreaming, linkedText: linkedText)
      .makeView(in: ctx.setting(\.markdownFillsWidth, fillsWidth))
  }
}
struct MessageTextBlocksView: NativeControlConfiguration {
  typealias Control = NativeMessageRun
  typealias Coordinator = Void
  let source: MessageTextSource?
  let blocks: [MDBlock]
  let linked: [URL?]
  var math: [String: RichImg] = [:]
  let code: MessageCodeFont
  let fillsWidth: Bool
  var isStreaming = false
  var lastBlockIsOpen = false
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ view: Control, context: Context) {
    let (env, style) = (context.environment, MTStyle(environment: context.environment, code: code))
    let doc =
      source.flatMap { isStreaming ? nil : $0 }.map {
        Self.document(
          source: $0, blocks: blocks, linked: linked, math: math, style: style,
          links: env.workspaceFileLinks)
      }
      ?? Self.build(
        blocks, style: style, math: math, links: isStreaming ? nil : env.workspaceFileLinks,
        open: lastBlockIsOpen)
    view.show(
      doc, fillsWidth: fillsWidth, isStreaming: isStreaming, copyFileCitation: env.copyFileCitation,
      openURL: env.openURL)
  }
  func measure(_ limit: CtrlLimit, control view: Control, context: Context) -> CGSize? {
    view.fittingSize(for: limit.width)
  }
  static func releaseControl(_ view: Control, coordinator: Void) { view.releaseContent() }
  static func document(
    source: MessageTextSource, blocks: [MDBlock], linked: [URL?], math: [String: RichImg] = [:],
    style: MTStyle, links: WorkspaceFileLinks?
  ) -> MsgDoc {
    let key = MsgDocKey(
      text: source.text, piece: source.piece, style: style, linked: linked,
      math: math.keys.sorted(), separatesControls: source.separatesControls)
    return MessageTextDocuments.shared.document(for: key) {
      build(blocks, style: style, math: math, links: linked.isEmpty ? nil : links)
    }
  }
  private static func build(
    _ blocks: [MDBlock], style: MTStyle, math: [String: RichImg], links: WorkspaceFileLinks?,
    open: Bool = false
  ) -> MsgDoc {
    var builder = MessageTextBuilder(palette: MTPalette(style))
    (builder.typesetMath, builder.lastBlockIsOpen) = (math, open)
    return builder.document(links.map { lks in blocks.map { $0.linking(with: lks) } } ?? blocks)
  }
}
#if os(macOS)
  typealias NativeMessageRun = MessageTextHostView
  final class MessageTextViews {
    static let shared = MessageTextViews(limit: 96)
    private var idle: BoundedCache<UInt64, MTContent>
    private(set) var made = 0
    private var style: MTStyle?
    var idleCount: Int { idle.count }
    init(limit: Int) { idle = .init(limit: limit) }
    func checkOut(_ doc: MsgDoc) -> MTContent {
      let style = doc.palette.style
      if let last = self.style, !last.hasSameLook(as: style) {
        idle.removeAll { _, view in !view.document.palette.style.hasSameLook(as: style) }
      }
      self.style = style
      if let view = idle.take(doc.serial) { return view }
      made += 1
      return MTContent(document: doc)
    }
    func checkIn(_ view: MTContent) { idle.store(view, for: view.document.serial) }
  }
  final class MessageTextHostView: NSView {
    private(set) var content: MTContent?
    private var fillsWidth = true
    override var isFlipped: Bool { true }
    func show(
      _ doc: MsgDoc, fillsWidth: Bool, isStreaming: Bool = false,
      copyFileCitation: (@MainActor (String) -> Void)? = nil,
      openURL: @escaping @MainActor (URL) -> Void
    ) {
      self.fillsWidth = fillsWidth
      if let content, content.isStreaming, content.document !== doc {
        content.show(doc, isStreaming: isStreaming)
      }
      if content?.document !== doc {
        releaseContent()
        let adopted =
          isStreaming
          ? MTContent(document: doc, isStreaming: true) : MessageTextViews.shared.checkOut(doc)
        adopted.frame = bounds
        addSubview(adopted)
        content = adopted
      }
      content?.openURL = openURL
      content?.copyFileCitation = copyFileCitation
    }
    func fittingSize(for wid: CGFloat?) -> CGSize? {
      guard let content else { return nil }
      if fillsWidth, let wid, wid.isFinite, wid >= MTContent.minimumWidth {
        MessageTextPrewarm.shared.note(palette: content.document.palette, width: wid)
      }
      return content.fittingSize(for: wid, fillsWidth: fillsWidth)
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
      content?.place(in: bounds)
    }
  }
#else
  typealias NativeMessageRun = MobileMessageRun
  final class MobileMessageRun: UIView, UITextViewDelegate {
    private typealias Fit = (width: CGFloat, size: CGSize, shapes: [MTShape])
    private let text = MTSelView(usingTextLayoutManager: true)
    private var (document, fillsWidth, streaming) = (nil as MsgDoc?, true, false)
    private var openLink: (@MainActor (URL) -> Void)?
    private var copyCitation: (@MainActor (String) -> Void)?
    private var measured: Fit?
    private var decorations: MessageTextLayersView?
    private var fragmentFit = MessageTextFragmentFit()
    override init(frame: CGRect) {
      super.init(frame: frame)
      text.configureReadOnly(scrollable: false, inset: .zero)
      (text.textContainer.widthTracksTextView, text.textContainer.heightTracksTextView) = (
        false, false
      )
      (text.contentInsetAdjustmentBehavior, text.delegate) = (.never, self)
      addSubview(text)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(
      _ doc: MsgDoc, fillsWidth: Bool, isStreaming: Bool = false,
      copyFileCitation: (@MainActor (String) -> Void)?, openURL: @escaping @MainActor (URL) -> Void
    ) {
      (openLink, copyCitation, self.fillsWidth) = (openURL, copyFileCitation, fillsWidth)
      guard document !== doc || streaming != isStreaming else { return }
      let (prev, store, sel) = (document, text.textStorage, text.selectedRange)
      let prefix =
        streaming
        ? prev.map { MsgDoc.unchangedPrefix(of: $0, and: doc, upTo: store.length) } ?? 0 : 0
      (document, streaming, measured) = (doc, isStreaming, nil)
      text.linkTextAttributes = [
        .foregroundColor: doc.palette.link, .underlineStyle: singleUnderline,
      ]
      store.replaceTail(from: prefix, with: doc.text)
      if sel.length > 0, NSMaxRange(sel) <= prefix { text.selectedRange = sel }
      fragmentFit.keep(through: prefix)
      setNeedsLayout()
    }
    func fittingSize(for wid: CGFloat?) -> CGSize? {
      let fitW = max(1, wid ?? Theme.transcriptWidth)
      guard let document, let fit = measure(document, at: fitW) else { return nil }
      return cgSize(
        fillsWidth || document.hasWideBlocks ? fitW : min(fit.size.width, fitW), fit.size.height)
    }
    private func measure(_ doc: MsgDoc, at wid: CGFloat) -> Fit? {
      if let measured, measured.width == wid { return measured }
      guard let manager = text.textLayoutManager else { return nil }
      let size = cgSize(wid, MTKit2.unlimitedHeight)
      if text.textContainer.size != size { text.textContainer.size = size }
      let fit = fragmentFit.measure(
        manager, width: wid, closedThrough: streaming ? doc.tailStart : 0)
      let fitSize = cgSize(
        ceil(fit.usedWidth), ceil(max(fit.height, fit.collector.bottom) + doc.topInset))
      let res = (wid, fitSize, fit.collector.shapes)
      measured = res
      return res
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard let document, bounds.width > 0 else { return }
      let useMeasured =
        !fillsWidth && !document.hasWideBlocks
        && measured.map { $0.size.width <= bounds.width + 0.5 && $0.width > bounds.width } == true
      let wid = useMeasured ? (measured?.width ?? bounds.width) : bounds.width
      guard let fit = measure(document, at: wid) else { return }
      let frame = cgRect(
        0, document.topInset, bounds.width, max(0, bounds.height - document.topInset))
      text.place(in: frame)
      if fit.shapes.isEmpty {
        let old = decorations
        decorations = nil
        old?.removeFromSuperview()
        return
      }
      let layers =
        decorations
        ?? MessageTextLayersView().tabWith {
          insertSubview($0, belowSubview: text)
          decorations = $0
        }
      layers.place(in: frame)
      layers.show(fit.shapes, palette: document.palette)
    }
    func releaseContent() {
      (openLink, copyCitation, text.attributedText, measured, document) = (nil, nil, nil, nil, nil)
      (fragmentFit, streaming) = (MessageTextFragmentFit(), false)
      let old = decorations
      decorations = nil
      old?.removeFromSuperview()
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
