#if canImport(AppKit)
  import AppKit
#else
  import UIKit
#endif

// MARK: Lists

nonisolated extension MessageTextBuilder {
  mutating func list(
    ordered: Bool, start: Int, items: [MarkdownListItem], in context: Context
  ) {
    let font = palette.font(size: ramp.body)
    for (index, item) in items.enumerated() {
      if index > 0 { pendingGap += TypeRamp.listSpacing }
      let marker = marker(ordered: ordered, number: start + index, task: item.task, font: font)
      let width = max(ordered ? 22 : 12, marker.size().width.rounded(.up))
      var inner = context
      inner.indent = context.indent + width + MessageTextMetrics.small
      pendingMarker = Marker(text: marker, start: context.indent, end: context.indent + width)
      switch item.blocks.first {
      case .paragraph, .heading:
        break
      default:
        // The marker gets a line of its own above a block that is not text.
        emit(
          Paragraph(
            content: NSAttributedString(), lineHeight: ramp.bodyLineHeight, font: font,
            indent: inner.indent, isPlaceholder: true), in: inner)
      }
      append(item.blocks, in: inner)
    }
  }

  private func marker(ordered: Bool, number: Int, task: MarkdownTask, font: PlatformFont)
    -> NSAttributedString
  {
    if task != .none, let checkbox = checkbox(checked: task == .checked, font: font) {
      let marked = NSMutableAttributedString(attributedString: checkbox)
      let label = task == .checked ? "Done" : "Not done"
      marked.addAttribute(
        .messageAccessibility, value: MessageAccessibilityMark(.task(label: label)),
        range: NSRange(location: 0, length: marked.length))
      return marked
    }
    let text = ordered ? "\(number)." : "\u{2022}"
    let attributes: [NSAttributedString.Key: Any] = [
      .font: ordered
        ? PlatformFont.monospacedDigitSystemFont(ofSize: ramp.body, weight: ramp.weight(.regular))
        : font,
      .foregroundColor: palette.secondary,
      .messageAccessibility: MessageAccessibilityMark(ordered ? .number(text) : .bullet),
    ]
    return NSAttributedString(string: text, attributes: attributes)
  }

  /// A task's checkbox, as ``MarkdownView`` draws it: the symbol at the body size, centered on
  /// the text.
  private func checkbox(checked: Bool, font: PlatformFont) -> NSAttributedString? {
    guard
      let image = MessageTextPlatform.symbol(
        checked ? "checkmark.square.fill" : "square", size: ramp.body,
        color: checked ? palette.text : palette.secondary,
        description: checked ? "Done" : "Not done")
    else { return nil }
    let attachment = NSTextAttachment()
    attachment.image = image
    let size = image.size
    attachment.bounds = CGRect(
      x: 0, y: ((font.capHeight - size.height) / 2).rounded(), width: size.width,
      height: size.height)
    return NSAttributedString(attachment: attachment)
  }
}

// MARK: Code

nonisolated extension MessageTextBuilder {
  /// A header line the layers and the Copy button sit on, then a paragraph per code line.
  mutating func codeBlock(_ code: String, language: String?, in context: Context) {
    lastBlock += 1
    let block = lastBlock
    hasWideBlocks = true
    chrome[block] = .code(code: code, language: language)
    let label = NSAttributedString(
      string: CodeLanguageName.label(for: language),
      attributes: [.font: palette.sectionFont, .foregroundColor: palette.secondary])
    // Center a line of prose in the header band and account for the rule beneath it.
    let glyphs = palette.codeHeaderBaseline + (-palette.sectionFont.descender).rounded()
    emit(
      Paragraph(
        content: label, lineHeight: glyphs, font: palette.sectionFont,
        indent: context.indent + MessageTextMetrics.medium,
        tailIndent: -Self.codeHeaderControlsWidth, after: Self.codeHeaderHeight + 1 - glyphs,
        mark: MessageBlockMark(block: block, role: .codeHeader, indent: context.indent),
        lineBreak: .byTruncatingTail, spacesUnderGlyphs: false, isPlaceholder: true),
      in: context)
    let font = palette.codeFont
    let colored = palette.highlighted(code, language: language, plain: codeIsPlain)
    let lines = Self.lineRanges(in: colored.string)
    for (index, range) in lines.enumerated() {
      let isLast = index == lines.count - 1
      emit(
        Paragraph(
          content: colored.attributedSubstring(from: range), lineHeight: ramp.codeLineHeight,
          font: font, indent: context.indent + Self.codePadding, tailIndent: -Self.codePadding,
          before: index == 0 ? Self.codePadding : 0, after: isLast ? Self.codePadding : 0,
          mark: MessageBlockMark(
            block: block, role: .codeLine(isLast: isLast), indent: context.indent),
          keepsDefaultTabs: true), in: context)
    }
  }

  /// Each line of `text`, without its line break, in UTF-16 offsets.
  static func lineRanges(in text: String) -> [NSRange] {
    var ranges: [NSRange] = []
    var location = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let length = line.utf16.count
      ranges.append(NSRange(location: location, length: length))
      location += length + 1
    }
    return ranges
  }
}

