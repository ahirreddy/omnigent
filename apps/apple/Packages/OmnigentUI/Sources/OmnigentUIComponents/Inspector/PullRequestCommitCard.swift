import SwiftUI

#if os(macOS)
  import AppKit
  typealias CommitCardView = NSView
#else
  import UIKit
  typealias CommitCardView = UIView
#endif

/// The same two-line timeline card is drawn by each platform's reusable list cells.
final class PullRequestCommitCard: CommitCardView {
  struct Style: Equatable {
    let titleFont: PlatformFont
    let detailFont: PlatformFont
    let surface: PlatformColor
    let border: PlatformColor
    let text: PlatformColor
    let secondary: PlatformColor
    let line: PlatformColor
    let rightToLeft: Bool
    let borderWidth: CGFloat

    init(_ environment: EnvironmentValues) {
      #if os(iOS)
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        titleFont = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        detailFont = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      #else
        titleFont = .preferredFont(forTextStyle: .callout)
        detailFont = .preferredFont(forTextStyle: .caption1)
      #endif
      surface = PlatformColor(ThemeColor.surface.resolve(in: environment))
      border = PlatformColor(ThemeColor.border.resolve(in: environment))
      text = PlatformColor(ThemeColor.primary.resolve(in: environment))
      secondary = PlatformColor(ThemeColor.secondary.resolve(in: environment))
      line = text.withAlphaComponent(0.13)
      rightToLeft = environment.layoutDirection == .rightToLeft
      borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
    }

    var rowHeight: CGFloat {
      titleHeight + detailHeight + Theme.Spacing.tiny + 4 * Theme.Spacing.small
    }
    var titleHeight: CGFloat { ceil(titleFont.ascender - titleFont.descender + titleFont.leading) }
    var detailHeight: CGFloat {
      ceil(detailFont.ascender - detailFont.descender + detailFont.leading)
    }
  }

  private var style: Style?
  private var commit: PullRequestCommitRow?
  private var dateText: String?
  private var enabled = true
  private var heading = NSAttributedString(string: "")
  private var details = NSAttributedString(string: "")

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  func show(_ commit: PullRequestCommitRow, style: Style, enabled: Bool, now: Date) -> Bool {
    let dateText = commit.date.map { Theme.relativeDate($0, now: now) }
    guard
      self.commit != commit || self.style != style || self.enabled != enabled
        || self.dateText != dateText
    else { return false }
    self.commit = commit
    self.style = style
    self.enabled = enabled
    self.dateText = dateText
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = style.rightToLeft ? .right : .left
    paragraph.baseWritingDirection = style.rightToLeft ? .rightToLeft : .leftToRight
    heading = NSAttributedString(
      string: commit.historyTitle,
      attributes: [
        .font: style.titleFont, .foregroundColor: style.text, .paragraphStyle: paragraph,
      ])
    let value = NSMutableAttributedString(
      string: commit.shortSha,
      attributes: [
        .font: PlatformFont.monospacedSystemFont(
          ofSize: style.detailFont.pointSize, weight: .regular),
        .foregroundColor: style.secondary, .paragraphStyle: paragraph,
      ])
    for field in [commit.author, dateText].compactMap({ $0 }) {
      value.append(
        NSAttributedString(
          string: "  " + field,
          attributes: [
            .font: style.detailFont, .foregroundColor: style.secondary, .paragraphStyle: paragraph,
          ]))
    }
    details = value
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
    return true
  }

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      let context = NSGraphicsContext.current?.cgContext
    #else
      let context = UIGraphicsGetCurrentContext()
    #endif
    guard let style, let context else { return }
    let edge = Theme.Spacing.medium
    let inset = Theme.Spacing.small
    let axis = style.rightToLeft ? bounds.maxX - edge : bounds.minX + edge
    context.saveGState()
    defer { context.restoreGState() }
    if !enabled { context.setAlpha(0.5) }
    context.setFillColor(style.line.cgColor)
    context.fill(
      CGRect(x: axis - 0.5, y: inset, width: 1, height: max(0, bounds.height - 2 * inset)))
    context.setFillColor(style.secondary.cgColor)
    context.fillEllipse(in: CGRect(x: axis - 3.5, y: bounds.midY - 3.5, width: 7, height: 7))
    var card = bounds.insetBy(dx: edge, dy: inset)
    card.size.width = max(0, card.width - inset - 1)
    if !style.rightToLeft { card.origin.x += inset + 1 }
    guard card.width > 2 * inset else { return }
    let path = CGMutablePath()
    path.addRoundedRect(in: card, cornerWidth: Theme.Radius.small, cornerHeight: Theme.Radius.small)
    context.addPath(path)
    context.setFillColor(style.surface.cgColor)
    context.setStrokeColor(style.border.cgColor)
    context.setLineWidth(style.borderWidth)
    context.drawPath(using: .fillStroke)
    let text = card.insetBy(dx: inset, dy: 0)
    let titleTop = text.midY - (style.titleHeight + Theme.Spacing.tiny + style.detailHeight) / 2
    heading.draw(
      in: CGRect(x: text.minX, y: titleTop, width: text.width, height: style.titleHeight))
    details.draw(
      in: CGRect(
        x: text.minX, y: titleTop + style.titleHeight + Theme.Spacing.tiny,
        width: text.width, height: style.detailHeight))
  }
}
