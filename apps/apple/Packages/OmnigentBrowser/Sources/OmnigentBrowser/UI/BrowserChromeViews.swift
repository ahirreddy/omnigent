import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Selectable details remain reachable even in a short split pane.
final class BrowserMessagePanel: NativeLayoutView {
  private let icon = BrowserImageView()
  private let heading: BrowserLabel
  private let actions: [BrowserButton]
  #if os(macOS)
    private let scroll = NSScrollView()
    private let message = NSTextField(wrappingLabelWithString: "")
  #else
    private let scroll = UITextView()
  #endif

  static func unavailable(
    requested: BrowserEngineKind, error: BrowserError, controller: BrowserController
  ) -> BrowserMessagePanel {
    var buttons: [BrowserButton] = []
    if requested != .system {
      buttons.append(
        BrowserButton("Use \(BrowserEngineKind.system.displayName)", style: .primary) {
          controller.switchEngine(to: .system)
        })
    }
    buttons.append(BrowserButton("Retry") { controller.retry() })
    let panel = BrowserMessagePanel(
      title: "\(requested.displayName) is unavailable",
      message: error.localizedDescription, actions: buttons)
    panel.identify("browser.engineUnavailable")
    return panel
  }

  static func certificate(
    _ prompt: BrowserCertificatePrompt, allowsProceeding: Bool, resolve: @escaping (Bool) -> Void
  ) -> BrowserMessagePanel {
    let back = BrowserButton("Go Back", identifier: "browser.certificate.back", style: .primary) {
      resolve(false)
    }
    #if os(macOS)
      back.keyEquivalent = "\r"
    #endif
    var actions = [back]
    let host = prompt.url?.host(percentEncoded: false)
    if prompt.isOverridable && allowsProceeding {
      actions.append(
        BrowserButton(
          "Proceed to \(host ?? "the site") (unsafe)",
          identifier: "browser.certificate.proceed"
        ) { resolve(true) })
    }
    let message = "\(host ?? "This site") may be impersonating the real site. \(prompt.message)"
    let certificate =
      prompt.subject.isEmpty && prompt.issuer.isEmpty
      ? ""
      : "Certificate: \(prompt.subject), issued by \(prompt.issuer). Error \(prompt.errorCode)."
    let panel = BrowserMessagePanel(
      title: "Your connection is not private",
      message: message, detail: certificate, actions: actions)
    panel.identify("browser.certificate.interstitial")
    return panel
  }

