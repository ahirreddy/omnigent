import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

#if os(macOS)
  typealias NativeMessageRun = MessageTextHostView
#else
  typealias NativeMessageRun = MobileMessageRun
#endif

/// A text run keeps its selection and layout while its outer row changes size.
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
      builder.typesetMath = math
      builder.lastBlockIsOpen = lastBlockIsOpen
      if let links = environment.workspaceFileLinks, !isStreaming {
        document = builder.document(blocks.map { $0.linking(with: links) })
      } else {
        document = builder.document(blocks)
      }
    }
    view.show(
      document, fillsWidth: fillsWidth, isStreaming: isStreaming,
      copyFileCitation: environment.copyFileCitation, openURL: environment.openURL)
  }

  func measure(_ limit: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.fittingSize(for: limit.width)
  }

  static func releaseControl(_ view: Control, coordinator: Void) {
    view.releaseContent()
  }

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

#if os(iOS)
  /// Secondary markdown uses a live, selectable TextKit document. The transcript collection
  /// keeps its own prewarmed drawing path for scrolling.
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
      text.isEditable = false
      text.isScrollEnabled = false
      text.backgroundColor = .clear
      text.textContainerInset = .zero
      text.textContainer.lineFragmentPadding = 0
      text.textContainer.widthTracksTextView = false
      text.textContainer.heightTracksTextView = false
      text.contentInsetAdjustmentBehavior = .never
      text.delegate = self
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
      let previous = self.document
      let storage = text.textStorage
      let prefix =
        streaming
        ? previous.map {
          MessageTextDocument.unchangedPrefix(of: $0, and: document, upTo: storage.length)
        } ?? 0 : 0
      let selection = text.selectedRange
      self.document = document
      streaming = isStreaming
      text.linkTextAttributes = [
        .foregroundColor: document.palette.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
      ]
      let tail = NSRange(location: prefix, length: document.text.length - prefix)
      storage.replaceCharacters(
        in: NSRange(location: prefix, length: storage.length - prefix),
        with: document.text.attributedSubstring(from: tail))
      if selection.length > 0, NSMaxRange(selection) <= prefix {
        text.selectedRange = selection
      }
      fragmentFit.keep(through: prefix)
      measured = nil
      setNeedsLayout()
    }

    func fittingSize(for width: CGFloat?) -> CGSize? {
      guard let document else { return nil }
      let width = max(1, width ?? Theme.transcriptWidth)
      guard let fit = measure(document, at: width) else { return nil }
      var size = fit.size
      size.width = fillsWidth || document.hasWideBlocks ? width : min(size.width, width)
      return size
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
      {
        width = measured.width
      }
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
      text.attributedText = nil
      openLink = nil
      copyCitation = nil
      measured = nil
      document = nil
      decorations?.removeFromSuperview()
      decorations = nil
      fragmentFit = MessageTextFragmentFit()
      streaming = false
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

#if os(macOS)
  /// Text views not on screen, by document, so a row scrolled back into view gets its laid-out
  /// text back. The oldest goes past ``limit``.
  final class MessageTextViews {
    static let shared = MessageTextViews(limit: 96)

    private let limit: Int
    private var idle: [UInt64: MessageTextContentView] = [:]
    private var order: [UInt64] = []
    /// Views made because none was idle, for tests.
    private(set) var made = 0
    /// The look the last view was checked out in.
    private var style: MessageTextStyle?
    /// Views kept for their documents' next showing, for tests.
    var idleCount: Int { idle.count }

    init(limit: Int) {
      self.limit = limit
    }

    /// The idle view for `document`, or a new one.
    func checkOut(_ document: MessageTextDocument) -> MessageTextContentView {
      dropOtherLooks(than: document.palette.style)
      if let view = idle.removeValue(forKey: document.serial) {
        order.removeAll { $0 == document.serial }
        return view
      }
      made += 1
      return MessageTextContentView(document: document)
    }

    /// A new theme, text size or code font leaves the old one's idle views unused: they go.
    private func dropOtherLooks(than style: MessageTextStyle) {
      defer { self.style = style }
      guard let last = self.style, !last.hasSameLook(as: style) else { return }
      for serial in order
      where idle[serial]?.document.palette.style.hasSameLook(as: style) == false {
        idle[serial] = nil
      }
      order.removeAll { idle[$0] == nil }
    }

    /// Keeps `view` for its document's next showing.
    func checkIn(_ view: MessageTextContentView) {
      let serial = view.document.serial
      guard idle[serial] == nil else { return }
      idle[serial] = view
      order.append(serial)
      while order.count > limit {
        idle[order.removeFirst()] = nil
      }
    }
  }

  /// Borrows a document’s text view for the lifetime of a row or table cell.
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
      // A streaming answer's view takes its next text in place, and its settled text too.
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

    /// The size at a proposed width, laid out once per width.
    func fittingSize(for width: CGFloat?) -> CGSize? {
      guard let content else { return nil }
      // Answers fill the column: the next ones lay out ahead at this width.
      if fillsWidth, let width, width.isFinite, width >= MessageTextContentView.minimumWidth {
        MessageTextPrewarm.shared.note(palette: content.document.palette, width: width)
      }
      return content.fittingSize(for: width, fillsWidth: fillsWidth)
    }

    /// Hands the view back for the next row that shows its document.
    func releaseContent() {
      guard let content else { return }
      content.wrappingChanged = nil
      content.removeFromSuperview()
      // A streaming text is never shown again as it is.
      if !content.isStreaming { MessageTextViews.shared.checkIn(content) }
      self.content = nil
    }

    override func layout() {
      super.layout()
      if let content, content.frame != bounds { content.frame = bounds }
    }
  }
#endif
