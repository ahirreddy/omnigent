import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The connection state changes independently of the video surface, which stays mounted.
final class RemoteBrowserStatusOverlay: RemotePlatformView {
  private enum State: Equatable {
    case live, connecting
    case reconnecting(Bool)
    case stopped(title: String, detail: String, button: String?, id: String)
  }

  private let store: RemoteBrowserStore
  private let reopen: (@MainActor (String) -> Void)?
  private let observation = NativeObservation()
  private var statusView: RemotePlatformView?
  private var reconnecting: Bool {
    if case .reconnecting = state { return true }
    return false
  }
  private var state = State.live
  #if os(macOS)
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let messageView = NSScrollView()
    private let symbol = NSImageView()
    private let button = NSButton()
    override var isFlipped: Bool { true }
  #else
    private let title = UILabel()
    private let detail = UITextView()
    private var messageView: UITextView { detail }
    private let symbol = UIImageView()
    private let button = UIButton(configuration: .filled())
  #endif

  init(store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)?) {
    self.store = store
    self.reopen = reopen
    super.init(frame: .zero)
    configure()
    let canReopen = reopen != nil
    observation.bind {
      Self.presentation(store, canReopen: canReopen)
    } update: { [weak self] in
      self?.show($0)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private static func presentation(_ store: RemoteBrowserStore, canReopen: Bool) -> State {
    switch store.snapshot.connection {
    case .idle, .connecting: return .connecting
    case .reconnecting: return .reconnecting(store.wasAttached)
    case .attached where store.isChrome && store.snapshot.viewport == nil: return .connecting
    case .attached, .stopped: return .live
    case .closed where store.isChrome:
      return .stopped(
        title: "Chrome disconnected", detail: "Reconnect to see this session’s tabs.",
        button: "Reconnect", id: "unavailable")
    case .closed:
      let url = store.lastURL
      return .stopped(
        title: "This remote tab ended",
        detail: url.isEmpty ? "The page is no longer open on the agent's machine." : url,
        button: canReopen ? "Reopen" : nil, id: "ended")
    case .failed(.reconnectBudgetExhausted, _, false):
      return .stopped(
        title: "Can’t reconnect to this browser",
        detail: "Check the connection to the session’s host and try again.",
        button: "Retry", id: "unavailable")
    case .failed(.serverError(let reason), _, false) where store.isChrome:
      return .stopped(
        title: "Chrome Unavailable", detail: reason, button: "Retry", id: "unavailable")
    case .failed(_, let message, let signIn):
      return .stopped(
        title: "Remote Browser Unavailable",
        detail: signIn ? "\(message) Sign in again to continue." : message,
        button: store.isChrome && !signIn ? "Retry" : nil,
        id: "unavailable")
    }
  }

  private func configure() {
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      wantsLayer = true
      symbol.setAccessibilityElement(false)
      detail.isSelectable = true
      messageView.documentView = detail
      messageView.drawsBackground = false
      messageView.hasVerticalScroller = true
      messageView.autohidesScrollers = true
      button.target = self
      button.action = #selector(pressed)
      button.bezelStyle = .rounded
      button.bezelColor = .controlAccentColor
    #else
      title.numberOfLines = 0
      title.adjustsFontForContentSizeCategory = true
      detail.isEditable = false
      detail.backgroundColor = .clear
      detail.font = .preferredFont(forTextStyle: .body)
      detail.adjustsFontForContentSizeCategory = true
      detail.textContainerInset = .zero
      detail.textContainer.lineFragmentPadding = 0
      button.addTarget(self, action: #selector(pressed), for: .touchUpInside)
    #endif
    for child in [title, messageView, symbol, button] as [RemotePlatformView] { addSubview(child) }
  }

  private func show(_ next: State) {
    state = next
    isHidden = next == .live
    statusView?.removeFromSuperview()
    statusView = nil
    let id: String
    switch next {
    case .live: id = ""
    case .connecting:
      id = "connecting"
      statusView = LoadingCaptionView(title: "Connecting to the remote browser…")
    case .reconnecting(let wasAttached):
      id = "reconnecting"
      statusView = HostReconnectView(wasAttached: wasAttached, retry: store.foreground)
    case .stopped(let heading, let message, let command, let key):
      id = key
      showFailure(heading: heading, body: message, action: command, ended: key == "ended")
    }
    if let statusView { addSubview(statusView) }
    for field in [title, messageView, symbol] as [RemotePlatformView] {
      field.isHidden = statusView != nil
    }
    if statusView != nil { button.isHidden = true }
    #if os(macOS)
      setAccessibilityIdentifier("remote-browser.\(id)")
      needsDisplay = true
      needsLayout = true
    #else
      accessibilityIdentifier = "remote-browser.\(id)"
      backgroundColor = reconnecting ? .clear : .systemBackground
      setNeedsLayout()
    #endif
  }

  private func showFailure(heading: String, body: String, action: String?, ended: Bool) {
    let image = ended ? "globe.badge.chevron.backward" : "exclamationmark.triangle"
    button.isHidden = action == nil
    let commandID = action.map { "remote-browser.\($0.lowercased())" }
    #if os(macOS)
      title.stringValue = heading
      title.font = .preferredFont(forTextStyle: .title2)
      title.textColor = .labelColor
      title.alignment = .center
      detail.stringValue = body
      messageView.contentView.scroll(to: .zero)
      detail.alignment = .center
      detail.textColor = .secondaryLabelColor
      button.title = action ?? ""
      button.setAccessibilityIdentifier(commandID)
      button.setAccessibilityElement(action != nil)
      symbol.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 36, weight: .regular))
      symbol.contentTintColor = .secondaryLabelColor
    #else
      title.text = heading
      title.font = .preferredFont(forTextStyle: .title2)
      title.textColor = .label
      title.textAlignment = .center
      detail.text = body
      detail.textAlignment = .center
      detail.textColor = .secondaryLabel
      button.configuration?.title = action
      button.accessibilityIdentifier = commandID
      symbol.image = UIImage(
        systemName: image, withConfiguration: UIImage.SymbolConfiguration(pointSize: 36))
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .center
    #endif
  }

  @objc private func pressed() {
    if store.isChrome {
      store.retryConnection()
      return
    }
    switch store.snapshot.connection {
    case .closed: reopen?(store.lastURL)
    case .failed(.reconnectBudgetExhausted, _, false): store.foreground()
    default: break
    }
  }

  #if os(macOS)
    override func draw(_ dirtyRect: NSRect) {
      if !reconnecting {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
      }
    }

    override func layout() {
      super.layout()
      place()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return reconnecting && hit === self ? nil : hit
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      place()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return reconnecting && hit === self ? nil : hit
    }
  #endif

  private func place() {
    if let statusView {
      statusView.frame = bounds
      return
    }
    let width = max(1, min(bounds.width - 24, 450))
    let left = (bounds.width - width) / 2
    let size = CGSize(width: width, height: .greatestFiniteMagnitude)
    #if os(macOS)
      let limit = CGRect(origin: .zero, size: size)
      let titleHeight = ceil(title.cell?.cellSize(forBounds: limit).height ?? 0)
      let bodyHeight = ceil(detail.cell?.cellSize(forBounds: limit).height ?? 0)
      let buttonHeight: CGFloat = 32
    #else
      let titleHeight = ceil(title.sizeThatFits(size).height)
      let bodyHeight = ceil(detail.sizeThatFits(size).height)
      let buttonHeight = max(44, button.intrinsicContentSize.height)
    #endif
    let chrome = 52 + titleHeight + (button.isHidden ? 0 : buttonHeight + 16)
    let height = messageView.isHidden ? 0 : min(bodyHeight, max(0, bounds.height - chrome - 12))
    let top = floor((bounds.height - chrome - height) / 2)
    let icon = CGRect(x: (bounds.width - 40) / 2, y: top, width: 40, height: 40)
    symbol.frame = icon
    title.frame = CGRect(x: left, y: icon.maxY + 6, width: width, height: titleHeight)
    messageView.frame = CGRect(x: left, y: title.frame.maxY + 6, width: width, height: height)
    #if os(macOS)
      let textWidth = max(1, messageView.contentSize.width)
      let textLimit = CGRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)
      detail.frame = CGRect(
        x: 0, y: 0, width: textWidth,
        height: ceil(detail.cell?.cellSize(forBounds: textLimit).height ?? 0))
    #endif
    let buttonWidth = min(width, max(100, button.intrinsicContentSize.width + 24))
    button.frame = CGRect(
      x: (bounds.width - buttonWidth) / 2, y: messageView.frame.maxY + 16, width: buttonWidth,
      height: buttonHeight)
  }
}
