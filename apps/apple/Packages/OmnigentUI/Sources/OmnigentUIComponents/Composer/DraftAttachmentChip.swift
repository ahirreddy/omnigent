import QuartzCore
import SwiftUI

#if os(macOS)
  import AppKit
  typealias DraftChipBase = NSView
#else
  import UIKit
  typealias DraftChipBase = UIView
#endif

/// The controls keep their identity while a visible file changes upload state.
final class DraftAttachmentChip: DraftChipBase {
  private(set) var file: DraftAttachment?
  private var style: DraftAttachmentStyle?
  var invoke: ((Bool) -> Void)?
  private let icon = DraftAttachmentIcon(frame: .zero)
  #if os(macOS)
    private let name = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let retry = MacPressButton()
    private let remove = MacPressButton()
    override var isFlipped: Bool { true }
  #else
    private let name = UILabel()
    private let status = UILabel()
    private let retry = UIButton(type: .system)
    private let remove = UIButton(type: .system)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      name.lineBreakMode = .byTruncatingMiddle
      status.maximumNumberOfLines = 2
    #else
      isAccessibilityElement = false
      name.lineBreakMode = .byTruncatingMiddle
      status.numberOfLines = 2
    #endif
    status.lineBreakMode = .byTruncatingTail
    for button in [retry, remove] {
      let selector = button === retry ? #selector(retryFile) : #selector(removeFile)
      let symbol = button === retry ? "arrow.clockwise" : "xmark.circle.fill"
      #if os(macOS)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.cell?.setAccessibilityElement(false)
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.target = self
        button.action = selector
      #else
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.addTarget(self, action: selector, for: .primaryActionTriggered)
      #endif
    }
    for child in [icon, name, status, retry, remove] as [DraftChipBase] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func retryFile() { invoke?(true) }
  @objc private func removeFile() { invoke?(false) }

  func apply(
    _ next: DraftAttachment, style nextStyle: DraftAttachmentStyle, retry canRetry: Bool,
    remove canRemove: Bool
  ) {
    guard
      file != next || style != nextStyle || retry.isHidden == canRetry
        || remove.isHidden == canRemove
    else { return }
    let identityChanged = file?.id != next.id
    let geometryChanged =
      style != nextStyle || retry.isHidden == canRetry || remove.isHidden == canRemove
      || file?.state.failureMessage != next.state.failureMessage
    file = next
    style = nextStyle
    let failure = next.state.failureMessage != nil
    let ink = PlatformColor(Color(nextStyle.foreground))
    let secondary = PlatformColor(Color(nextStyle.secondary))
    let warning = PlatformColor(Color(nextStyle.failure))
    name.font = nextStyle.titleFont
    status.font = nextStyle.detailFont
    name.textColor = ink
    status.textColor = failure ? warning : secondary
    retry.isHidden = !canRetry
    remove.isHidden = !canRemove
    retry.isEnabled = nextStyle.enabled
    remove.isEnabled = nextStyle.enabled
    let detail = next.statusText(locale: nextStyle.locale)
    updateLabels(next, detail: detail, style: nextStyle, identityChanged: identityChanged)
    let border =
      failure && !nextStyle.highContrast
      ? warning.withAlphaComponent(0.4) : PlatformColor(Color(nextStyle.border))
    #if os(macOS)
      retry.contentTintColor = ink
      remove.contentTintColor = secondary
      let surface = layer
      if geometryChanged { needsLayout = true }
    #else
      retry.tintColor = ink
      remove.tintColor = secondary
      let surface: CALayer? = layer
      if geometryChanged { setNeedsLayout() }
    #endif
    surface?.backgroundColor = PlatformColor(Color(nextStyle.surface)).cgColor
    surface?.borderColor = border.cgColor
    surface?.borderWidth = nextStyle.highContrast ? 1.5 : 0.5
    surface?.cornerRadius = Theme.Radius.medium
    icon.update(next, tint: failure ? warning : secondary, reduceMotion: nextStyle.reduceMotion)
  }

  private func updateLabels(
    _ next: DraftAttachment, detail: String, style nextStyle: DraftAttachmentStyle,
    identityChanged: Bool
  ) {
    let label = "Retry \(next.title)"
    let chipID = "draft-attachment-\(next.id)"
    let retryID = "draft-attachment-retry-\(next.id)"
    let removeID = "draft-attachment-remove-\(next.id)"
    #if os(macOS)
      name.alignment = nextStyle.rtl ? .right : .left
      status.alignment = name.alignment
      name.stringValue = next.title
      status.stringValue = detail
      status.cell?.setAccessibilityLabel(
        next.state.failureMessage == nil ? detail : "Failed, \(detail)")
      toolTip = "\(next.title)\n\(detail)"
      retry.toolTip = label
      remove.toolTip = next.removalLabel
      retry.setAccessibilityLabel(label)
      remove.setAccessibilityLabel(next.removalLabel)
      if identityChanged {
        retry.cancelPress()
        remove.cancelPress()
        setAccessibilityIdentifier(chipID)
        retry.setAccessibilityIdentifier(retryID)
        remove.setAccessibilityIdentifier(removeID)
      }
    #else
      name.textAlignment = nextStyle.rtl ? .right : .left
      status.textAlignment = name.textAlignment
      name.text = next.title
      status.text = detail
      status.accessibilityLabel = next.state.failureMessage == nil ? detail : "Failed, \(detail)"
      retry.accessibilityLabel = label
      remove.accessibilityLabel = next.removalLabel
      if identityChanged {
        accessibilityIdentifier = chipID
        retry.accessibilityIdentifier = retryID
        remove.accessibilityIdentifier = removeID
      }
    #endif
  }

  private func place() {
    guard let style else { return }
    let side = Theme.Spacing.small
    var trailing = bounds.width - side
    func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: style.rtl ? bounds.width - leading - width : leading, y: top, width: width,
        height: height)
    }
    for button in [remove, retry] where !button.isHidden {
      trailing -= style.target
      button.frame = rect(trailing, (bounds.height - style.target) / 2, style.target, style.target)
      trailing -= Theme.Spacing.tiny
    }
    let iconSize = min(style.iconSize, max(0, trailing - side))
    icon.frame = rect(side, (bounds.height - iconSize) / 2, iconSize, iconSize)
    let textLeading = side + iconSize + Theme.Spacing.extraSmall
    let width = max(0, trailing - textLeading)
    let detailHeight = style.detailHeight * (file?.state.failureMessage == nil ? 1 : 2)
    let top = floor((bounds.height - style.titleHeight - detailHeight) / 2)
    name.frame = rect(textLeading, top, width, style.titleHeight)
    status.frame = rect(textLeading, top + style.titleHeight, width, detailHeight)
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
}
