import Foundation
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a CLI text draws beside its text, in its own coordinates: table rules and a prompt
/// quote's bar, and columns of markers (a quote's `>`s).
nonisolated enum CLITextDecoration: Equatable, Sendable {
  /// A rectangle filled with a color.
  case fill(CGRect, SRGB, opacity: Double)
  /// `glyph` on each line from the rectangle's top, on the text's pitch, cut off at its bottom.
  case markers(String, CGRect, SRGB)
  /// Where the reader acts on something, by id: a tool call, or "… +N lines" (``morePrefix``).
  case region(CGRect, String)

  /// The start of a region's id that opens what it names.
  static let morePrefix = "more:"
}

/// A table wider than its CLI text, which SwiftUI scrolls sideways (``CLITableView``): its rows,
/// laid out but unseen in the text, are drawn by a copy that scrolls, with their rules.
nonisolated struct CLITextOverflow: @unchecked Sendable {
  /// From the table's first line, at its leading edge, across the rest of the text's width.
  var frame: CGRect
  /// The rows, never wrapping, their leading edge at the frame's.
  var text: NSAttributedString
  /// The table's width past its leading edge.
  var contentWidth: CGFloat
  /// The rules under the rows, in the frame's coordinates.
  var rules: [CLITextDecoration]
}

/// A CLI block's text laid out at one width as SwiftUI lays its views out, built once and shared
/// by the views that show it: its text as a message document (``MessageTextDocument``, which a
/// raster or a live text view draws), SwiftUI's height for it and what it draws beside its text.
nonisolated final class CLITextDocument: @unchecked Sendable {
  let text: MessageTextDocument
  let width: CGFloat
  let height: CGFloat
  /// The width at which all lines fit naturally and the document can follow a changing column.
  let unwrappedWidth: CGFloat?
  let decorations: [CLITextDecoration]
  /// Tables wider than the text, which scroll sideways.
  let overflows: [CLITextOverflow]
  /// What each region reads as, by its id (``CLITextBuild/labels``).
  let regionLabels: [String: String]

  init(
    text: MessageTextDocument, width: CGFloat, height: CGFloat,
    unwrappedWidth: CGFloat?, decorations: [CLITextDecoration], overflows: [CLITextOverflow] = [],
    regionLabels: [String: String] = [:]
  ) {
    self.text = text
    self.width = width
    self.height = height
    self.unwrappedWidth = unwrappedWidth
    self.decorations = decorations
    self.overflows = overflows
    self.regionLabels = regionLabels
  }

  /// Builds `spec` in `style` and lays it out `width` wide.
  static func make(
    _ spec: CLITextSpec, style: CLITextStyle, width: CGFloat, palette: MessageTextPalette
  ) -> CLITextDocument {
    let build = CLITextBuilder.build(spec, style: style)
    let laidOut = CLITextLayout.layOut(build, width: width, metrics: style.metrics)
    let document = MessageTextDocument(
      text: laidOut.text, palette: palette, chrome: [:], hasWideBlocks: false,
      topInset: laidOut.topInset)
    return CLITextDocument(
      text: document, width: width, height: laidOut.height, unwrappedWidth: laidOut.unwrappedWidth,
      decorations: laidOut.decorations,
      overflows: laidOut.overflows, regionLabels: build.labels)
  }
}

/// Which CLI text a document lays out, in which style, at which width.
nonisolated struct CLITextKey: Hashable, Sendable {
  var spec: CLITextSpec
  var style: CLITextStyle
  var width: CGFloat
}

