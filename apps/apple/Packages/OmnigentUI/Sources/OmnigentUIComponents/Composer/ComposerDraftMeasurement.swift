#if os(macOS) || os(iOS)
  import CoreText
  import Foundation
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  final class ComposerDraftMeasurement {
    private var framesetter: CTFramesetter?
    private var length = 0
    private var previousFont: PlatformFont?
    private var leading: CGFloat = 0
    private var previousDraft: String?

    func size(
      of draft: String, proposedWidth: CGFloat?, style: ComposerDraftStyle,
      minLines: Int, maxLines: Int
    ) -> CGSize {
      let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? 320
      let limit = style.lineHeight * CGFloat(maxLines)
      let height = height(
        of: draft, width: max(1, width - 2 * ComposerDraftStyle.horizontalPadding),
        limit: limit, font: style.nativeFont, leading: style.leading)
      return CGSize(
        width: width, height: min(limit, max(style.lineHeight * CGFloat(minLines), height)))
    }

    func height(
      of draft: String, width: CGFloat, limit: CGFloat, font: PlatformFont, leading: CGFloat
    ) -> CGFloat {
      if previousDraft != draft || previousFont != font || self.leading != leading {
        previousDraft = draft
        previousFont = font
        self.leading = leading
        framesetter = nil
        heights.removeAll(keepingCapacity: true)
      }
      let bounds = Bounds(width: width, limit: limit)
      if let cached = heights[bounds] { return cached }
      let result = measure(draft, width: width, limit: limit, font: font, leading: leading)
      // A pane only needs its recent proposals, even during a long resize gesture.
      if heights.count == 4 { heights.removeAll(keepingCapacity: true) }
      heights[bounds] = result
      return result
    }

    private struct Bounds: Hashable {
      let width: CGFloat
      let limit: CGFloat
    }

    private var heights: [Bounds: CGFloat] = [:]

    /// A trailing empty line needs a glyph in the measuring copy to reserve room for the caret.
    private func measurementText(for draft: String) -> String {
      guard let last = draft.last else { return " " }
      return last.isNewline ? draft + " " : draft
    }

    private func measure(
      _ draft: String, width: CGFloat, limit: CGFloat, font: PlatformFont, leading: CGFloat
    ) -> CGFloat {
      let fullLines = Int(ceil(limit / (font.ascender - font.descender))) + 1
      // A pasted log can fill the editor with hard breaks alone, at any width.
      if Theme.lineCount(draft, upTo: fullLines) >= fullLines { return limit }
      if framesetter == nil {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = leading
        let text = NSAttributedString(
          string: measurementText(for: draft),
          attributes: [.font: font, .paragraphStyle: style])
        framesetter = CTFramesetterCreateWithAttributedString(text)
        length = text.length
      }
      guard let framesetter else { return 0 }
      var fitted = CFRange()
      let bounds = unsafe CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter, CFRange(), nil, CGSize(width: width, height: limit), &fitted)
      return fitted.length < length ? limit : min(limit, ceil(bounds.height))
    }
  }
#endif
