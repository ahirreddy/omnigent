import SwiftUI

#if os(macOS)
  import AppKit
  typealias HarnessInputRowBase = NSView
#else
  import UIKit
  typealias HarnessInputRowBase = UIView
#endif

/// Native controls are retained while the composer, receipt, or start callback changes.
final class HarnessInputRowView: HarnessInputRowBase {
  private var row: HarnessInputRows.Row?
  private var style: HarnessInputStyle?
  private var start: (@MainActor (String) -> Void)?
  private var measured: (width: CGFloat, layout: HarnessInputLayout)?
  #if os(macOS)
    let title = NSTextField(labelWithString: "")
    let preview = NSTextField(wrappingLabelWithString: "")
    let button = MacDecisionButton(frame: .zero)
    private let icon = NSImageView()
    override var isFlipped: Bool { true }
  #else
    let title = UILabel()
    let preview = UILabel()
    let button = UIButton(type: .system)
    private let icon = UIImageView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [icon, title, preview, button] as [HarnessInputRowBase] { addSubview(child) }
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      icon.setAccessibilityElement(false)
      icon.cell?.setAccessibilityElement(false)
      icon.contentTintColor = .labelColor
      icon.imageScaling = .scaleProportionallyUpOrDown
      preview.maximumNumberOfLines = 2
      preview.isSelectable = true
      preview.lineBreakMode = .byTruncatingTail
      preview.textColor = .secondaryLabelColor
      button.secondary = true
      button.bezelStyle = .inline
      button.contentTintColor = .controlAccentColor
      button.onPress = { [weak self] _ in self?.promote() }
      button.setAccessibilityIdentifier("harness-queue-start")
    #else
      icon.isAccessibilityElement = false
      icon.contentMode = .scaleAspectFit
      icon.tintColor = .label
      preview.numberOfLines = 2
      preview.textColor = .secondaryLabel
      button.addTarget(self, action: #selector(promote), for: .primaryActionTriggered)
      button.accessibilityIdentifier = "harness-queue-start"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func apply(
    _ value: HarnessInputRows.Row, style next: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) {
    self.start = start
    guard row != value || style != next else { return }
    row = value
    style = next
    measured = nil
    let status = next.status(value.status)
    let font = next.font
    let align: NSTextAlignment = next.rtl ? .right : .left
    title.font = font
    preview.font = font
    button.isHidden = value.promotion == nil
    button.isEnabled = value.promotion?.enabled == true && next.enabled
    #if os(macOS)
      title.stringValue = status.title
      title.alignment = align
      preview.alignment = align
      if preview.stringValue != value.text { preview.stringValue = value.text }
      preview.toolTip = value.text
      preview.setAccessibilityIdentifier(value.previewID)
      preview.cell?.setAccessibilityIdentifier(value.previewID)
      icon.image = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)
      button.font = font
      button.identify("harness-queue-start", title: value.promotion.map(next.title) ?? "")
      button.toolTip = value.promotion.map(next.hint)
      button.setAccessibilityHelp(button.toolTip)
      needsLayout = true
    #else
      title.textAlignment = align
      title.text = status.title
      preview.textAlignment = align
      preview.text = value.text
      preview.accessibilityIdentifier = value.previewID
      icon.image = UIImage(systemName: status.symbol)
      button.titleLabel?.font = font
      button.setTitle(value.promotion.map(next.title), for: .normal)
      button.accessibilityHint = value.promotion.map(next.hint)
      accessibilityElements = value.promotion == nil ? [title, preview] : [title, preview, button]
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  @objc private func promote() {
    guard button.isEnabled, let promotion = row?.promotion else { return }
    start?(promotion.token)
  }

  func size(at width: CGFloat) -> CGSize {
    guard width.isFinite && width >= 0 else { return .zero }
    return CGSize(width: width, height: geometry(at: width)?.height ?? 0)
  }

  private func geometry(at width: CGFloat) -> HarnessInputLayout? {
    if let measured, measured.width == width { return measured.layout }
    guard let row, let style else { return nil }
    let titleSize = title.intrinsicContentSize
    let bounds = row.text.boundingRect(
      with: CGSize(width: max(1, width), height: titleSize.height * 2),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: style.font],
      context: nil)
    let layout = HarnessInputLayout(
      width: width, symbolSize: ceil(style.size), titleSize: titleSize,
      previewHeight: min(titleSize.height * 2, max(titleSize.height, ceil(bounds.height))),
      buttonSize: button.isHidden ? .zero : button.intrinsicContentSize, rtl: style.rtl)
    measured = (width, layout)
    return layout
  }

  private func placeContents() {
    guard let layout = geometry(at: bounds.width) else { return }
    icon.frame = layout.icon
    title.frame = layout.title
    preview.frame = layout.preview
    button.frame = layout.button
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      placeContents()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeContents()
    }
  #endif
}
