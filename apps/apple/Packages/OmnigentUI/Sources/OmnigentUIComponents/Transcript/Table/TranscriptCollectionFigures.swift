#if os(iOS)
  import SwiftUI
  import UIKit

  extension TranscriptTableTextMessage {
    /// Only a single settled drawing can be measured without mounting any of the row's views.
    var usesDrawingHeight: Bool {
      !usesProseEditor && (entries.count == 1 || promptAccessory != nil) && collectionImage == nil
    }

    /// Prose followed by figures. Other arrangements keep their full Markdown renderer.
    var hasTrailingFigures: Bool {
      guard role == .answer, !row.isStreaming, !decoration.showsActions,
        entries.count > 1, case .piece(let first) = entries[0], case .text = first.content
      else { return false }
      return entries.dropFirst().allSatisfy { entry in
        guard case .piece(let piece) = entry, case .block(let block) = piece.content else {
          return false
        }
        switch block {
        case .math: return true
        case .code(let language, _): return CodeHighlighting.fenceName(language) == "mermaid"
        default: return false
        }
      }
    }
  }

  /// Only the trailing figures host SwiftUI. The cell draws the selectable text before them.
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
      content.show(root, in: self, width: width) { [weak self] in self?.sizeChanged?() }
    }
  }

  private struct FigureStack: View {
    let pieces: ArraySlice<MessageTextPiece>
    let shown: TranscriptTableShown
    let environment: TranscriptCollectionRowEnvironment

    var body: some View {
      let values = environment.values
      VStack(alignment: .leading, spacing: 0) {
        ForEach(pieces) { piece in
          if case .block(let block) = piece.content {
            MarkdownBlockView(block: block).padding(.top, piece.gapAbove)
          }
        }
      }
      .id(shown.id)
      .readingProseStyle()
      .agentOutputRendering()
      .tint(Theme.link)
      .frame(width: max(0, shown.width), alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .ignoresSafeArea()
      .transformEnvironment(\.self) { if let values { $0 = values } }
    }
  }
#endif
