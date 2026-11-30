import Foundation

struct MarkdownFindResults {
  var query = ""
  var ordered: [MarkdownBlockSelection] = []
  var active: MarkdownBlockSelection?
  var ranges: [Int: [NSRange]] = [:]
  var sourceBlocks: Set<Int> = []
}

/// Maps each rendered UTF-16 unit back to its original source span, grouped by Markdown text block.
struct MarkdownFindProjection {
  private struct Paragraph {
    var text = ""
    var origins: [NSRange] = []
  }

  private var paragraphs: [Paragraph] = []

  init(_ source: String) {
    guard
      let parsed = try? AttributedString(
        markdown: source, options: .init(appliesSourcePositionAttributes: true))
    else { return }
    let units = Array(source.utf16)
    var group: PresentationIntent?
    var paragraph = Paragraph()
    for run in parsed.runs {
      if group != run.presentationIntent {
        if !paragraph.text.isEmpty { paragraphs.append(paragraph) }
        paragraph = Paragraph()
        group = run.presentationIntent
      }
      if run.inlinePresentationIntent?.contains(.softBreak) == true,
        let previous = paragraph.origins.last
      {
        paragraph.text.append(" ")
        paragraph.origins.append(NSRange(location: NSMaxRange(previous), length: 0))
        continue
      }
      let visible = String(parsed[run.range].characters)
      let origins =
        run.markdownSourcePosition.flatMap { NSRange($0, in: source) }.map {
          Self.origins(for: visible, in: units, from: $0.location)
        } ?? []
      if !origins.isEmpty {
        paragraph.text.append(visible)
        paragraph.origins.append(contentsOf: origins)
      } else {
        // An attachment or an unmappable run cannot bridge two unrelated pieces of text.
        if !paragraph.text.isEmpty { paragraphs.append(paragraph) }
        paragraph = Paragraph()
      }
    }
    if !paragraph.text.isEmpty { paragraphs.append(paragraph) }
  }

  func ranges(matching needle: String) -> [NSRange] {
    paragraphs.flatMap { paragraph in
      Self.ranges(of: needle, in: paragraph.text).map { range in
        NSUnionRange(paragraph.origins[range.location], paragraph.origins[NSMaxRange(range) - 1])
      }
    }
  }

  static func ranges(of needle: String, in text: String) -> [NSRange] {
    var remaining = text.startIndex..<text.endIndex
    var utf16Offset = 0
    var results: [NSRange] = []
    while let range = text.range(of: needle, options: .caseInsensitive, range: remaining),
      !range.isEmpty
    {
      let location = utf16Offset + text[remaining.lowerBound..<range.lowerBound].utf16.count
      let selection = NSRange(location: location, length: text[range].utf16.count)
      results.append(selection)
      utf16Offset = NSMaxRange(selection)
      remaining = range.upperBound..<text.endIndex
    }
    return results
  }

  private static func origins(for visible: String, in source: [UInt16], from start: Int)
    -> [NSRange]
  {
    let displayed = Array(visible.utf16)
    guard source.indices.contains(start) else { return [] }
    if !displayed.contains(38), !displayed.contains(92), source[start...].starts(with: displayed) {
      return (start..<(start + displayed.count)).map { NSRange(location: $0, length: 1) }
    }
    var origins: [NSRange] = []
    var cursor = start
    while origins.count < displayed.count, cursor < source.count {
      let wanted = displayed[origins.count...]
      if source[cursor] == 38, let entity = decodedEntity(in: source, at: cursor),
        wanted.starts(with: entity.units)
      {
        origins.append(contentsOf: repeatElement(entity.source, count: entity.units.count))
        cursor = NSMaxRange(entity.source)
      } else if source[cursor] == 92, cursor + 1 < source.count,
        let character = Unicode.Scalar(source[cursor + 1]), character.isASCII,
        CharacterSet.punctuationCharacters.union(.symbols).contains(character),
        source[cursor + 1] == wanted.first
      {
        origins.append(NSRange(location: cursor, length: 2))
        cursor += 2
      } else if source[cursor] == wanted.first {
        origins.append(NSRange(location: cursor, length: 1))
        cursor += 1
      } else {
        return []
      }
    }
    return origins.count == displayed.count ? origins : []
  }

  private static func decodedEntity(in source: [UInt16], at start: Int) -> (
    source: NSRange, units: [UInt16]
  )? {
    guard let end = source[start..<min(source.count, start + 34)].firstIndex(of: 59) else {
      return nil
    }
    let literal = String(decoding: source[start...end], as: UTF16.self)
    guard
      let parsed = try? AttributedString(
        markdown: literal, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    else { return nil }
    let decoded = String(parsed.characters)
    guard !decoded.isEmpty, decoded != literal else { return nil }
    return (NSRange(location: start, length: end - start + 1), Array(decoded.utf16))
  }
}