/// Built CLI documents, shared by the cells and the prewarm that builds them off the main actor.
nonisolated final class CLITextDocuments: Sendable {
  static let shared = CLITextDocuments(limit: 1024)

  private struct State {
    var entries: BoundedCache<CLITextKey, CLITextDocument>
    /// The style the last document was asked for in.
    var style: CLITextStyle?
  }

  private let state: Mutex<State>

  init(limit: Int) {
    state = Mutex(State(entries: BoundedCache(limit: limit)))
  }

  /// The document built for `key`, if one was.
  func cached(_ key: CLITextKey) -> CLITextDocument? {
    state.withLock { $0.entries.cached(key) }
  }

  /// The document for `key`, built now on a miss. A new style lets the old one's go.
  func document(for key: CLITextKey, palette: MessageTextPalette) -> CLITextDocument {
    if let cached = cached(key) { return cached }
    let built = CLITextDocument.make(key.spec, style: key.style, width: key.width, palette: palette)
    store(built, for: key)
    return cached(key) ?? built
  }

  func store(_ document: CLITextDocument, for key: CLITextKey) {
    state.withLock { state in
      if let style = state.style, style != key.style {
        state.entries.removeAll { kept, _ in kept.style != key.style }
      }
      state.style = key.style
      state.entries.store(document, for: key)
    }
  }

  /// Documents kept, for tests.
  var count: Int { state.withLock { $0.entries.count } }
}

