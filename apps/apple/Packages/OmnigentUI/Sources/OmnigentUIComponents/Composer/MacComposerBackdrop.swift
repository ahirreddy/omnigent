#if os(macOS)
  import AppKit
  import CoreText
  import SwiftUI

  extension EnvironmentValues {
    @Entry var usesAppKitComposer =
      UserDefaults.standard.string(forKey: "omnigent:composer-layout") == "appkit"
  }

  /// Draws the Mac composer's placeholder and reports its wrapped draft height.
  struct MacComposerBackdrop: NSViewRepresentable {
    let draft: String
    let placeholder: String
    let fontSize: CGFloat
    let leading: CGFloat
    let inset: CGFloat
    let maxHeight: CGFloat

    func makeNSView(context: Context) -> PlaceholderView { PlaceholderView() }

    func updateNSView(_ view: PlaceholderView, context: Context) {
      let hint = draft.isEmpty ? placeholder : ""
      guard
        view.hint != hint || view.fontSize != fontSize || view.leading != leading
          || view.inset != inset
      else { return }
      view.hint = hint
      view.fontSize = fontSize
      view.leading = leading
      view.inset = inset
      view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlaceholderView, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      let height = nsView.measurement.height(
        of: draft, width: max(1, width - 2 * inset), limit: maxHeight,
        fontSize: fontSize, leading: leading)
      return CGSize(width: width, height: height)
    }

    final class PlaceholderView: NSView {
      let measurement = Measurement()
      var hint = ""
      var fontSize: CGFloat = 0
      var leading: CGFloat = 0
      var inset: CGFloat = 0
      override var isFlipped: Bool { true }

      override func draw(_ dirtyRect: NSRect) {
        guard !hint.isEmpty else { return }
        let rect = bounds.insetBy(dx: inset, dy: 0)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = leading
        NSAttributedString(
          string: hint,
          attributes: [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
          ]
        ).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
      }
    }

    final class Measurement {
      private var framesetter: CTFramesetter?
      private var length = 0
      private var fontSize: CGFloat = 0
      private var leading: CGFloat = 0
      private var previousDraft: String?

      func height(
        of draft: String, width: CGFloat, limit: CGFloat, fontSize: CGFloat, leading: CGFloat
      ) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize)
        let fullLines = Int(ceil(limit / (font.ascender - font.descender))) + 1
        // A pasted log can fill the editor with hard breaks alone, at any width.
        if Theme.lineCount(draft, upTo: fullLines) >= fullLines { return limit }
        if previousDraft != draft || self.fontSize != fontSize || self.leading != leading {
          let style = NSMutableParagraphStyle()
          style.lineSpacing = leading
          let text = NSAttributedString(
            string: EditorHeightLayout.measurementText(for: draft),
            attributes: [.font: font, .paragraphStyle: style])
          framesetter = CTFramesetterCreateWithAttributedString(text)
          length = text.length
          previousDraft = draft
          self.fontSize = fontSize
          self.leading = leading
        }
        guard let framesetter else { return 0 }
        var fitted = CFRange()
        let bounds = unsafe CTFramesetterSuggestFrameSizeWithConstraints(
          framesetter, CFRange(), nil, CGSize(width: width, height: limit), &fitted)
        return fitted.length < length ? limit : min(limit, ceil(bounds.height))
      }
    }
  }
#endif