  private init(title: String, message text: String, detail: String? = nil, actions: [BrowserButton])
  {
    self.actions = actions
    heading = BrowserLabel.browserLabel(title, lines: 0)
    super.init(frame: .zero)
    heading.font = .preferredFont(forTextStyle: .title2)
    let name = detail == nil ? "exclamationmark.triangle" : "exclamationmark.shield.fill"
    let body = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: NativeFont.preferredFont(forTextStyle: .body),
        .foregroundColor: heading.textColor ?? .systemGray,
      ])
    if let detail, !detail.isEmpty {
      body.append(
        NSAttributedString(
          string: "\n\n\(detail)",
          attributes: [
            .font: NativeFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NativeColor.systemGray,
          ]))
    }
    if detail != nil { heading.textColor = .systemRed }
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 24, weight: .medium))
      icon.contentTintColor = heading.textColor
      message.attributedStringValue = body
      message.isSelectable = true
      scroll.documentView = message
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
    #else
      backgroundColor = .systemBackground
      icon.image = UIImage(systemName: name)
      icon.contentMode = .scaleAspectFit
      icon.tintColor = heading.textColor
      scroll.backgroundColor = .clear
      scroll.isEditable = false
      scroll.isSelectable = true
      scroll.textContainerInset = .zero
      scroll.textContainer.lineFragmentPadding = 0
      scroll.attributedText = body
    #endif
    addSubview(icon)
    addSubview(heading)
    addSubview(scroll)
    for button in actions { addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func draw(_ dirtyRect: NSRect) {
      NSColor.windowBackgroundColor.setFill()
      dirtyRect.fill()
    }
  #endif

  override func arrange(in rect: CGRect) {
    let width = max(1, min(rect.width - 48, 520))
    let left = floor((rect.width - width) / 2)
    let titleHeight = max(28, heading.contentSizeThatFits(width: width - 40).height)
    #if os(macOS)
      let height = message.contentSizeThatFits(width: width).height
      let step: CGFloat = 32
    #else
      let height = ceil(
        scroll.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      let step: CGFloat = 44
    #endif
    let widths = actions.map { max(88, ceil($0.intrinsicContentSize.width) + 8) }
    let stacked = widths.reduce(0, +) + CGFloat(actions.count - 1) * 8 > width
    let footer = stacked ? CGFloat(actions.count) * (step + 6) - 6 : step
    let messageHeight = min(height, max(0, rect.height - titleHeight - footer - 52))
    let top = max(0, floor((rect.height - titleHeight - footer - messageHeight - 28) / 2))
    icon.frame = CGRect(
      x: isLayoutRightToLeft ? left + width - 30 : left, y: top, width: 30, height: 28)
    heading.frame = CGRect(
      x: isLayoutRightToLeft ? left : left + 40, y: top, width: max(1, width - 40),
      height: titleHeight)
    scroll.frame = CGRect(x: left, y: heading.frame.maxY + 14, width: width, height: messageHeight)
    #if os(macOS)
      let room = max(1, scroll.contentSize.width)
      message.frame = CGRect(
        x: 0, y: 0, width: room, height: message.contentSizeThatFits(width: room).height)
    #endif
    var offset: CGFloat = 0
    for (button, intrinsic) in zip(actions, widths) {
      let span = stacked ? width : intrinsic
      let start = isLayoutRightToLeft ? left + width - span : left
      let displacement = stacked ? 0 : (isLayoutRightToLeft ? -offset : offset)
      button.frame = CGRect(
        x: start + displacement, y: scroll.frame.maxY + 14 + (stacked ? offset : 0),
        width: span, height: step)
      offset += stacked ? step + 6 : span + 8
    }
  }
}

final class BrowserBanner: NativeLayoutView {
  private let label: BrowserLabel
  private let icon = BrowserImageView()
  private let actions: [BrowserButton]
  #if os(macOS)
    private let material = NSVisualEffectView()
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
  #endif

  convenience init(error: BrowserError, dismiss: (() -> Void)? = nil) {
    let button = dismiss.map { BrowserButton("Dismiss", icon: "xmark", style: .plain, action: $0) }
    self.init(
      text: error.localizedDescription, symbol: "exclamationmark.triangle.fill",
      actions: button.map { [$0] } ?? [], lines: 3)
    identify(dismiss == nil ? "browser.errorBanner" : "browser.tab.errorBanner")
  }

  convenience init(
    blocked: BrowserBlockedPopup, open: @escaping () -> Void, dismiss: @escaping () -> Void
  ) {
    var actions: [BrowserButton] = []
    if blocked.url != nil { actions.append(BrowserButton("Open", action: open)) }
    actions.append(BrowserButton("Dismiss", icon: "xmark", style: .plain, action: dismiss))
    self.init(
      text: "Popup blocked: \(blocked.url?.absoluteString ?? "a window")",
      symbol: "rectangle.on.rectangle.slash", actions: actions)
    identify("browser.popupBlocked")
  }

  private init(text: String, symbol: String, actions: [BrowserButton], lines: Int = 1) {
    self.actions = actions
    label = BrowserLabel.browserLabel(text, lines: lines)
    super.init(frame: .zero)
    label.font = .preferredFont(forTextStyle: .callout)
    #if os(macOS)
      material.material = .popover
      material.blendingMode = .withinWindow
      material.wantsLayer = true
      material.layer?.cornerRadius = 8
      material.layer?.masksToBounds = true
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      label.toolTip = text
    #else
      material.layer.cornerRadius = 8
      material.clipsToBounds = true
      icon.image = UIImage(systemName: symbol)
      icon.contentMode = .scaleAspectFit
    #endif
    for view in [material, icon, label] as [BrowserPlatformView] { addSubview(view) }
    for button in actions { addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let room = actions.reduce(CGFloat(44)) { $0 + max(32, $1.intrinsicContentSize.width) + 8 }
    let width = min(limit.width ?? 480, ceil(label.intrinsicContentSize.width) + room)
    let text = label.contentSizeThatFits(width: max(1, width - room))
    return CGSize(width: width, height: max(actions.isEmpty ? 30 : 48, text.height + 16))
  }

  override func arrange(in rect: CGRect) {
    material.place(in: rect)
    let rtl = isLayoutRightToLeft
    icon.frame = CGRect(x: rtl ? rect.width - 28 : 8, y: rect.midY - 10, width: 20, height: 20)
    var offset: CGFloat = 8
    for button in actions.reversed() {
      let width = max(32, button.intrinsicContentSize.width)
      button.frame = CGRect(
        x: rtl ? offset : rect.width - offset - width, y: 2, width: width, height: rect.height - 4)
      offset += width + 8
    }
    let width = max(1, rect.width - offset - 36)
    let height = min(rect.height, label.contentSizeThatFits(width: width).height)
    label.frame = CGRect(
      x: rtl ? offset : 36, y: floor(rect.midY - height / 2), width: width, height: height)
  }
}
