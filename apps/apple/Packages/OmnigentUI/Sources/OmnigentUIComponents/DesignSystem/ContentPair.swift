import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Places the trailing controls below the main label when they would crowd it out.
final class ContentPair: NativeLayoutView {
  private let leading: NativeView
  private let trailing: NativeView
  private let minimumLeading: CGFloat
  private let spacing: CGFloat

  init(
    _ leading: NativeView, _ trailing: NativeView, minimumLeading: CGFloat = 150,
    spacing: CGFloat = Theme.Spacing.medium
  ) {
    self.leading = leading
    self.trailing = trailing
    self.minimumLeading = minimumLeading
    self.spacing = spacing
    super.init(frame: .zero)
    addSubview(leading)
    addSubview(trailing)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    position(width: limit.width, bounds: nil)
  }

  override func arrange(in rect: CGRect) { _ = position(width: rect.width, bounds: rect) }

  private func position(width proposed: CGFloat?, bounds: CGRect?) -> CGSize {
    let actionSize = trailing.contentSizeThatFits(width: proposed)
    let width =
      proposed ?? max(minimumLeading, leading.contentSizeThatFits().width) + spacing
      + actionSize.width
    let actionWidth = min(width, actionSize.width)
    let wraps = width < minimumLeading + spacing + actionWidth
    let titleWidth = wraps ? width : width - spacing - actionWidth
    let title = leading.contentSizeThatFits(width: titleWidth)
    let height =
      wraps ? title.height + spacing + actionSize.height : max(title.height, actionSize.height)
    if let rect = bounds {
      let rtl = isLayoutRightToLeft
      leading.place(
        in: CGRect(
          x: rtl ? rect.maxX - titleWidth : rect.minX,
          y: wraps ? rect.minY : rect.midY - title.height / 2, width: titleWidth,
          height: title.height))
      trailing.place(
        in: CGRect(
          x: rtl ? rect.minX : rect.maxX - actionWidth,
          y: wraps ? rect.maxY - actionSize.height : rect.midY - actionSize.height / 2,
          width: actionWidth, height: actionSize.height))
    }
    return CGSize(width: width, height: height)
  }
}

/// Centers a reading column, measuring its wrapped content at the same width it receives.
final class ContentColumn: NativeSlot {
  var maximum: CGFloat { didSet { if maximum != oldValue { invalidateMeasurement() } } }
  var insets: ContentInsets { didSet { if insets != oldValue { invalidateMeasurement() } } }

  init(_ child: NativeView, maximum: CGFloat, insets: ContentInsets = .init()) {
    self.maximum = maximum
    self.insets = insets
    super.init(frame: .zero)
    content = child
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? min(Theme.transcriptWidth, maximum) + insets.horizontal
    let available = min(maximum, max(0, width - insets.horizontal))
    let fit = content?.contentSizeThatFits(width: available, height: limit.height) ?? .zero
    return CGSize(width: width, height: fit.height + insets.vertical)
  }

  override func arrange(in rect: CGRect) {
    let area = insets.inset(rect, rtl: isLayoutRightToLeft)
    let width = min(maximum, area.width)
    content?.place(
      in: CGRect(x: area.midX - width / 2, y: area.minY, width: width, height: area.height))
  }
}
