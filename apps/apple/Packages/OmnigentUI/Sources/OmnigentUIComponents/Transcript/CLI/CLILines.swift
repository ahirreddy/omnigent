import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Builds one colored terminal line from parts.
nonisolated struct CLILineText: Hashable, Sendable {
  struct Part: Hashable, Sendable {
    var text: String
    var color: SRGB?
    var bold: Bool
    /// Text that brings its own colors (highlighted code), drawn as it is.
    var styled: AttributedString?
    /// The text is a shell command, highlighted as one.
    var isShell = false
  }

  var parts: [Part] = []

  mutating func append(_ text: String, _ color: SRGB? = nil, bold: Bool = false) {
    parts.append(Part(text: text, color: color, bold: bold))
  }

  /// Appends text that is already colored.
  mutating func append(styled: AttributedString) {
    parts.append(
      Part(text: String(styled.characters), color: nil, bold: false, styled: styled))
  }

  /// Appends a shell command, highlighted as the Codex CLI colors one.
  @MainActor
  mutating func append(shell text: String, _ palette: CLIPalette) {
    parts.append(
      Part(
        text: text, color: nil, bold: false, styled: CLIShell.highlighted(text, palette),
        isShell: true))
  }

  var attributed: AttributedString {
    var result = AttributedString()
    for part in parts {
      var piece = part.styled ?? AttributedString(part.text)
      if let color = part.color { piece.foregroundColor = color.color }
      if part.bold { piece.inlinePresentationIntent = .stronglyEmphasized }
      result.append(piece)
    }
    return result
  }

  var plain: String { parts.map(\.text).joined() }
}

extension NativeViewContext {
  var cliTextStyle: CLITextStyle {
    CLITextStyle(
      points: CLIFontSize(self).points, scale: max(1, displayScale), palette: cliPalette,
      promptCommands: promptCommands, commandTint: SRGB(controlAccent))
  }

  func cliLine(_ line: CLILineText, lines: Int = 0) -> NativeView {
    let label = contentLabel(
      "", font: cliFont(), color: cliPalette.body.color, lines: lines, selectable: true)
    let text = CLITextBuilder(style: cliTextStyle).text(line)
    #if os(macOS)
      label.attributedStringValue = text
    #else
      label.attributedText = text
    #endif
    return label
  }

  func cliMarker(_ glyph: String, color: SRGB, live: Bool = false) -> NativeView {
    if live {
      return LoopingIndicator(
        shape: .glyph(glyph, size: CLIFontSize(self).points),
        motion: .fade(low: 0.25, duration: 0.6), color: .system(color.color)
      ).makeView(in: self)
    }
    return contentLabel(glyph, font: cliFont(), color: color.color, lines: 1)
  }
}

/// Keep the text's full proposed width. Its marker occupies the transcript's reserved gutter.
final class CLIMarkedContent: NativeSlot {
  let marker: NativeView
  let width: CGFloat

  init(_ content: NativeView, marker: NativeView, in context: NativeViewContext) {
    self.marker = marker
    width = CLIFontSize(context).character * CGFloat(CLIMetrics.markerColumns)
    super.init(frame: .zero)
    self.content = content
    #if os(macOS)
      clipsToBounds = false
      marker.setAccessibilityElement(false)
    #else
      marker.isAccessibilityElement = false
    #endif
    addSubview(marker)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let size = marker.contentSizeThatFits(width: width)
    marker.place(
      in: CGRect(
        x: isLayoutRightToLeft ? rect.maxX : rect.minX - width, y: rect.minY,
        width: min(width, size.width), height: size.height))
  }
}

struct CLIBulletLine {
  let line: CLILineText
  var marker: SRGB?
  var isLive = false
  var glyph = CLIBullet.glyph
  var spokenPrefix = ""

  func makeView(in context: NativeViewContext) -> NativeView {
    let mark = context.cliMarker(glyph, color: marker ?? context.cliPalette.bullet, live: isLive)
    let block = CLIMarkedContent(context.cliLine(line), marker: mark, in: context)
    block.describeContent(spokenPrefix + line.plain)
    return block
  }
}

nonisolated enum CLIBullet {
  static let glyph = "\u{2022}"
  /// An error's marker.
  static let error = "\u{25A0}"
  /// A failed edit's marker.
  static let failed = "\u{2718}"
}

struct CLIOutputTree {
  let text: String
  var color: KeyPath<CLIPalette, SRGB> = \.dim
  /// How many lines show while `showsAll` is off.
  let limit: Int
  @NativeValue var showsAll: Bool
  nonisolated static func more(_ hidden: Int) -> String {
    "\u{2026} +\(hidden) \(hidden == 1 ? "line" : "lines")"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { showsAll },
      render: { expanded in
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let isCut = !expanded && lines.count > limit
        let shown = isCut ? lines.prefix(limit).joined(separator: "\n") : text
        let size = CLIFontSize(context)
        let stack = NativeStack(spacing: size.lineSpacing)
        let row = NativeStack(.horizontal, alignment: .start)
        row.append(
          contentLabel("└ ", font: context.cliFont(), color: context.cliPalette.dim.color),
          fixed: size.character * 2)
        row.append(
          CLISourceText(text: shown, tintsMarkdown: false, color: color).makeView(in: context),
          share: 1)
        stack.append(row)
        if isCut {
          let button = ContentAction(Self.more(lines.count - limit), in: context) {
            showsAll = true
          }
          stack.append(
            NativeStack(
              insets: .init(leading: size.character * 2), alignment: .start, views: [button]))
        }
        return stack
      })
  }
}

struct CLIDetailText {
  let text: String
  var color: KeyPath<CLIPalette, SRGB> = \.dim
  var maxLines = 40

  func makeView(in context: NativeViewContext) -> NativeView {
    let choice = RowDisclosure(context)
    return CLIOutputTree(
      text: text, color: color, limit: maxLines,
      showsAll: choice.binding("cli-detail-\(text.hashValue)")
    ).makeView(in: context)
  }
}
