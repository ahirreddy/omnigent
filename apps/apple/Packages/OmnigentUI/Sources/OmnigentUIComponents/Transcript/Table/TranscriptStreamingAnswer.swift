#if os(macOS) || os(iOS)
  import Foundation

  extension MarkdownBlock {
    /// Selectable prose without the controls and layers required by richer blocks.
    nonisolated var isTranscriptProse: Bool {
      switch self {
      case .paragraph, .heading: true
      case .list(_, _, let items):
        items.allSatisfy { $0.task == .none && $0.blocks.allSatisfy(\.isTranscriptProse) }
      default: false
      }
    }
  }

  /// Each streaming answer's incremental parse and most recent TextKit document.
  @MainActor
  final class TranscriptTableStreamingText {
    @MainActor
    private final class Stream {
      let memo = MarkdownRenderMemo()
      var source: String?
      var serial = -1
      var split: MessageTextSplit?
      // Only the last prose piece is still growing. Earlier pieces can reuse their finished documents.
      var closed: [Int: (blocks: [MarkdownBlock], document: MessageTextDocument)] = [:]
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
        message.isStreaming, !message.interrupted,
        message.awaitingAgentSince == nil, message.activity == nil, message.attachments.isEmpty
      else { return nil }
      let decoration = entry.decorations[message.id] ?? MessageDecoration()
      if message.text.isEmpty {
        streams[row.id] = nil
        return TranscriptTableTextMessage(
          role: .answer, row: message, decoration: decoration, markdown: "",
          split: MessageTextSplit([], ramp: ramp), entries: [.accessory(.preparing)])
      }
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
        let oldCount = stream.split?.pieces.count ?? 0
        stream.split = !next.pieces.isEmpty && next.pieces.allSatisfy(Self.supports) ? next : nil
        if stream.serial != serial || stream.split == nil {
          stream.builder = nil
          stream.closed.removeAll()
        } else if next.pieces.count < oldCount, !stream.closed.isEmpty {
          stream.closed = stream.closed.filter { $0.key < next.pieces.count - 1 }
        }
        stream.source = text
        stream.serial = serial
        stream.document = nil
      }
      guard let split = stream.split else { return nil }
      return TranscriptTableTextMessage(
        role: .answer, row: message, decoration: decoration, markdown: text, split: split,
        entries: split.pieces.map(TranscriptTableTextMessage.Entry.piece) + [
          .accessory(.responding)
        ])
    }

    private static func supports(_ piece: MessageTextPiece) -> Bool {
      switch piece.content {
      case .text: return piece.inlineMath.isEmpty
      #if os(macOS)
        case .block(.table(let table)): return MacMarkdownTable.supports(table)
      #endif
      case .block: return false
      }
    }

    #if os(iOS)
      func document(for message: TranscriptTableTextMessage, palette: MessageTextPalette)
        -> MessageTextDocument?
      {
        guard let run = message.runs.first else { return nil }
        return document(for: run.blocks, piece: run.id, in: message, palette: palette)
      }
    #endif

    func document(
      for blocks: [MarkdownBlock], piece: Int, in message: TranscriptTableTextMessage,
      palette: MessageTextPalette
    ) -> MessageTextDocument {
      let stream = streams[message.row.id]
      if piece != message.split.pieces.last?.id {
        if let cached = stream?.closed[piece], cached.blocks == blocks { return cached.document }
        var builder = MessageTextBuilder(palette: palette)
        let made = builder.document(blocks)
        stream?.closed[piece] = (blocks, made)
        return made
      }
      if let document = stream?.document { return document }
      let builder = stream?.builder ?? MessageTextStreamBuilder(palette: palette)
      stream?.builder = builder
      let made = builder.document(blocks)
      stream?.document = made
      return made
    }
  }

#endif
