import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// An outlined hit target with an accessible name. Input goes to the layer underneath.
final class BrowserDesignOutline: NativeLayoutView {
  private let marker = BrowserPlatformView()
  private let badge = BrowserPlatformView()
  private let title = BrowserLabel.browserLabel("")
  private var hit: BrowserDesignHit?
  private var picked = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("browser.design.outline")
    addSubview(marker)
    addSubview(badge)
    badge.addSubview(title)
    title.textColor = .white
    title.font = .systemFont(ofSize: 12, weight: .medium)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      marker.wantsLayer = true
      badge.wantsLayer = true
    #else
      isAccessibilityElement = true
      isUserInteractionEnabled = false
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(hit: BrowserDesignHit?, picked: Bool) {
    self.hit = hit
    self.picked = picked
    isHidden = hit == nil
    guard let hit else { return }
    title.browserText = hit.element.shortName
    let label = "\(picked ? "Picked" : "Pointing at") \(hit.element.shortName)"
    #if os(macOS)
      setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
    requestLayout()
  }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  override func arrange(in rect: CGRect) {
    guard let hit else { return }
    let target = hit.rect(in: rect.size)
    #if os(macOS)
      guard let border = marker.layer, let fill = badge.layer else { return }
      let accent = NSColor.controlAccentColor
    #else
      let border = marker.layer
      let fill = badge.layer
      let accent = tintColor ?? UIColor.tintColor
    #endif
    border.backgroundColor = accent.withAlphaComponent(picked ? 0.06 : 0.12).cgColor
    border.borderColor = accent.cgColor
    border.borderWidth = 2
    border.cornerRadius = 4
    fill.backgroundColor = accent.cgColor
    fill.cornerRadius = 4
    marker.frame = CGRect(
      x: target.minX, y: target.minY, width: max(target.width, 2), height: max(target.height, 2))
    let width = min(rect.width, 260, ceil(title.intrinsicContentSize.width) + 12)
    badge.frame = CGRect(
      x: max(0, min(target.minX, rect.width - width)),
      y: target.minY >= 24 ? target.minY - 22 : target.minY + 4, width: width, height: 20)
    title.frame = badge.bounds.insetBy(dx: 6, dy: 2)
  }
}

class BrowserDesignBar: NativeLayoutView {
  #if os(macOS)
    private let material = NSVisualEffectView()
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      material.material = .popover
      material.blendingMode = .withinWindow
      material.wantsLayer = true
      material.layer?.masksToBounds = true
      material.layer?.borderWidth = 1
    #else
      material.clipsToBounds = true
      material.layer.borderWidth = 1
    #endif
    addSubview(material)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  static func closeButton(_ tool: BrowserDesignTool, close: @escaping () -> Void) -> BrowserButton {
    let title = "Close \(tool.title)"
    #if os(macOS)
      return BrowserButton(
        title, icon: "xmark.circle.fill", identifier: "browser.design.close", style: .plain,
        action: close)
    #else
      let button = BrowserButton(
        "Done", identifier: "browser.design.close", style: .plain, action: close)
      button.accessibilityLabel = title
      button.configuration?.contentInsets = .zero
      return button
    #endif
  }

  override func arrange(in rect: CGRect) {
    material.place(in: rect)
    let radius = rect.height > 64 ? 20 : rect.height / 2
    #if os(macOS)
      material.layer?.cornerRadius = radius
      material.layer?.borderColor = NSColor.separatorColor.cgColor
    #else
      material.layer.cornerRadius = radius
      material.layer.borderColor = UIColor.separator.cgColor
    #endif
  }
}

final class BrowserDesignPickHint: BrowserDesignBar {
  private let row = NativeStack(
    .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 6))

  init(close: @escaping () -> Void) {
    super.init(frame: .zero)
    let icon = BrowserImageView()
    let symbol = BrowserDesignTool.annotate.systemImage
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      let label = BrowserLabel.browserLabel("Pick an element to change")
    #else
      icon.image = UIImage(systemName: symbol)
      icon.contentMode = .scaleAspectFit
      let label = BrowserLabel.browserLabel("Tap an element to change")
    #endif
    label.font = .preferredFont(forTextStyle: .callout)
    row.append(icon, fixed: 18)
    row.append(label)
    #if os(macOS)
      let escape = BrowserLabel.browserLabel("esc", secondary: true)
      escape.setAccessibilityElement(false)
      escape.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      row.append(escape)
    #endif
    row.append(Self.closeButton(.annotate, close: close))
    addSubview(row)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = row.intrinsicContentSize
    #if os(macOS)
      let height: CGFloat = 34
    #else
      let height: CGFloat = 52
    #endif
    return CGSize(
      width: min(limit.width ?? size.width, size.width), height: max(size.height, height))
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    row.place(in: rect)
  }
}

final class BrowserDesignNoticeView: BrowserDesignBar {
  private let icon = BrowserImageView()
  private let label: BrowserLabel

  init(notice: BrowserDesignNotice) {
    label = BrowserLabel.browserLabel(notice.message, lines: 3)
    super.init(frame: .zero)
    identify("browser.design.notice")
    let symbol = notice.isError ? "exclamationmark.triangle.fill" : "paperplane.fill"
    label.font = .preferredFont(forTextStyle: .callout)
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.contentTintColor = notice.isError ? .systemOrange : .controlAccentColor
    #else
      isUserInteractionEnabled = false
      icon.image = UIImage(systemName: symbol)
      icon.contentMode = .scaleAspectFit
      icon.tintColor = notice.isError ? .systemOrange : .tintColor
    #endif
    addSubview(icon)
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? 600, ceil(label.intrinsicContentSize.width) + 50)
    let size = label.contentSizeThatFits(width: max(1, width - 50))
    return CGSize(width: width, height: max(34, size.height + 16))
  }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    icon.frame = CGRect(
      x: isLayoutRightToLeft ? rect.width - 30 : 12, y: rect.midY - 9, width: 18, height: 18)
    label.frame = CGRect(
      x: isLayoutRightToLeft ? 12 : 38, y: 8, width: max(1, rect.width - 50),
      height: rect.height - 16)
  }
}
