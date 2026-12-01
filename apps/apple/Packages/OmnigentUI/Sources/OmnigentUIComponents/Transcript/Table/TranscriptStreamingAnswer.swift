#if os(macOS) || os(iOS)
  import SwiftUI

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

    func message(for row: TranscriptTableRow, ramp: TypeRamp, serial: Int)
      -> TranscriptTableTextMessage?
    {
      guard case .segment(let entry) = row.content,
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
      if stream.source != text || stream.serial != serial {
        let blocks = stream.memo.blocks(for: text, isStreaming: true)
        let next = MessageTextSplit(blocks, ramp: ramp)
        if next.pieces.count == 1, let piece = next.pieces.first,
          case .text = piece.content, piece.inlineMath.isEmpty
        {
          stream.split = next
        } else {
          stream.split = nil
        }
        if stream.serial != serial || stream.split == nil { stream.builder = nil }
        stream.source = text
        stream.serial = serial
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

#endif
