#if os(macOS)
  import AppKit

  /// Each streaming answer's incremental parse and most recent TextKit document.
  @MainActor
  final class TranscriptTableStreamingText {
    @MainActor
    private final class Stream {
      let memo = MarkdownRenderMemo()
      var source: String?
      var serial = -1
      var split: MessageTextSplit?
      var builder: MessageTextStreamBuilder?
      var document: MessageTextDocument?
    }
    private var streams: [String: Stream] = [:]

    func removeFinished(in model: TranscriptTableModel) {
      for id in streams.keys {
        guard let index = model.index(of: id), case .segment(let entry) = model.rows[index].content,
          case .item(.message(let message)) = entry.segment, message.isStreaming
        else {
          streams.removeValue(forKey: id)
          continue
        }
      }
    }

    func message(for row: TranscriptTableRow, style: TranscriptTableTextStyle)
      -> TranscriptTableTextMessage?
    {
      guard style.isEnabled, style.usesNativeTableGrid, case .segment(let entry) = row.content,
        case .item(.message(let message)) = entry.segment, message.role == .assistant,
        message.isStreaming, !message.text.isEmpty, !message.interrupted,
        message.awaitingAgentSince == nil, message.activity == nil, message.attachments.isEmpty
      else { return nil }
      let decoration = entry.decorations[message.id] ?? MessageDecoration()
      let text = decoration.linkedText?.markdown ?? message.text
      let stream: Stream
      if let current = streams[row.id] {
        stream = current
      } else {
        stream = Stream()
        streams[row.id] = stream
      }
      if stream.source != text || stream.serial != style.serial {
        let blocks = stream.memo.blocks(for: text, isStreaming: true)
        let next = MessageTextSplit(blocks, ramp: style.ramp)
        if next.pieces.count == 1, let piece = next.pieces.first,
          case .text = piece.content, piece.inlineMath.isEmpty
        {
          stream.split = next
        } else {
          stream.split = nil
        }
        if stream.serial != style.serial || stream.split == nil { stream.builder = nil }
        stream.source = text
        stream.serial = style.serial
        stream.document = nil
      }
      guard let split = stream.split, let piece = split.pieces.first else { return nil }
      return TranscriptTableTextMessage(
        role: .answer, row: message, decoration: decoration, markdown: text, split: split,
        entries: [.piece(piece), .accessory(.responding)])
    }

    func document(for message: TranscriptTableTextMessage, palette: MessageTextPalette)
      -> MessageTextDocument
    {
      let stream = streams[message.row.id]
      if let document = stream?.document { return document }
      let builder = stream?.builder ?? MessageTextStreamBuilder(palette: palette)
      stream?.builder = builder
      let made = builder.document(message.runs[0].blocks)
      stream?.document = made
      return made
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
