import Foundation

nonisolated extension MessageTextBuilder {
  /// The document for `blocks`.
  mutating func document(_ blocks: [MarkdownBlock]) -> MessageTextDocument {
    for (index, block) in blocks.enumerated() {
      appendTopLevel(
        block, after: index > 0 ? blocks[index - 1] : nil, isLast: index == blocks.count - 1)
    }
    return finish()
  }

  fileprivate mutating func appendTopLevel(
    _ block: MarkdownBlock, after previous: MarkdownBlock?, isLast: Bool
  ) {
    pendingGap += TypeRamp.spacing(above: block, after: previous)
    if isLast {
      tailStart = output.length
      codeIsPlain = lastBlockIsOpen
    }
    append(block, in: Context(color: palette.text))
  }

  fileprivate func openDocument(_ tail: MarkdownBlock?, after previous: MarkdownBlock?)
    -> MessageTextDocument
  {
    var draft = self
    draft.output = NSMutableAttributedString(attributedString: output)
    draft.lastBlockIsOpen = true
    if let tail { draft.appendTopLevel(tail, after: previous, isLast: true) }
    return draft.finish()
  }

  private func finish() -> MessageTextDocument {
    // The last paragraph ends the text; an empty one keeps a space so it keeps its style.
    if output.string.hasSuffix("\n") {
      let last = NSRange(location: output.length - 1, length: 1)
      if output.length == 1 || output.string.hasSuffix("\n\n") {
        output.replaceCharacters(in: last, with: " ")
      } else {
        output.deleteCharacters(in: last)
      }
    }
    return MessageTextDocument(
      text: NSAttributedString(attributedString: output), palette: palette, chrome: chrome,
      hasWideBlocks: hasWideBlocks, topInset: topInset, tailStart: tailStart,
      endsOpen: lastBlockIsOpen)
  }
}

/// Keeps the formatted, closed blocks of one streaming message in one text style.
nonisolated final class MessageTextStreamBuilder {
  private var prefix: MessageTextBuilder
  private var closed: [MarkdownBlock] = []

  init(palette: MessageTextPalette) {
    prefix = MessageTextBuilder(palette: palette)
  }

  func document(_ blocks: [MarkdownBlock]) -> MessageTextDocument {
    let completed = blocks.dropLast()
    if !completed.starts(with: closed) {
      prefix = MessageTextBuilder(palette: prefix.palette)
      closed.removeAll(keepingCapacity: true)
    }
    for block in completed.dropFirst(closed.count) {
      prefix.appendTopLevel(block, after: closed.last, isLast: false)
      closed.append(block)
    }
    return prefix.openDocument(blocks.last, after: closed.last)
  }
}

nonisolated extension MessageTextDocument {
  /// How much of `old`'s text `next` keeps: up to the old last block, or to the start of the
  /// paragraph where the two first differ, should a parse have changed an earlier block.
  static func unchangedPrefix(
    of old: MessageTextDocument, and next: MessageTextDocument, upTo length: Int
  ) -> Int {
    let limit = min(old.tailStart, length, old.text.length, next.text.length)
    let units = zip(old.text.string.utf16, next.text.string.utf16)
    var paragraphStart = 0
    for (index, pair) in units.prefix(limit).enumerated() {
      if pair.0 != pair.1 { return paragraphStart }
      if pair.0 == 0x0A { paragraphStart = index + 1 }
    }
    return limit
  }
}
