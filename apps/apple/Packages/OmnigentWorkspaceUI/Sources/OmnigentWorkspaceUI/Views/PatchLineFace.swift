import CoreText
import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Source, glyphs and geometry for a code line on either side of a patch.
enum PatchLineFace: Equatable {
  case unified(DiffLine, compact: Bool)
  case side(SplitCell?)

  private var text: String {
    switch self {
    case .unified(let line, _): line.text
    case .side(let cell): cell?.text ?? ""
    }
  }

  var kind: DiffLineKind? {
    switch self {
    case .unified(let line, _): line.kind
    case .side(let cell): cell?.kind
    }
  }

  var codeOffset: CGFloat {
    switch self {
    case .unified(_, let compact):
      Self.unifiedCodeOffset(compact: compact)
    case .side: DiffGutter.width + 8
    }
  }

  static func unifiedCodeOffset(compact: Bool) -> CGFloat {
    (compact ? DiffGutter.compactWidth + 4 : 2 * (DiffGutter.width + 4)) + 16
  }

  var missingNewline: Bool {
    if case .unified(let line, _) = self { return line.missingNewline }
    return false
  }

  func size(_ proposal: ProposedViewSize, natural: CGFloat) -> CGSize {
    let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? natural
    let width =
      switch self {
      case .unified: max(natural, proposed)
      case .side: proposed
      }
    return CGSize(width: width, height: WorkspaceTheme.lineHeight)
  }

  func attributedSource(highlight: Range<Int>?, font: PlatformFont, scheme: ColorScheme)
    -> NSAttributedString
  {
    let text = DiffText.display(self.text)
    #if os(macOS)
      let foreground = NSColor.labelColor
    #else
      let foreground = UIColor.label
    #endif
    let result = NSMutableAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: foreground])
    let mark: (Range<String.Index>?, Color)?
    if let highlight {
      mark = (DiffText.match(highlight, in: text), WorkspaceTheme.matchBackground(scheme))
    } else if case .side(let cell?) = self {
      mark = (cell.changedRange(in: text), WorkspaceTheme.spanBackground(cell.kind, scheme))
    } else {
      mark = nil
    }
    if let mark, let range = mark.0 {
      #if os(macOS)
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
      #else
        let descriptor = font.fontDescriptor
        let bold =
          descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitBold))
          .map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
      #endif
      result.addAttributes(
        [.backgroundColor: PlatformColor(mark.1), .font: bold], range: NSRange(range, in: text))
    }
    return result
  }

  private var gutterWidth: CGFloat {
    switch self {
    case .unified: codeOffset - 16
    case .side: codeOffset
    }
  }

  func gutterRect(in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    CGRect(
      x: rightToLeft ? bounds.width - gutterWidth : 0, y: 0, width: gutterWidth,
      height: bounds.height)
  }

  func drawGutter(in bounds: CGRect, rightToLeft: Bool, body: PlatformFont, gutter: PlatformFont) {
    #if os(macOS)
      let numberColor = NSColor.tertiaryLabelColor
    #else
      let numberColor = UIColor.tertiaryLabel
    #endif
    func draw(_ text: String, trailing: CGFloat, font: PlatformFont, color: PlatformColor) {
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
      let size = text.size(withAttributes: attributes)
      text.draw(
        at: CGPoint(
          x: rightToLeft ? bounds.width - trailing : trailing - size.width,
          y: floor((bounds.height - size.height) / 2)), withAttributes: attributes)
    }
    switch self {
    case .unified(let value, let compact):
      let width = compact ? DiffGutter.compactWidth : DiffGutter.width
      for (index, number) in DiffGutter.numbers(value, compact: compact).enumerated() {
        if let number {
          draw(
            String(number), trailing: CGFloat(index) * (width + 4) + width, font: gutter,
            color: numberColor)
        }
      }
      if value.kind != .context {
        draw(
          value.kind == .added ? "+" : "-", trailing: gutterWidth + 12, font: body,
          color: value.kind == .added ? .systemGreen : .systemRed)
      }
    case .side(let cell):
      if let cell {
        draw(String(cell.number), trailing: DiffGutter.width, font: gutter, color: numberColor)
      }
    }
  }
}

/// The horizontal scroll extent follows the selected code font, including tabs and composed text.
nonisolated struct PatchLineMeasure {
  let font: PlatformFont
  private let advance: CGFloat?

  init(font: PlatformFont) {
    self.font = font
    #if os(macOS)
      let monospaced = font.isFixedPitch
    #else
      let monospaced = font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
    #endif
    advance = monospaced ? "0".size(withAttributes: [.font: font]).width : nil
  }

  func width(of line: DiffLine) -> CGFloat {
    ceil(width(of: DiffText.display(line.text))) + (line.missingNewline ? 16 : 0)
  }

  @MainActor func width(of line: DiffLine, highlight: Range<Int>?) -> CGFloat {
    guard let highlight else { return width(of: line) }
    let marked = PatchLineFace.unified(line, compact: false)
      .attributedSource(highlight: highlight, font: font, scheme: .light)
    return ceil(marked.size().width) + (line.missingNewline ? 16 : 0)
  }

  func width(of text: String) -> CGFloat {
    if let advance, text.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) {
      return CGFloat(text.utf8.count) * advance
    }
    if text.rangeOfCharacter(from: .newlines) == nil {
      let value = NSAttributedString(string: text, attributes: [.font: font])
      // Only the advance is needed for horizontal scrolling.
      return CTLineGetTypographicBounds(
        CTLineCreateWithAttributedString(value), nil, nil, nil)
    }
    return text.size(withAttributes: [.font: font]).width
  }
}
