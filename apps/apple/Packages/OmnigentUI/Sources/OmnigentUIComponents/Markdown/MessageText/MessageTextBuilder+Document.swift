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

  fileprivate func openDocument(
    _ tail: MarkdownBlock?, after previous: MarkdownBlock?, origin: MessageTextClosedPrefix.Origin
  )
    -> MessageTextDocument
  {
    var draft = self
    draft.output = NSMutableAttributedString(attributedString: output)
    draft.lastBlockIsOpen = true
    if let tail { draft.appendTopLevel(tail, after: previous, isLast: true) }
    return draft.finish(origin: origin)
  }

  private func finish(origin: MessageTextClosedPrefix.Origin? = nil) -> MessageTextDocument {
    var preserved = tailStart
    // The last paragraph ends the text; an empty one keeps a space so it keeps its style.
    if output.string.hasSuffix("\n") {
      let last = NSRange(location: output.length - 1, length: 1)
      preserved = min(preserved, last.location)
      if output.length == 1 || output.string.hasSuffix("\n\n") {
        output.replaceCharacters(in: last, with: " ")
      } else {
        output.deleteCharacters(in: last)
      }
    }
    return MessageTextDocument(
      text: NSAttributedString(attributedString: output), palette: palette, chrome: chrome,
      hasWideBlocks: hasWideBlocks, topInset: topInset, tailStart: preserved,
      endsOpen: lastBlockIsOpen, prefixOrigin: origin)
  }
}

/// Keeps the formatted, closed blocks of one streaming message in one text style.
nonisolated final class MessageTextStreamBuilder {
  private var prefix: MessageTextBuilder
  private var closed: [MarkdownBlock] = []
  private var origin = MessageTextClosedPrefix.Origin()

  init(palette: MessageTextPalette) {
    prefix = MessageTextBuilder(palette: palette)
  }

  func document(_ blocks: [MarkdownBlock]) -> MessageTextDocument {
    let completed = blocks.dropLast()
    if !completed.starts(with: closed) {
      prefix = MessageTextBuilder(palette: prefix.palette)
      closed.removeAll(keepingCapacity: true)
      origin = MessageTextClosedPrefix.Origin()
    }
    for block in completed.dropFirst(closed.count) {
      prefix.appendTopLevel(block, after: closed.last, isLast: false)
      closed.append(block)
    }
    return prefix.openDocument(blocks.last, after: closed.last, origin: origin)
  }
}

/// A formatter shares its closed text until a completed block is reparsed.
nonisolated struct MessageTextClosedPrefix {
  final class Origin: Sendable {}

  let length: Int
  let origin: Origin?

  func unchangedLength(
    from oldText: NSAttributedString, to nextText: NSAttributedString, with next: Self,
    upTo storageLength: Int
  ) -> Int {
    let limit = max(0, min(length, next.length, oldText.length, nextText.length, storageLength))
    guard limit > 0 else { return 0 }
    if let origin, origin === next.origin { return limit }

    // Independent formatters may put a different link or style on the same visible characters.
    var start = 0
    let units = zip(oldText.string.utf16, nextText.string.utf16)
    for (index, pair) in units.prefix(limit).enumerated() {
      guard pair.0 == pair.1 else { return start }
      let end = index + 1
      if pair.0 == 0x0A || end == limit {
        let range = NSRange(location: start, length: end - start)
        guard
          oldText.attributedSubstring(from: range).isEqual(
            to: nextText.attributedSubstring(from: range))
        else { return start }
        start = end
      }
    }
    return start
  }
}

nonisolated extension MessageTextDocument {
  static func unchangedPrefix(
    of old: MessageTextDocument, and next: MessageTextDocument, upTo length: Int
  ) -> Int {
    old.closedPrefix.unchangedLength(
      from: old.text, to: next.text, with: next.closedPrefix, upTo: length)
  }
}
