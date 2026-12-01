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
        showStreaming(message, previous: previousMessage, sameStyle: sameStyle, palette: palette)
      } else if let shown {
        let documents = documents(for: message, in: textStyle, shown: shown)
        if previousMessage?.row.isStreaming == true, previousMessage?.row.id == message.row.id,
          let first = documents[0], case .live(let view) = runs.first
        {
          view.updateTranscript(first, streaming: false, appends: false)
        }
        adopt(message.split.pieces, documents: documents, width: textWidth)
      }
    }

    private func showStreaming(
      _ message: TranscriptTableTextMessage, previous: TranscriptTableTextMessage?,
      sameStyle: Bool, palette: MessageTextPalette
    ) {
      let document = style.streaming.document(for: message, palette: palette)
      if let previous, previous.row.isStreaming, previous.row.id == message.row.id,
        case .live(let view) = runs.first
      {
        let appends = sameStyle && message.markdown.hasPrefix(previous.markdown)
        view.updateTranscript(document, streaming: true, appends: appends)
      } else {
        for run in runs { run.release() }
        let view = MessageTextContentView(document: document, isStreaming: true)
        addSubview(view)
        runs = [.live(view)]
      }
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