nonisolated extension MessageTextPalette {
  var codeHeaderBaseline: CGFloat {
    let scale = max(style.scale, 1)
    let top = (MessageTextBuilder.codeHeaderHeight - style.ramp.bodyLineHeight) / 2
    return ((top + sectionFont.pointSize) * scale).rounded() / scale
  }

  /// `code` in the code font, colored as ``CodeHighlightCache`` colors it.
  func highlighted(_ code: String, language: String?, plain: Bool)
    -> NSMutableAttributedString
  {
    let colored = NSMutableAttributedString(
      string: code, attributes: [.font: codeFont, .foregroundColor: text])
    guard !plain, CodeHighlighting.supports(language) else { return colored }
    for span in CodeSpanCache.shared.spans(code, language: language) {
      let range = NSRange(location: span.range.lowerBound, length: span.range.count)
      // A span past the end would raise; the tokenizer's spans stay inside the code.
      guard range.location >= 0, NSMaxRange(range) <= colored.length else { continue }
      colored.addAttribute(.foregroundColor, value: color(span.token), range: range)
    }
    return colored
  }
}

// MARK: Tables

nonisolated extension MessageTextBuilder {
  /// Reserve the toolbar above the table, then put each selectable row on shared tab stops.
  mutating func table(_ table: MarkdownTable, in context: Context) {
    lastBlock += 1
    let block = lastBlock
    chrome[block] = .table(table)
    let padding = MessageTextMetrics.small
    let cellInset = MessageTableColumns.cellInset
    tableToolbar(block, in: context)
    hasWideBlocks = true
    let header = table.header.map {
      inline($0, size: ramp.body, weight: .semibold, color: context.color)
    }
    let rows = table.rows.map { row in
      row.map { inline($0, size: ramp.body, color: context.color) }
    }
    let all = [header] + rows
    let columns = MessageTableColumns(
      widths: MessageTableColumns.widths(of: all), alignments: table.alignments,
      indent: context.indent + cellInset)
    let tab = NSAttributedString(string: "\t", attributes: [.font: palette.font(size: ramp.body)])
    for (index, cells) in all.enumerated() {
      let isHeader = index == 0
      let isLast = index == all.count - 1
      let content = NSMutableAttributedString()
      for (column, cell) in cells.enumerated() {
        if column > 0 || columns.leadsWithTab { content.append(tab) }
        content.append(cell)
      }
      let rule: CGFloat = isLast ? 0 : 1
      let role = MessageBlockMark.Role.tableRow(
        isHeader: isHeader, isLast: isLast, width: columns.width + 2 * cellInset)
      emit(
        Paragraph(
          content: content, lineHeight: ramp.bodyLineHeight,
          font: palette.font(size: ramp.body, weight: isHeader ? .semibold : .regular),
          indent: context.indent + cellInset, before: MessageTextMetrics.tableRowPadding,
          after: MessageTextMetrics.tableRowPadding + rule
            + (isLast ? padding : 0),
          tabs: columns.tabs,
          mark: MessageBlockMark(
            block: block, role: role, indent: context.indent, tableColumns: columns),
          lineBreak: .byClipping), in: context)
    }
  }
  private mutating func tableToolbar(_ block: Int, in context: Context) {
    let padding = MessageTextMetrics.small
    let font = palette.font(size: ramp.body)
    emit(
      Paragraph(
        content: space(font),
        lineHeight: MessageTextMetrics.tableControlsHeight + padding,
        font: font,
        indent: context.indent, after: padding,
        mark: MessageBlockMark(
          block: block,
          role: .tableToolbar(palette.style.tableColors, rightToLeft: palette.style.isRightToLeft),
          indent: context.indent),
        spacesUnderGlyphs: false, isPlaceholder: true),
      in: context)
  }

}

