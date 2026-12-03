#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacToolDiffLines: NSViewRepresentable {
    let lines: ArraySlice<DiffSummary.Line>
    let font: Font
    let wraps: Bool

    func makeNSView(context: Context) -> Scroll { Scroll() }

    func updateNSView(_ scroll: Scroll, context: Context) {
      scroll.show(lines, font: font, wraps: wraps, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Scroll, context: Context) -> CGSize? {
      nsView.size(fitting: proposal.width)
    }

    final class Scroll: InnerScrollView {
      private let document = ToolDiffDocument()
      private let text: NSTextView
      private var wraps = false
      private let inset = CGSize(width: Theme.Spacing.medium, height: Theme.Spacing.small)

      init() {
        text = NSTextView(frame: .zero, textContainer: document.container)
        super.init(frame: .zero)
        drawsBackground = false
        contentView.drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = false
        autohidesScrollers = true
        verticalScrollElasticity = .none
        text.drawsBackground = false
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = false
        // AppKit clips TextKit drawing to the text container. Put the inset inside it so the full line can be tinted.
        document.container.lineFragmentPadding = inset.width
        text.textContainerInset = CGSize(width: 0, height: inset.height)
        text.setAccessibilityIdentifier("transcript-diff-lines")
        documentView = text
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(
        _ lines: ArraySlice<DiffSummary.Line>, font: Font, wraps: Bool,
        environment: EnvironmentValues
      ) {
        let selection = text.selectedRange()
        let selected =
          selection.length > 0 && NSMaxRange(selection) <= document.storage.length
          ? document.storage.attributedSubstring(from: selection).string : nil
        let changed = document.show(lines, font: font, in: environment)
        guard changed || self.wraps != wraps else { return }
        if let selected, NSMaxRange(selection) <= document.storage.length,
          document.storage.attributedSubstring(from: selection).string == selected,
          text.selectedRange() != selection
        {
          text.setSelectedRange(selection)
        }
        self.wraps = wraps
        hasHorizontalScroller = !wraps
        needsLayout = true
        text.needsDisplay = true
      }

      func size(fitting proposed: CGFloat?) -> CGSize {
        let width = proposed.flatMap { $0.isFinite ? max(0, $0) : nil }
        let measured = glyphs(at: width)
        let naturalWidth = measured.width
        let offered = width ?? naturalWidth
        let legacy = !wraps && scrollerStyle == .legacy && naturalWidth > offered + 0.5
        let scrollerHeight =
          legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        if wraps, width != contentView.bounds.width { needsLayout = true }
        return CGSize(width: offered, height: measured.height + 2 * inset.height + scrollerHeight)
      }

      private func glyphs(at width: CGFloat?) -> CGSize {
        document.measure(wrappingAt: wraps ? width : nil)
      }

      override func layout() {
        super.layout()
        let viewport = contentView.bounds.size
        guard viewport.width > 0 else { return }
        let measured = glyphs(at: viewport.width)
        let width = wraps ? viewport.width : max(viewport.width, measured.width)
        let size = CGSize(width: width, height: measured.height + 2 * inset.height)
        document.setDrawingWidth(width, horizontalInset: 0)
        if text.frame.size != size { text.setFrameSize(size) }
      }
    }
  }
#endif
