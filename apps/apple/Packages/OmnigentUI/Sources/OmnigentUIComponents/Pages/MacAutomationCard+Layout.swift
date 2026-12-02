#if os(macOS)
  import AppKit
  import SwiftUI

  extension MacAutomationCard {
    static let titleFont = NSFont.preferredFont(forTextStyle: .headline, options: [:])
    static let detailFont = NSFont.preferredFont(forTextStyle: .subheadline, options: [:])

    private static func lineHeight(_ font: NSFont) -> CGFloat {
      ceil(font.ascender - font.descender + font.leading)
    }

    static var height: CGFloat {
      let lines = lineHeight(titleFont) + Theme.Spacing.tiny + lineHeight(detailFont)
      return max(Theme.Control.target, lines) + 2 * Theme.Spacing.medium
    }

    override func layout() {
      super.layout()
      let target = Theme.Control.target
      let gap = Theme.Spacing.small
      let leading = Theme.Spacing.large
      var trailing = max(0, bounds.width - gap - target)
      func place(
        _ view: NSView, _ start: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat
      ) {
        view.frame = NSRect(
          x: rightToLeft ? bounds.width - start - width : start, y: top, width: width,
          height: height)
      }
      place(menuButton, trailing, (bounds.height - target) / 2, target, target)
      if unsafe activity.superview != nil {
        let size = activity.fittingSize
        trailing -= size.width + Theme.Spacing.medium
        place(activity, trailing, (bounds.height - size.height) / 2, size.width, size.height)
      }
      let available = max(0, trailing - Theme.Spacing.medium - leading)
      let titleHeight = Self.lineHeight(Self.titleFont)
      let detailHeight = Self.lineHeight(Self.detailFont)
      let titleTop = floor((bounds.height - titleHeight - Theme.Spacing.tiny - detailHeight) / 2)
      let badgeWidth = unsafe paused.superview == nil ? 0 : paused.intrinsicContentSize.width + 12
      let warningWidth: CGFloat = unsafe warning.superview == nil ? 0 : 13
      let marks =
        (badgeWidth > 0 ? badgeWidth + gap : 0) + (warningWidth > 0 ? warningWidth + gap : 0)
      let labelInset: CGFloat = 2
      let desired = ceil(title.cell?.cellSize.width ?? title.intrinsicContentSize.width)
      let nameWidth = min(desired, max(0, available - marks + labelInset))
      let textStart = leading - labelInset
      place(title, textStart, titleTop, nameWidth, titleHeight)
      var markX = textStart + nameWidth + gap
      if warningWidth > 0 {
        place(warning, markX, titleTop, warningWidth, titleHeight)
        markX += gap + warningWidth
      }
      if badgeWidth > 0 {
        let height = paused.intrinsicContentSize.height
        place(paused, markX, titleTop + floor((titleHeight - height) / 2), badgeWidth, height)
      }
      place(detail, textStart, titleTop + titleHeight + Theme.Spacing.tiny, available, detailHeight)
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: bounds, xRadius: AutomationStyle.cardRadius,
        yRadius: AutomationStyle.cardRadius
      ).fill()
    }
  }

  extension AutomationCardRegion {
    @ViewBuilder func list(voiceOver: Bool) -> some View {
      if voiceOver {
        LazyVStack(spacing: Theme.Spacing.small) {
          ForEach(rows) { row in
            MacAccessibleAutomationCard(row: row, actions: actions(row))
              .frame(height: MacAutomationCard.height)
          }
        }
      } else {
        self
      }
    }
  }

  /// VoiceOver's lazy list can discover every row, including cards outside the viewport.
  struct MacAccessibleAutomationCard: NSViewRepresentable {
    let row: AutomationRow
    let actions: AutomationRowView.Actions

    func makeNSView(context: Context) -> MacAutomationCard { MacAutomationCard(frame: .zero) }

    func updateNSView(_ view: MacAutomationCard, context: Context) {
      view.show(
        row: row, actions: actions, rightToLeft: context.environment.layoutDirection == .rightToLeft
      )
    }
  }
#endif
