import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Name and selectable path with document controls alongside, or underneath at narrow widths.
class WorkspaceDocumentHeader: WorkspaceSurface {
  private let symbol = WorkspaceSymbol()
  private let title = WorkspaceLabel(style: .heading, lines: 1)
  private let controls = WorkspaceControlRow(frame: .zero)
  private var subtitle: NativeView?
  #if os(macOS)
    private let path = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  #else
    private let path = UITextView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      title.font = .preferredFont(forTextStyle: .headline)
      path.font = .preferredFont(forTextStyle: .caption1)
      path.lineBreakMode = .byTruncatingHead
      path.isSelectable = true
    #else
      path.font = .preferredFont(forTextStyle: .caption1)
      path.adjustsFontForContentSizeCategory = true
      path.textColor = .secondaryLabel
      path.backgroundColor = .clear
      path.textContainer.maximumNumberOfLines = 1
      path.textContainer.lineBreakMode = .byTruncatingHead
      path.textContainerInset = .zero
      path.textContainer.lineFragmentPadding = 0
      path.isEditable = false
      path.isSelectable = true
      path.isScrollEnabled = false
    #endif
    controls.trailing = true
    for child in [symbol, title, path, controls] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func configure(
    symbol: String, name: String, path: String, subtitle: NativeView? = nil,
    actions: [NativeView], context: NativeViewContext
  ) {
    use(context)
    self.symbol.show(symbol: symbol)
    title.value = name
    title.align(rtl ? .right : .left)
    #if os(macOS)
      self.path.value = path
      self.path.align(rtl ? .right : .left)
    #else
      if self.path.text != path { self.path.text = path }
      self.path.textAlignment = rtl ? .right : .left
    #endif
    if self.subtitle !== subtitle {
      self.subtitle?.removeFromSuperview()
      self.subtitle = subtitle
      self.path.isHidden = subtitle != nil
      if let subtitle { addSubview(subtitle) }
    }
    controls.use(context)
    controls.show(actions)
  }

  override func placeContents() { _ = arrange(width: bounds.width, place: true) }

  func arrange(width: CGFloat, place: Bool) -> CGFloat {
    let available = max(0, width - 24)
    let titleSize = title.intrinsicContentSize
    #if os(macOS)
      let pathSize = path.intrinsicContentSize
    #else
      let pathSize = path.sizeThatFits(CGSize(width: 10_000, height: 1_000))
    #endif
    let detail = subtitle?.intrinsicContentSize ?? pathSize
    let titleHeight = ceil(titleSize.height)
    let height = titleHeight + 1 + ceil(detail.height)
    let natural = 24 + ceil(max(titleSize.width, detail.width))
    let strip = min(available, controls.preferredWidth)
    let buttons = controls.height(for: strip)
    let inline = natural + 16 + strip <= available
    let textWidth = max(0, available - 24 - (inline ? strip + 16 : 0))
    let combined = inline ? max(buttons, height) : height + 6 + buttons
    if place {
      let top = 8 + (inline ? floor((combined - height) / 2) : 0)
      position(symbol, leading: 12, top: top, width: 16, height: height)
      position(title, leading: 36, top: top, width: textWidth, height: titleHeight)
      position(
        subtitle ?? path, leading: 36, top: top + titleHeight + 1, width: textWidth,
        height: ceil(detail.height))
      position(
        controls, leading: width - 12 - strip,
        top: 8 + (inline ? floor((combined - buttons) / 2) : height + 6), width: strip,
        height: buttons)
    }
    return combined + 16
  }
}
