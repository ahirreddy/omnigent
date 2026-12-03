import SwiftUI

#if os(macOS)
  import AppKit
  private typealias PreviewLabel = NSTextField
#else
  import UIKit
  private typealias PreviewLabel = UILabel
#endif

/// The compact two-line face shared by the composer preview's native cells.
final class ComposerPullRequestFace: LinkedRequestBaseView {
  struct Style: Equatable {
    fileprivate let appearance: LinkedPullRequestFace.Appearance
    fileprivate let titleFont: PlatformFont
    fileprivate let captionHeight: CGFloat
    fileprivate let titleHeight: CGFloat
    let rtl: Bool

    init(_ environment: EnvironmentValues) {
      appearance = .init(environment)
      rtl = environment.layoutDirection == .rightToLeft
      #if os(macOS)
        let callout = NSFont.preferredFont(forTextStyle: .callout)
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        let callout = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      #endif
      titleFont = .systemFont(
        ofSize: callout.pointSize,
        weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      let captionFont = appearance.captionFont
      captionHeight = ceil(captionFont.ascender - captionFont.descender + captionFont.leading)
      titleHeight = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
    }

    var rowHeight: CGFloat { captionHeight + Theme.Spacing.tiny + titleHeight }
  }

  private let repository = label()
  private let status = label()
  private let title = label()
  #if os(macOS)
    private let icon = NSImageView()
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #else
    private let icon = UIImageView()
  #endif
  private var style: Style?
  private var request: PullRequestSummary?
  private var enabled = true
  private var statusWidth: CGFloat = 0

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [icon, repository, status, title] { addSubview(child) }
    #if os(macOS)
      setAccessibilityElement(false)
      setAccessibilityChildren([])
      icon.setAccessibilityElement(false)
      icon.imageScaling = .scaleProportionallyDown
    #else
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
      icon.contentMode = .scaleAspectFit
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  private static func label() -> PreviewLabel {
    #if os(macOS)
      let field = NSTextField(labelWithString: "")
      field.maximumNumberOfLines = 1
      field.setAccessibilityElement(false)
    #else
      let field = UILabel()
    #endif
    field.lineBreakMode = .byTruncatingTail
    return field
  }

  static func spoken(_ request: PullRequestSummary) -> String {
    "\(request.repo) \(request.numberLabel), \(request.status.title), \(request.title)"
  }

  func show(_ next: PullRequestSummary, style nextStyle: Style, enabled: Bool) {
    let styleChanged = style != nextStyle
    guard request != next || styleChanged || self.enabled != enabled else { return }
    let statusChanged = request?.status != next.status || styleChanged
    if styleChanged { apply(nextStyle) }
    let metadata = "\(next.repo) \(next.numberLabel)"
    #if os(macOS)
      repository.stringValue = metadata
      status.stringValue = next.status.title
      title.stringValue = next.title
      alphaValue = enabled ? 1 : 0.5
    #else
      repository.text = metadata
      status.text = next.status.title
      title.text = next.title
      alpha = enabled ? 1 : 0.5
    #endif
    if statusChanged {
      let tint = nextStyle.appearance.tint(next.status)
      status.textColor = tint
      let symbol = PullRequestStatusIcon.symbol(next.status)
      #if os(macOS)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = tint
      #else
        icon.image = UIImage(systemName: symbol)
        icon.tintColor = tint
      #endif
      statusWidth = ceil(status.intrinsicContentSize.width)
    }
    request = next
    style = nextStyle
    self.enabled = enabled
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }

  private func apply(_ nextStyle: Style) {
    repository.font = nextStyle.appearance.captionFont
    status.font = nextStyle.appearance.captionFont
    title.font = nextStyle.titleFont
    title.textColor = nextStyle.appearance.primary
    repository.textColor = nextStyle.appearance.secondary
    #if os(macOS)
      for label in [repository, status, title] {
        label.alignment = nextStyle.rtl ? .right : .left
      }
    #else
      for label in [repository, status, title] {
        label.textAlignment = nextStyle.rtl ? .right : .left
      }
    #endif
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      place()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      place()
    }
  #endif

  private func place() {
    guard let style else { return }
    let width = bounds.width
    let top = max(0, floor((bounds.height - style.rowHeight) / 2))
    let iconWidth = min(width, max(16, style.appearance.captionFont.pointSize))
    let leading = min(width, iconWidth + Theme.Spacing.small)
    let textWidth = width - leading
    let statusWidth = min(self.statusWidth, textWidth)
    func frame(_ start: CGFloat, _ offset: CGFloat, _ itemWidth: CGFloat, _ height: CGFloat)
      -> CGRect
    {
      CGRect(
        x: style.rtl ? width - start - itemWidth : start, y: top + offset, width: itemWidth,
        height: height)
    }
    icon.frame = frame(0, 0, iconWidth, max(iconWidth, style.captionHeight))
    repository.frame = frame(
      leading, 0, max(0, textWidth - statusWidth - Theme.Spacing.small), style.captionHeight)
    status.frame = frame(width - statusWidth, 0, statusWidth, style.captionHeight)
    title.frame = frame(
      leading, style.captionHeight + Theme.Spacing.tiny, textWidth, style.titleHeight)
  }
}