/// Lays a CLI build out as SwiftUI lays its texts out: each text's lines on SwiftUI's pitch, its
/// height rounded up to the pixel as SwiftUI rounds a `Text`'s, and the gaps of the stacks
/// around it. TextKit lays the text out once to count each text's lines; the spacing above each
/// text then puts it where SwiftUI's stacks put it.
nonisolated enum CLITextLayout {
  struct LaidOut {
    /// The text with each text's spacing set.
    var text: NSAttributedString
    /// The space above the first text.
    var topInset: CGFloat
    var height: CGFloat
    var decorations: [CLITextDecoration]
    var overflows: [CLITextOverflow] = []
    /// Each text's top and its lines, for tests.
    var tops: [CGFloat]
    var lines: [Int]
    var unwrappedWidth: CGFloat?
  }

  static func layOut(_ build: CLITextBuild, width: CGFloat, metrics: CLITextMetrics) -> LaidOut {
    let (lines, naturalWidth) = measureLines(build, width: width)
    var geometry = Geometry(units: build.units, lines: lines, metrics: metrics, width: width)
    let height = geometry.place(build.root, at: 0)
    let text = NSMutableAttributedString(attributedString: build.text)
    for index in build.units.indices.dropFirst() {
      let unit = build.units[index]
      let previous = geometry.tops[index - 1] + CGFloat(lines[index - 1]) * metrics.pitch
      let spacing = max(0, geometry.tops[index] - previous)
      let paragraph = text.paragraph(startingAt: unit.range.location)
      // Nothing reads the effective range back.
      guard
        let style = unsafe text.attribute(
          .paragraphStyle, at: unit.range.location, effectiveRange: nil) as? NSParagraphStyle,
        let spaced = style.mutableCopy() as? NSMutableParagraphStyle
      else { continue }
      spaced.paragraphSpacingBefore = spacing
      text.addAttribute(.paragraphStyle, value: spaced, range: paragraph)
    }
    let overflows = geometry.wideTables.map { hide($0, units: build.units, in: text) }
    return LaidOut(
      text: text, topInset: geometry.tops.first ?? 0, height: height,
      decorations: geometry.decorations, overflows: overflows, tops: geometry.tops,
      lines: lines, unwrappedWidth: naturalWidth)
  }

  /// A wide table's rows, copied for the view that scrolls them and left unseen in `text`, where
  /// they keep their lines.
  private static func hide(
    _ table: WideTable, units: [CLITextUnit], in text: NSMutableAttributedString
  ) -> CLITextOverflow {
    let start = units[table.rows.lowerBound].range.location
    let end = min(NSMaxRange(units[table.rows.upperBound - 1].range), text.length)
    let range = NSRange(location: start, length: max(0, end - start))
    let copy = text.overflowText(in: range, indent: table.frame.minX)
    text.addAttribute(.foregroundColor, value: PlatformColor.clear, range: range)
    for key: NSAttributedString.Key in [
      .link, .backgroundColor, .underlineStyle, .strikethroughStyle,
    ] {
      text.removeAttribute(key, range: range)
    }
    return CLITextOverflow(
      frame: table.frame, text: copy, contentWidth: table.contentWidth, rules: table.rules)
  }

  /// Counts lines and measures the natural width when this simple stack has no soft wraps.
  private static func measureLines(_ build: CLITextBuild, width: CGFloat) -> ([Int], CGFloat?) {
    var lines = [Int](repeating: 0, count: build.units.count)
    guard !build.units.isEmpty else { return (lines, nil) }
    var naturalWidth: CGFloat?
    #if os(macOS)
      naturalWidth = build.root.followsTextWidth ? 0 : nil
    #endif
    let storage = NSTextContentStorage()
    let manager = NSTextLayoutManager()
    storage.addTextLayoutManager(manager)
    let container = NSTextContainer(size: CGSize(width: width, height: 10_000_000))
    container.lineFragmentPadding = 0
    manager.textContainer = container
    storage.textStorage?.setAttributedString(build.text)
    let start = manager.documentRange.location
    var unit = 0
    _ = manager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
      let offset = storage.offset(from: start, to: fragment.rangeInElement.location)
      while unit + 1 < build.units.count, build.units[unit + 1].range.location <= offset {
        unit += 1
      }
      let fragments = fragment.textLineFragments
      lines[unit] += max(1, fragments.count)
      if let previous = naturalWidth {
        if fragments.count == 1, let line = fragments.first {
          naturalWidth = max(
            previous, fragment.layoutFragmentFrame.minX + line.typographicBounds.maxX)
        } else {
          naturalWidth = nil
        }
      }
      return true
    }
    // Tabs, bidi text and trailing whitespace can position glyphs using the offered width.
    guard let naturalWidth, naturalWidth < width,
      build.text.string.utf8.allSatisfy({ $0 == 10 || (32..<127).contains($0) }),
      !build.text.string.split(separator: "\n", omittingEmptySubsequences: false).contains(where: {
        $0.last == " "
      })
    else { return (lines, nil) }
    return (lines, ceil(naturalWidth) + 1)
  }

  /// SwiftUI's frames for a build's texts: where each text's first line starts, and what is
  /// drawn beside them.
  /// A table wider than the text: its rows' units, where it is, how wide, and its rules.
  private struct WideTable {
    var rows: Range<Int>
    var frame: CGRect
    var contentWidth: CGFloat
    var rules: [CLITextDecoration]
  }

  private struct Geometry {
    let units: [CLITextUnit]
    let lines: [Int]
    let metrics: CLITextMetrics
    /// The width the text lays out at, which regions and bands span.
    let width: CGFloat
    var tops: [CGFloat]
    var decorations: [CLITextDecoration] = []
    /// Tables wider than the text, which scroll sideways.
    var wideTables: [WideTable] = []

    init(units: [CLITextUnit], lines: [Int], metrics: CLITextMetrics, width: CGFloat) {
      self.units = units
      self.lines = lines
      self.metrics = metrics
      self.width = width
      tops = [CGFloat](repeating: 0, count: units.count)
    }

    /// A node's height, as SwiftUI sizes it.
    func height(of node: CLITextNode) -> CGFloat {
      switch node {
      case .text(let index):
        let unit = units[index]
        return unit.padTop + metrics.textHeight(lines: lines[index]) + unit.padBottom
      case .stack(let items):
        return items.reduce(0) { $0 + $1.gap + height(of: $1.node) }
      case .list(let items, let compact, let loose, let threshold):
        let heights = items.map(height(of:))
        let gap = heights.contains { $0 > threshold } ? loose : compact
        return heights.reduce(0, +) + gap * CGFloat(max(0, heights.count - 1))
      case .quote(let content, _, _), .bar(let content, _, _), .marked(let content, _, _),
        .region(let content, _), .background(let content, _, _, _):
        return height(of: content)
      case .table(let rows, _, _, _):
        return rows.reduce(0) { $0 + height(of: .text($1)) }
      }
    }

    /// Places `node` at `top`, recording its texts' tops and its decorations.
    /// - Returns: Its height.
    mutating func place(_ node: CLITextNode, at top: CGFloat) -> CGFloat {
      switch node {
      case .text(let index):
        tops[index] = top + units[index].padTop
        return height(of: node)
      case .stack(let items):
        var bottom = top
        for item in items {
          bottom += item.gap
          bottom += place(item.node, at: bottom)
        }
        return bottom - top
      case .list(let items, let compact, let loose, let threshold):
        let heights = items.map(height(of:))
        let gap = heights.contains { $0 > threshold } ? loose : compact
        var bottom = top
        for (index, item) in items.enumerated() {
          if index > 0 { bottom += gap }
          bottom += place(item, at: bottom)
        }
        return bottom - top
      case .quote(let content, let markerX, let color):
        let height = place(content, at: top)
        decorations.append(
          .markers(
            ">", CGRect(x: markerX, y: top, width: metrics.character * 2, height: height), color))
        return height
      case .bar(let content, let leading, let color):
        let height = place(content, at: top)
        decorations.append(
          .fill(CGRect(x: leading, y: top, width: 2, height: height), color, opacity: 0.6))
        return height
      case .table(let rows, let rules, let columns, let color):
        placeTable(rows: rows, rules: rules, columns: columns, color: color, at: top)
        return height(of: node)
      case .marked, .region, .background:
        return placeMarked(node, at: top)
      }
    }

    /// Places a node with something beside it: a marker in the gutter, a region, a band.
    private mutating func placeMarked(_ node: CLITextNode, at top: CGFloat) -> CGFloat {
      switch node {
      case .marked(let content, let glyph, let color):
        let markers = metrics.character * 2
        decorations.append(
          .markers(
            glyph, CGRect(x: -markers, y: top, width: markers, height: metrics.lineHeight),
            color))
        return place(content, at: top)
      case .region(let content, let id):
        let height = place(content, at: top)
        decorations.append(.region(CGRect(x: 0, y: top, width: width, height: height), id))
        return height
      case .background(let content, let leading, let color, let opacity):
        let height = height(of: content)
        decorations.append(
          .fill(
            CGRect(x: leading, y: top, width: max(0, width - leading), height: height), color,
            opacity: opacity))
        return place(content, at: top)
      default:
        return place(node, at: top)
      }
    }

    /// Places a table's rows and the rules under them. A table wider than the text sits on the
    /// pixel, as its scroll view does, and keeps its rules for the copy that scrolls it
    /// sideways; what follows it doesn't move.
    private mutating func placeTable(
      rows: [Int], rules: [CGFloat], columns: [CLITextColumn], color: SRGB, at top: CGFloat
    ) {
      let leading = columns.first?.leading ?? 0
      let trailing = columns.last.map { $0.leading + $0.width } ?? 0
      var bottom = trailing > width + 0.5 ? metrics.rounded(top) : top
      var fills: [CLITextDecoration] = []
      for (index, row) in rows.enumerated() {
        bottom += place(.text(row), at: bottom)
        let rule = index < rules.count ? rules[index] : 0
        guard rule > 0 else { continue }
        for column in columns {
          fills.append(
            .fill(
              CGRect(x: column.leading, y: bottom - rule, width: column.width, height: rule),
              color, opacity: 1))
        }
      }
      // Rows are consecutive units: a table's rows are its own texts, in order.
      guard trailing > width + 0.5, let first = rows.first, let last = rows.last,
        last - first + 1 == rows.count
      else {
        decorations += fills
        return
      }
      let textTop = tops[first]
      wideTables.append(
        WideTable(
          rows: first..<(last + 1),
          frame: CGRect(
            x: leading, y: textTop, width: max(0, width - leading), height: bottom - textTop),
          contentWidth: trailing - leading,
          rules: fills.map { fill in
            guard case .fill(let rect, let color, let opacity) = fill else { return fill }
            return .fill(rect.offsetBy(dx: -leading, dy: -textTop), color, opacity: opacity)
          }))
    }
  }
}
