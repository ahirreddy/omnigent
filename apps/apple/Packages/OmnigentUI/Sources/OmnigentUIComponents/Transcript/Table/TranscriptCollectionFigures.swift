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
    private let environment: TranscriptCollectionRowEnvironment
    private let content = TranscriptCollectionHostedContent()
    private var shown: TranscriptTableShown?
    private var styleSerial = -1
    var height: CGFloat { content.height }
    var sizeChanged: (() -> Void)?

    init(environment: TranscriptTableEnvironment) {
      self.environment = TranscriptCollectionRowEnvironment(environment)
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

    func show(
      _ message: TranscriptTableTextMessage, version: Int, width: CGFloat, styleSerial: Int
    ) {
      environment.prepare()
      let next = TranscriptTableShown(id: message.row.id, version: version, width: width)
      guard shown != next || self.styleSerial != styleSerial else { return }
      shown = next
      self.styleSerial = styleSerial
      let root = FigureStack(
        pieces: message.split.pieces.dropFirst(), shown: next, environment: environment
      )
      content.show(root, in: self) { [weak self] in self?.sizeChanged?() }
    }
  }

  private struct FigureStack: TranscriptFigureContent {
    var width: CGFloat { shown.width }
    var isFigure: Bool { true }
    var figureContext: NativeViewContext? { environment.values }
    let pieces: ArraySlice<MessageTextPiece>
    let shown: TranscriptTableShown
    let environment: TranscriptCollectionRowEnvironment

    func makeView(in context: NativeViewContext, reusing previous: NativeView?) -> NativeView {
      let stack = NativeStack()
      for piece in pieces {
        let view: NativeView
        switch piece.content {
        case .block(let block):
          view = MarkdownBlockView(block: block).makeView(in: context)
        case .text(let blocks):
          view = MarkdownBlocksView(blocks: blocks).makeView(in: context)
        }
        stack.append(NativeStack(insets: ContentInsets(top: piece.gapAbove), views: [view]))
      }
      return stack
    }
  }
#endif
