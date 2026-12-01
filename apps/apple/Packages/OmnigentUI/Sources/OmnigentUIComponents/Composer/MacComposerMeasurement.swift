#if os(macOS)
  import AppKit
  import CoreText
  import SwiftUI

  extension EnvironmentValues {
    @Entry var usesAppKitComposer =
      UserDefaults.standard.string(forKey: "omnigent:composer-layout") == "appkit"
  }

  final class MacComposerMeasurement {
    private var framesetter: CTFramesetter?
    private var length = 0
    private var previousFont: NSFont?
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
      of draft: String, width: CGFloat, limit: CGFloat, font: NSFont, leading: CGFloat
    ) -> CGFloat {
      let request = Request(draft: draft, font: font, leading: leading, width: width, limit: limit)
      if lastRequest == request { return lastHeight }
      let result = measure(request)
      lastRequest = request
      lastHeight = result
      return result
    }

    private struct Request: Equatable {
      let draft: String
      let font: NSFont
      let leading: CGFloat
      let width: CGFloat
      let limit: CGFloat
    }

    private var lastRequest: Request?
    private var lastHeight: CGFloat = 0

    private func measure(_ request: Request) -> CGFloat {
      let draft = request.draft
      let font = request.font
      let leading = request.leading
      let limit = request.limit
      let fullLines = Int(ceil(limit / (font.ascender - font.descender))) + 1
      // A pasted log can fill the editor with hard breaks alone, at any width.
      if Theme.lineCount(draft, upTo: fullLines) >= fullLines { return limit }
      if previousDraft != draft || previousFont != font || self.leading != leading {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = leading
        let text = NSAttributedString(
          string: EditorHeightLayout.measurementText(for: draft),
          attributes: [.font: font, .paragraphStyle: style])
        framesetter = CTFramesetterCreateWithAttributedString(text)
        length = text.length
        previousDraft = draft
        previousFont = font
        self.leading = leading
      }
      guard let framesetter else { return 0 }
      var fitted = CFRange()
      let bounds = unsafe CTFramesetterSuggestFrameSizeWithConstraints(
        framesetter, CFRange(), nil, CGSize(width: request.width, height: limit), &fitted)
      return fitted.length < length ? limit : min(limit, ceil(bounds.height))
    }
  }
#endif
