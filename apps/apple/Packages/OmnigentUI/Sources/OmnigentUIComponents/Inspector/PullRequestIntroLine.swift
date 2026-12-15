import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A read-only summary line, read as a single item even when the review status wraps.
final class PullRequestIntroLine: ActivityPlatformView {
  enum Item: Equatable {
    case heading(String)
    case note(String)
    case empty(LocalizedStringResource)
    case reviewer(PullRequestChip)
    case tag(PullRequestChip)
  }

  struct Style: Equatable {
    let activity: PullRequestActivityStyle
    let heading, body, callout: PlatformFont
    let fallback: PlatformColor
    var rtl: Bool { activity.rtl }
    let locale: Locale

    init(_ values: NativeViewContext) {
      heading = values.font(.caption1, weight: .medium)
      body = values.font(.body)
      activity = PullRequestActivityStyle(values)
      callout = values.font(.callout)
      fallback = NativeColor.secondaryText.resolved(in: values)
      locale = values.locale
    }
  }

  private var item: Item?
  private var style: Style?
  private var title = NSAttributedString(string: "")
  private var detail: NSAttributedString?
  private var symbol: ActivityPlatformImage?
  private var wraps = false
  private(set) var isTag = false
  private(set) var idealWidth: CGFloat = 0
  private let gap = Theme.Spacing.small
  #if os(macOS)
    override var isFlipped: Bool { true }
    @objc var drawnText: String {
      [title.string, detail?.string].compactMap { $0 }.joined(separator: ", ")
    }
  #else
    private let help = UIToolTipInteraction()
  #endif

  func show(_ item: Item, style: Style) {
    guard self.item != item || self.style != style else { return }
    self.item = item
    self.style = style
    var tint: PlatformColor?
    var hint: String?
    var heading = false
    wraps = false
    symbol = nil
    detail = nil
    let activity = style.activity
    switch item {
    case .heading(let label):
      heading = true
      title = activity.text(label, font: style.heading, color: activity.secondary)
    case .note(let note):
      wraps = true
      title = activity.text(note, font: style.callout, color: activity.secondary, wrap: true)
    case .empty(var message):
      message.locale = style.locale
      wraps = true
      title = activity.text(
        String(localized: message), font: style.callout, color: activity.secondary, wrap: true)
    case .tag(let chip):
      title = activity.text(chip.title, font: style.heading, color: activity.primary)
      tint = chip.color.map { NativeColor(hex: $0) } ?? style.fallback
      hint = chip.detail ?? chip.title
    case .reviewer(let chip):
      symbol = activity.symbol(chip.systemImage ?? "person", color: activity.secondary)
      title = activity.text(chip.title, font: style.body, color: activity.primary)
      detail = chip.detail.map {
        activity.text($0, font: activity.caption, color: activity.secondary, wrap: true)
      }
    }
    isTag = tint != nil
    idealWidth =
      ceil(title.size().width) + markWidth + (isTag ? 2 * gap : 0)
      + (detail.map { ceil($0.size().width) + gap } ?? 0)
    updateAppearance(heading: heading, hint: hint, tint: tint)
  }

  private func updateAppearance(heading: Bool, hint: String?, tint: PlatformColor?) {
    let spoken = [title.string, detail?.string].compactMap { $0 }.joined(separator: ", ")
    #if os(macOS)
      wantsLayer = true
      let surface = layer
      toolTip = hint
      setAccessibilityElement(true)
      setAccessibilityRole(heading ? .init(rawValue: "AXHeading") : .staticText)
      setAccessibilityLabel(spoken)
      needsDisplay = true
    #else
      let surface: CALayer? = layer
      isOpaque = false
      contentMode = .redraw
      if hint != nil && help.view == nil { addInteraction(help) }
      help.defaultToolTip = hint
      isAccessibilityElement = true
      accessibilityTraits = heading ? [.header, .staticText] : .staticText
      accessibilityLabel = spoken
      setNeedsDisplay()
    #endif
    surface?.backgroundColor = tint?.withAlphaComponent(0.18).cgColor
    surface?.borderColor = tint?.withAlphaComponent(0.5).cgColor
    surface?.borderWidth = isTag ? 1 : 0
    surface?.cornerRadius = isTag ? size(for: idealWidth).height / 2 : 0
  }

  private var markWidth: CGFloat { symbol == nil ? 0 : Theme.Control.icon + gap }

  func size(for width: CGFloat) -> CGSize {
    let height = ceil(title.size().height)
    if isTag {
      return CGSize(width: min(width, idealWidth), height: height + 2 * Theme.Spacing.tiny)
    }
    let available = max(1, width - markWidth)
    var total = max(height, symbol == nil ? 0 : Theme.Control.icon)
    if wraps { total = measured(title, width: available) }
    if let detail, idealWidth > width {
      total += Theme.Spacing.tiny + measured(detail, width: available)
    }
    return CGSize(width: width, height: total)
  }

  private func measured(_ value: NSAttributedString, width: CGFloat) -> CGFloat {
    ceil(
      value.boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
      ).height)
  }

  override func draw(_ rect: CGRect) {
    guard let style else { return }
    let width = bounds.width
    func frame(_ start: CGFloat, _ top: CGFloat, _ span: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: style.rtl ? width - start - span : start, y: top, width: max(0, span), height: height)
    }
    func draw(_ text: NSAttributedString, in rect: CGRect) {
      text.draw(
        with: rect,
        options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
        context: nil)
    }
    if isTag || wraps {
      let text = isTag ? bounds.insetBy(dx: min(width / 2, gap), dy: Theme.Spacing.tiny) : bounds
      draw(title, in: text)
      return
    }
    let height = max(ceil(title.size().height), symbol == nil ? 0 : Theme.Control.icon)
    let icon = Theme.Control.icon
    symbol?.draw(in: frame(0, (height - icon) / 2, icon, icon))
    var available = width - markWidth
    if let detail {
      let size = detail.size()
      let trailing = ceil(size.width)
      let location: CGRect
      if idealWidth <= width {
        available -= trailing + gap
        location = frame(width - trailing, (height - size.height) / 2, trailing, ceil(size.height))
      } else {
        let top = height + Theme.Spacing.tiny
        location = frame(markWidth, top, available, bounds.height - top)
      }
      draw(detail, in: location)
    }
    draw(title, in: frame(markWidth, (height - title.size().height) / 2, available, height))
  }
}
