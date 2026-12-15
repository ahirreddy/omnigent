import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// Selectable Markdown inside a message to another session or a side question.
  final class MacSentMessageBody: NSView {
    private var warning: NSTextField?
    private var runs: [TranscriptTableTextRun] = []
    private var gaps: [CGFloat] = []
    private var pendingResize = false
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    static func split(for source: String, style: TranscriptTableTextStyle) -> MessageTextSplit? {
      guard style.isEnabled, style.usesNativeTableGrid, let values = style.environment.values,
        values.markdownOutputRendering == .rich
      else { return nil }
      let split = MessageTextSplits.shared.split(source, ramp: style.ramp)
      guard values.workspaceFileLinks == nil || split.cited.isEmpty else { return nil }
      for piece in split.pieces {
        guard piece.inlineMath.isEmpty else { return nil }
        if case .block(let block) = piece.content {
          guard case .table(let table) = block, MacMarkdownTable.supports(table) else { return nil }
        }
      }
      return split
    }

    func show(
      _ message: OutboundSessionMessage, pieces: [MessageTextPiece],
      style: TranscriptTableTextStyle,
      width: CGFloat
    ) {
      show(message.body, error: message.error, pieces: pieces, style: style, width: width)
    }

    func show(
      _ source: String, error: String? = nil, pieces: [MessageTextPiece],
      style: TranscriptTableTextStyle, width: CGFloat
    ) {
      guard let values = style.environment.values, let textStyle = style.style else { return }
      if let error {
        let label = warning ?? NSTextField(wrappingLabelWithString: "")
        if warning == nil {
          warning = label
          addSubview(label)
        }
        label.stringValue = error
        label.font = values.font(.caption1)
        label.textColor = .secondaryLabelColor
      } else {
        warning?.removeFromSuperview()
        warning = nil
      }

      var next: [TranscriptTableTextRun] = []
      for (index, piece) in pieces.enumerated() {
        let old = index < runs.count ? runs[index] : nil
        let run: TranscriptTableTextRun
        switch piece.content {
        case .text(let blocks):
          let document = MessageTextBlocksView.document(
            source: .init(text: source, piece: piece.id), blocks: blocks, linked: [],
            style: textStyle, links: nil)
          if let old, old.document === document {
            run = old
          } else {
            run = .live(MessageTextViews.shared.checkOut(document))
          }
          run.setOpenURL { [weak environment = style.environment] url in
            guard let values = environment?.values else { return }
            TranscriptTableTextCell.openURL(in: values)(url)
          }
          run.setCopyFileCitation(values.copyFileCitation)
        case .block(let block):
          let grid = old?.view as? TranscriptTableGridView ?? TranscriptTableGridView(style: style)
          grid.sizeChanged = { [weak self] in self?.invalidateIntrinsicContentSize() }
          grid.show(block, piece: piece.id, width: width)
          run = .block(grid)
        }
        if old?.view !== run.view {
          old?.release()
          addSubview(run.view)
        }
        next.append(run)
      }
      for run in runs.dropFirst(pieces.count) { run.release() }
      runs = next
      gaps = pieces.map(\.gapAbove)
    }

    func fit(width: CGFloat) -> CGFloat {
      var top: CGFloat = 0
      if let warning {
        let height = MacToolDetailStyle.height(warning, width: width)
        warning.frame = CGRect(x: 0, y: 0, width: width, height: height)
        top = height + (runs.isEmpty ? 0 : Theme.Spacing.small)
      }
      for (run, gap) in zip(runs, gaps) {
        top += gap
        let frame = CGRect(
          origin: CGPoint(x: 0, y: top), size: run.size(for: width, fillsWidth: true))
        if run.view.frame != frame { run.view.frame = frame }
        top = frame.maxY
      }
      return ceil(top)
    }

    override func invalidateIntrinsicContentSize() {
      guard sizeChanged != nil, !pendingResize else { return }
      pendingResize = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.pendingResize = false
          self?.sizeChanged?()
        }
      }
    }

    func close() {
      sizeChanged = nil
      for run in runs {
        run.setCopyFileCitation(nil)
        run.setOpenURL(nil)
        run.release()
      }
      runs.removeAll()
      gaps.removeAll()
    }
  }
#endif
