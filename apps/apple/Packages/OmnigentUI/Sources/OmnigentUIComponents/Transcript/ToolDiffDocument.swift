import CoreText
import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A selectable diff whose native text view and measurement use the same glyphs.
final class ToolDiffDocument {
  let storage = NSTextStorage()
  let container = NSTextContainer(size: .zero)
  private let layout = ToolDiffLayoutManager()
  private var lines: ArraySlice<DiffSummary.Line> = []
  private var appearance: Appearance?
  private var size: CGSize?
  private var measuredWidth: CGFloat?

  private struct Appearance: Equatable {
    let font: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    let added: PlatformColor
    let removed: PlatformColor

    init(_ font: Font, in environment: EnvironmentValues) {
      self.font = font.resolve(in: environment.fontResolutionContext).ctFont as PlatformFont
      primary = PlatformColor(ThemeColor.primary.resolve(in: environment))
      secondary = PlatformColor(ThemeColor.secondary.resolve(in: environment))
      added = PlatformColor(ThemeColor.diffAdded.resolve(in: environment))
      removed = PlatformColor(ThemeColor.diffRemoved.resolve(in: environment))
    }
  }

  init() {
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    container.heightTracksTextView = false
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
  }

  @discardableResult
  func show(
    _ next: ArraySlice<DiffSummary.Line>, font: Font, in environment: EnvironmentValues,
    selection: NSRange? = nil, restoreSelection: ((NSRange) -> Void)? = nil
  ) -> Bool {
    let style = Appearance(font, in: environment)
    guard appearance != style || lines != next else { return false }
    let result = NSMutableAttributedString()
    let addedFill = style.added.withAlphaComponent(0.1)
    let removedFill = style.removed.withAlphaComponent(0.1)
    for index in next.indices {
      let line = next[index]
      let foreground: PlatformColor
      let fill: PlatformColor?
      switch line.kind {
      case .added: (foreground, fill) = (style.added, addedFill)
      case .removed: (foreground, fill) = (style.removed, removedFill)
      case .header: (foreground, fill) = (style.secondary, nil)
      case .context: (foreground, fill) = (style.primary, nil)
      }
      var attributes: [NSAttributedString.Key: Any] = [
        .font: style.font, .foregroundColor: foreground,
      ]
      attributes[ToolDiffLayoutManager.fillKey] = fill
      let text = index == next.endIndex - 1 ? line.text : line.text + "\n"
      result.append(NSAttributedString(string: text, attributes: attributes))
    }
    let selected = selection.flatMap(selectedString)
    storage.setAttributedString(result)
    if let selected, let selection {
      let restored =
        selectedString(in: selection) == selected
        ? selection : NSRange(location: min(selection.location, storage.length), length: 0)
      restoreSelection?(restored)
    }
    lines = next
    appearance = style
    size = nil
    return true
  }

  private func selectedString(in range: NSRange) -> String? {
    guard range.length > 0, range.location != NSNotFound, NSMaxRange(range) <= storage.length
    else { return nil }
    return storage.attributedSubstring(from: range).string
  }

  /// The glyph area, excluding the text view's insets. A nil width keeps lines unwrapped.
  func measure(wrappingAt width: CGFloat?) -> CGSize {
    let width = width.flatMap { $0.isFinite ? max(1, $0) : nil }
    if let size, measuredWidth == width { return size }
    measuredWidth = width
    let dimensions = CGSize(
      width: width ?? CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    if container.size != dimensions { container.size = dimensions }
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    var height = used.maxY
    if !lines.isEmpty && lines.last?.text.isEmpty == true {
      height = max(height, layout.extraLineFragmentRect.maxY)
      if height == 0, let appearance {
        #if os(macOS)
          height = layout.defaultLineHeight(for: appearance.font)
        #else
          height = appearance.font.lineHeight
        #endif
      }
    }
    let answer = CGSize(width: width ?? ceil(used.maxX), height: lines.isEmpty ? 0 : ceil(height))
    size = answer
    return answer
  }

  #if os(macOS)
    func setDrawingWidth(_ width: CGFloat, horizontalInset: CGFloat) {
      layout.drawingWidth = width
      layout.horizontalInset = horizontalInset
    }
  #else
    func enumerateFills(in rect: CGRect, _ visit: @escaping (CGRect, PlatformColor) -> Void) {
      let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
      layout.enumerateFills(for: glyphs, visit)
    }
  #endif
}

private nonisolated final class ToolDiffLayoutManager: NSLayoutManager {
  static let fillKey = NSAttributedString.Key("OmnigentDiffLineFill")

  func enumerateFills(for glyphs: NSRange, _ visit: @escaping (CGRect, PlatformColor) -> Void) {
    guard let storage = unsafe textStorage else { return }
    unsafe enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
      guard range.length > 0, range.location != NSNotFound else { return }
      let index = self.characterIndexForGlyph(at: range.location)
      guard index < storage.length,
        let fill = unsafe storage.attribute(Self.fillKey, at: index, effectiveRange: nil)
          as? PlatformColor
      else { return }
      visit(rect, fill)
    }
  }

  #if os(macOS)
    var drawingWidth: CGFloat = 0
    var horizontalInset: CGFloat = 0

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
      if drawingWidth > 0 {
        enumerateFills(for: glyphsToShow) { rect, fill in
          fill.setFill()
          let band = CGRect(
            x: origin.x - self.horizontalInset, y: origin.y + rect.minY,
            width: self.drawingWidth, height: rect.height)
          NSBezierPath(rect: band).fill()
        }
      }
      super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
  #endif
}
