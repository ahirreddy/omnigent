import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Above a page an agent drives, the current owner and available control actions.
final class BrowserAgentStrip: NativeLayoutView {
  private let icon = BrowserImageView()
  private let message = BrowserLabel.browserLabel("", secondary: true)
  private let take = BrowserButton("Take Over", identifier: "browser.agent.takeOver")
  private let handBack = BrowserButton("Hand Back to Agent", identifier: "browser.agent.handBack")
  private let stop = BrowserButton("Stop", identifier: "browser.agent.stop")
  private let observation = NativeObservation()

  init(model: BrowserTabModel) {
    super.init(frame: .zero)
    identify("browser.agent.control")
    message.font = .preferredFont(forTextStyle: .callout)
    let help = "Take over and stop the agent's turn; the tab stays open"
    #if os(macOS)
      stop.toolTip = help
      for button in [take, handBack, stop] { button.controlSize = .small }
    #else
      stop.accessibilityHint = help
      icon.contentMode = .scaleAspectFit
      backgroundColor = .secondarySystemBackground
    #endif
    for child in [icon, message, take, handBack, stop] as [BrowserPlatformView] {
      addSubview(child)
    }
    take.pressed = { model.performAgentControl(.takeOver) }
    stop.pressed = { model.performAgentControl(.stop) }
    handBack.pressed = { model.performAgentControl(.handBack) }
    observation.bind {
      model.agentControl
    } update: { [weak self] in
      self?.show($0)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func show(_ control: BrowserAgentControl?) {
    isHidden = control == nil
    invalidateMeasurement()
    guard let control else { return }
    let symbol = control == .user ? "person.fill" : "cursorarrow.rays"
    #if os(macOS)
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.contentTintColor = control == .active ? .controlAccentColor : .secondaryLabelColor
    #else
      icon.image = UIImage(systemName: symbol)
      icon.tintColor = control == .active ? .tintColor : .secondaryLabel
    #endif
    message.browserText = Self.message(control)
    for button in [take, stop] { button.isHidden = control == .user }
    handBack.isHidden = control != .user
  }

  static func message(_ control: BrowserAgentControl) -> String {
    switch control {
    case .active, .idle: "Agent is controlling this tab"
    case .user: "You're in control · the agent is waiting"
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      let height: CGFloat = 32
    #else
      let height: CGFloat = 52
    #endif
    return CGSize(width: limit.width ?? 420, height: isHidden ? 0 : height)
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    icon.frame = CGRect(x: rtl ? rect.width - 30 : 12, y: rect.midY - 9, width: 18, height: 18)
    var trailing: CGFloat = 12
    for button in [stop, take, handBack] where !button.isHidden {
      let width = ceil(button.intrinsicContentSize.width)
      button.frame = CGRect(
        x: rtl ? trailing : rect.width - trailing - width,
        y: 4, width: width, height: max(0, rect.height - 8))
      trailing += width + 8
    }
    let height = message.intrinsicContentSize.height
    message.frame = CGRect(
      x: rtl ? trailing : 38, y: floor(rect.midY - height / 2),
      width: max(0, rect.width - trailing - 38), height: height)
  }
}

final class BrowserAgentActivityBorder: NativeLayoutView {
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      NSColor.controlAccentColor.setStroke()
      let border = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
      border.lineWidth = 2
      border.stroke()
    }
  #else
    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      layer.borderWidth = 2
      layer.borderColor = tintColor.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      layer.borderColor = tintColor.cgColor
    }
  #endif
}