/// Column widths and spacing shared by the selectable grid and the text renderer.
nonisolated struct MessageTableColumns {
  static let minimum: CGFloat = 40
  static let maximum: CGFloat = 360
  static let cellInset = MessageTextMetrics.small + MessageTextMetrics.large
  static let spacing = 2 * MessageTextMetrics.large
  /// The widest table drawn as text; a wider one stays a grid that scrolls sideways.
  static let widest: CGFloat = 600

  /// A tab stop per column but a leading first one, which starts at the paragraph's edge.
  let tabs: [NSTextTab]
  /// The first column is centered or trailing, so a row starts with a tab to it.
  let leadsWithTab: Bool
  /// All columns and their gaps.
  let width: CGFloat

  private let widths: [CGFloat]
  private let alignments: [MarkdownAlignment]
  private let indent: CGFloat

  init(widths: [CGFloat], alignments: [MarkdownAlignment], indent: CGFloat) {
    self.widths = widths
    self.alignments = alignments
    self.indent = indent
    var tabs: [NSTextTab] = []
    var start = indent
    for (column, width) in widths.enumerated() {
      let alignment = column < alignments.count ? alignments[column] : .leading
      switch alignment {
      case .leading: tabs.append(NSTextTab(textAlignment: .left, location: start))
      case .center: tabs.append(NSTextTab(textAlignment: .center, location: start + width / 2))
      case .trailing: tabs.append(NSTextTab(textAlignment: .right, location: start + width))
      }
      start += width + Self.spacing
    }
    leadsWithTab = alignments.first.map { $0 != .leading } ?? false
    if !leadsWithTab, !tabs.isEmpty { tabs.removeFirst() }
    self.tabs = tabs
    width = Self.totalWidth(for: widths)
  }

  /// Share a wide grid's space between its columns, keeping each cell wide enough for its text.
  func tabs(filling lineWidth: CGFloat) -> [NSTextTab] {
    let available = lineWidth - indent - Self.cellInset
    guard available > width else { return tabs }
    let fitted = Self.fittedWidths(widths, filling: available)
    return Self(widths: fitted, alignments: alignments, indent: indent).tabs
  }

  /// The grid width includes the gaps between columns and excludes the outside padding.
  static func fittedWidths(_ widths: [CGFloat], filling available: CGFloat) -> [CGFloat] {
    guard !widths.isEmpty, available > totalWidth(for: widths) else { return widths }
    var remaining = available - CGFloat(widths.count - 1) * spacing
    var count = widths.count
    var share = remaining / CGFloat(count)
    for minimum in widths.sorted(by: >) where minimum > share {
      remaining -= minimum
      count -= 1
      share = remaining / CGFloat(count)
    }
    return widths.map { max($0, share) }
  }

  static func totalWidth(for widths: [CGFloat]) -> CGFloat {
    widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * spacing
  }

  static func widths(of rows: [[NSAttributedString]]) -> [CGFloat] {
    naturalWidths(of: rows).map { min($0, maximum) }
  }

  private static func naturalWidths(of rows: [[NSAttributedString]]) -> [CGFloat] {
    var widths: [CGFloat] = []
    for row in rows {
      for (column, cell) in row.enumerated() {
        let width = max(minimum, cell.size().width.rounded(.up))
        if column < widths.count {
          widths[column] = max(widths[column], width)
        } else {
          widths.append(width)
        }
      }
    }
    return widths
  }

  /// Report the width including padding only when the entire table can draw as text.
  static func fits(
    _ table: MarkdownTable, ramp: TypeRamp, reportWidth: (CGFloat) -> Void = { _ in }
  ) -> Bool {
    let regular = PlatformFont.systemFont(ofSize: ramp.body, weight: ramp.weight(.regular))
    let bold = PlatformFont.systemFont(ofSize: ramp.body, weight: ramp.weight(.semibold))
    func plain(_ cell: AttributedString, _ font: PlatformFont) -> NSAttributedString {
      NSAttributedString(string: String(cell.characters), attributes: [.font: font])
    }
    let rows =
      [table.header.map { plain($0, bold) }]
      + table.rows.map { $0.map { plain($0, regular) } }
    let widths = naturalWidths(of: rows)
    let width = totalWidth(for: widths)
    guard width <= widest, widths.allSatisfy({ $0 <= maximum }) else { return false }
    reportWidth(width + 2 * cellInset)
    return true
  }
}
