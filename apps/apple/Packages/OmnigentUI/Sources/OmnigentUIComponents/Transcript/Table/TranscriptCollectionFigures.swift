#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension TranscriptTableTextMessage {
    /// The action bar needs live layout, but the drawing above it can be prepared ahead.
    var canPrewarmDrawing: Bool {
      !usesProseEditor && row.awaitingAgentSince == nil && messageStatus == nil
        && (entries.count == 1 || messageAccessory != nil || hasTrailingFigures)
        && collectionImage == nil
    }

    var usesDrawingHeight: Bool {
      !decoration.showsActions && canPrewarmDrawing && !hasTrailingFigures
    }

    /// Prose followed by figures. Other arrangements keep their full Markdown renderer.
    var hasTrailingFigures: Bool {
      guard role == .answer, !row.isStreaming,
        entries.count > 1, case .piece(let first) = entries[0], case .text = first.content
      else { return false }
      if split.separatesTable { return true }
      return entries.dropFirst().allSatisfy { entry in
        guard case .piece(let piece) = entry, case .block(let block) = piece.content else {
          return false
        }
        switch block {
        case .math, .table: return true
        case .code(let language, _): return CodeHighlighting.fenceName(language) == "mermaid"
        default: return false
        }
      }
    }
  }

  /// Only the trailing figures need a separate layout. The cell draws the selectable text before them.
  final class TranscriptCollectionFigures: UIView {
    private let style: TranscriptCollectionTextStyle
    private let environment: TranscriptCollectionRowEnvironment
    private let content = TranscriptCollectionHostedContent()
    private var shown: TranscriptTableShown?
    private var styleSerial = -1
    private(set) weak var trailingRun: MessageTextRunView?
    private var trailingSerial: UInt64 = 0
    var height: CGFloat { content.height }
    var sizeChanged: (() -> Void)?

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      environment = TranscriptCollectionRowEnvironment(style.environment)
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      environment.setMounted(window != nil)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      content.place(at: .zero, width: bounds.width)
    }

    func prepareForMeasurement() { environment.prepare() }

    func restoreBitmap() -> Bool {
      guard trailingRun?.restoreBitmap(document: trailingSerial) == false else { return true }
      shown = nil
      return false
    }

    func show(_ message: TranscriptTableTextMessage, version: Int, width: CGFloat) {
      environment.prepare()
      let next = TranscriptTableShown(id: message.row.id, version: version, width: width)
      guard shown != next || styleSerial != style.serial else { return }
      shown = next
      styleSerial = style.serial
      trailingRun = nil
      let text =
        message.split.separatesTable && message.split.cited.isEmpty ? message.markdown : nil
      let root = FigureStack(
        pieces: message.split.pieces.dropFirst(), shown: next, environment: environment
      ) { [weak self] piece in
        guard let text else { return nil }
        return self?.drawing(afterTable: piece, text: text, width: width)
      }
      content.show(root, in: self) { [weak self] in self?.sizeChanged?() }
    }

    /// Only use an existing drawing. Blocks needing live controls keep the Markdown renderer.
    private func drawing(afterTable piece: MessageTextPiece, text: String, width: CGFloat)
      -> MessageTextRunView?
    {
      guard let palette = style.style, piece.inlineMath.isEmpty else { return nil }
      let key = MessageTextDocumentKey(
        text: text, piece: piece.id, style: palette, linked: [], math: [], separatesTable: true)
      guard let document = MessageTextDocuments.shared.cached(key), document.chrome.isEmpty,
        let raster = style.keptRaster(for: document, width: width), !raster.overflows,
        raster.surface != nil,
        raster.size.height * raster.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else { return nil }
      let view = MessageTextRunView(run: document.run, raster: raster)
      view.openURL = { [weak self] url in self?.style.environment.openLink(url) }
      view.copyFileCitation = { [weak self] path in
        self?.style.environment.values?.copyFileCitation(path)
      }
      trailingRun = view
      trailingSerial = document.serial
      return view
    }
  }

  private struct FigureStack: TranscriptFigureContent {
    var width: CGFloat { shown.width }
    var isFigure: Bool { true }
    var figureContext: NativeViewContext? { environment.values }
    let pieces: ArraySlice<MessageTextPiece>
    let shown: TranscriptTableShown
    let environment: TranscriptCollectionRowEnvironment
    let drawing: (MessageTextPiece) -> MessageTextRunView?

    func makeView(in context: NativeViewContext, reusing previous: NativeView?) -> NativeView {
      let stack = NativeStack()
      for piece in pieces {
        let view: NativeView
        switch piece.content {
        case .block(let block):
          view = MarkdownBlockView(block: block).makeView(in: context)
        case .text(let blocks):
          view = drawing(piece) ?? MarkdownBlocksView(blocks: blocks).makeView(in: context)
        }
        stack.append(NativeStack(insets: ContentInsets(top: piece.gapAbove), views: [view]))
      }
      return stack
    }
  }
#endif
