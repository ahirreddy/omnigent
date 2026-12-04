#if os(macOS)
  import AppKit

  extension TranscriptTableStreamingText {
    func message(for row: TranscriptTableRow, style: TranscriptTableTextStyle)
      -> TranscriptTableTextMessage?
    {
      guard style.isEnabled, style.usesNativeTableGrid else { return nil }
      return message(for: row, ramp: style.ramp, serial: style.serial)
    }
  }

  extension TranscriptTableTextCell {
    func showRuns(
      for message: TranscriptTableTextMessage,
      previous previousMessage: TranscriptTableTextMessage?,
      sameStyle: Bool, in textStyle: MessageTextStyle, width textWidth: CGFloat
    ) {
      if message.row.isStreaming, let palette = style.palette {
        showStreaming(
          message, previous: previousMessage, sameStyle: sameStyle, palette: palette,
          width: textWidth)
      } else if let shown {
        let documents = documents(for: message, in: textStyle, shown: shown)
        if previousMessage?.row.isStreaming == true, previousMessage?.row.id == message.row.id {
          for (index, run) in runs.enumerated() {
            if let document = documents[index], case .live(let view) = run {
              view.updateTranscript(document, streaming: false, appends: false)
            }
          }
        }
        adopt(message.split.pieces, documents: documents, width: textWidth)
      }
    }

    private func showStreaming(
      _ message: TranscriptTableTextMessage, previous: TranscriptTableTextMessage?,
      sameStyle: Bool, palette: MessageTextPalette, width: CGFloat
    ) {
      let continues = previous?.row.isStreaming == true && previous?.row.id == message.row.id
      if !continues {
        for run in runs { run.release() }
        runs.removeAll()
      }
      let appends =
        continues && sameStyle && previous.map { message.markdown.hasPrefix($0.markdown) } == true
      var next: [TranscriptTableTextRun] = []
      for piece in message.split.pieces {
        let old = piece.id < runs.count ? runs[piece.id] : nil
        switch piece.content {
        case .text(let blocks):
          let document = style.streaming.document(
            for: blocks, piece: piece.id, in: message, palette: palette)
          if case .live(let view) = old {
            view.updateTranscript(document, streaming: true, appends: appends)
            next.append(.live(view))
          } else {
            old?.release()
            let view = MessageTextContentView(document: document, isStreaming: true)
            addSubview(view)
            next.append(.live(view))
          }
        case .block(let block):
          let grid: (any TranscriptTableBlockSurface)?
          if case .block(let view) = old {
            grid = view
          } else {
            old?.release()
            grid = nil
          }
          next.append(
            .block(blockView(showing: block, piece: piece.id, width: width, reusing: grid)))
        }
      }
      for run in runs.dropFirst(next.count) { run.release() }
      runs = next
    }
  }

  extension MessageTextContentView {
    /// TextKit moves a selection intersecting an edited range. Keep the reader's selection
    /// when the streaming paragraph or its settled attributes replace that range.
    func updateTranscript(_ next: MessageTextDocument, streaming: Bool, appends: Bool) {
      guard next !== document else { return }
      let ranges = textView.selectedRanges
      show(next, isStreaming: streaming, continuesStream: appends)
      if ranges.contains(where: { $0.rangeValue.length > 0 }) {
        let length = next.text.length
        textView.selectedRanges = ranges.map { value in
          let range = value.rangeValue
          let start = min(range.location, length)
          return NSValue(range: NSRange(location: start, length: min(length - start, range.length)))
        }
      }
    }
  }
#endif
