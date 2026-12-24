import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The toolbar and the remote video surface. One controller belongs to one store.
public final class RemoteBrowserTabController: NativeViewController {
  /// The connection shown by this tab.
  public let store: RemoteBrowserStore
  private let page: RemoteBrowserPage
  /// An attached tab may be retained in a hidden split or background tab.
  public var isTabVisible: Bool {
    get { page.isTabVisible }
    set { page.isTabVisible = newValue }
  }

  /// Creates a tab with optional reopen, session list, and tab overview controls.
  public init(
    store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)? = nil,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: RemotePlatformView? = nil
  ) {
    self.store = store
    page = RemoteBrowserPage(
      store: store, reopen: reopen, showSessions: showSessions, tabsButton: tabsButton)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  /// Installs the native page without wrapping its video surface.
  public override func loadView() {
    view = page
    #if os(iOS)
      page.chrome.presenter = self
    #endif
  }

  #if os(iOS)
    /// The phone's address bar replaces the app navigation bar.
    public var hidesNavigationBar: Bool { traitCollection.horizontalSizeClass == .compact }
  #endif
}

final class RemoteBrowserPage: RemotePlatformView {
  let store: RemoteBrowserStore
  let surface: RemoteBrowserView
  let status: RemoteBrowserStatusOverlay
  private var visible = false
  var isTabVisible = true { didSet { updateVisibility() } }
  #if os(macOS)
    private let toolbar: RemoteBrowserToolbar
    private let controls: RemoteBrowserControlStrip
    private let progress = NSProgressIndicator()
    private let separator = NSBox()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let observation = NativeObservation()
    override var isFlipped: Bool { true }

    private struct State: Equatable {
      let progress: Double?
      let notice: String?
      let hasControls: Bool
    }
  #else
    let chrome: RemoteBrowserTouchLayout
  #endif

  init(
    store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)? = nil,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: RemotePlatformView? = nil
  ) {
    self.store = store
    surface = RemoteBrowserView(store: store)
    status = RemoteBrowserStatusOverlay(store: store, reopen: reopen)
    #if os(macOS)
      toolbar = RemoteBrowserToolbar(store: store)
      controls = RemoteBrowserControlStrip(store: store)
    #else
      chrome = RemoteBrowserTouchLayout(
        store: store, showSessions: showSessions, tabsButton: tabsButton)
    #endif
    super.init(frame: .zero)
    addSubview(surface)
    addSubview(status)
    #if os(macOS)
      installChrome()
    #else
      accessibilityIdentifier = "remote-browser.tab"
      chrome.install(in: self)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func updateVisibility() {
    #if os(macOS)
      let next = unsafe window != nil && isTabVisible
    #else
      let next = window != nil && isTabVisible
    #endif
    guard visible != next else { return }
    visible = next
    store.setVisible(next)
  }

  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateVisibility()
    }

    private func installChrome() {
      setAccessibilityIdentifier("remote-browser.tab")
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      separator.boxType = .separator
      progress.style = .bar
      progress.isIndeterminate = false
      progress.maxValue = 1
      progress.setAccessibilityIdentifier("remote-browser.progress")
      notice.setAccessibilityIdentifier("remote-browser.notice")
      notice.font = .preferredFont(forTextStyle: .callout)
      notice.alignment = .center
      notice.isBezeled = true
      notice.bezelStyle = .roundedBezel
      notice.drawsBackground = true
      for child in [toolbar, progress, separator, controls, notice] as [NSView] {
        addSubview(child)
      }
      observation.bind { [store] in
        let navigation = store.navigation
        let fraction = navigation.progress.isFinite ? navigation.progress : 0
        let state = RemoteControlStatus(
          connection: store.snapshot.connection, control: store.snapshot.control)
        return State(
          progress: navigation.loading ? min(1, max(0.05, fraction)) : nil,
          notice: store.notice, hasControls: !store.isChrome && state.kind != .unavailable)
      } update: { [weak self] state in
        guard let self else { return }
        progress.isHidden = state.progress == nil
        progress.doubleValue = state.progress ?? 0
        controls.isHidden = !state.hasControls
        notice.isHidden = state.notice == nil
        notice.stringValue = state.notice ?? ""
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      toolbar.frame = CGRect(x: 0, y: 0, width: width, height: 40)
      progress.frame = CGRect(x: 0, y: 40, width: width, height: 2)
      separator.frame = CGRect(x: 0, y: 42, width: width, height: 1)
      controls.frame = CGRect(x: 0, y: 43, width: width, height: controls.isHidden ? 0 : 32)
      let top = controls.frame.maxY
      let page = CGRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
      if surface.frame != page { surface.frame = page }
      status.frame = page
      guard !notice.isHidden else { return }
      let available = max(1, width - 24)
      let size =
        notice.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: available, height: page.height))
        ?? .zero
      let messageWidth = min(available, ceil(size.width) + 24)
      let height = min(ceil(size.height) + 12, page.height)
      notice.frame = CGRect(
        x: (width - messageWidth) / 2, y: max(top, bounds.height - height - 12),
        width: messageWidth, height: height)
    }
  #else
    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateVisibility()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      chrome.layout(in: self)
    }
  #endif
}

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

#if os(macOS)
  typealias RemoteStreamSettingsContainer = NSView
  private typealias Caption = NSTextField
  private typealias StreamPicker = NSPopUpButton
#else
  typealias RemoteStreamSettingsContainer = UIScrollView
  private typealias Caption = UILabel
  private typealias StreamPicker = UIButton
#endif

/// The selected options are always the choices confirmed by the host.
struct RemoteStreamOptions: Equatable {
  struct Item: Equatable {
    let title: String
    let change: RemoteStreamChange
    var available = true
  }

  let title: String
  let key: String
  let items: [Item]
  let enabled: Bool
  let selected: Int

  init(title: String, key: String, items: [Item], settings: RemoteBrowserSettings, enabled: Bool) {
    self.title = title
    self.key = key
    self.items = items
    self.enabled = enabled
    selected = items.firstIndex { $0.change.matches(settings) } ?? 0
  }

  static func choices(for store: RemoteBrowserStore) -> [Self] {
    guard let settings = store.liveStreamSettings else { return [] }
    let enabled = store.canSendInput && store.pendingStreamChange == nil
    let rates = Set([5, 10, 15, 24, 30, 45, 60, settings.maxFps]).sorted()
    let scales = Set([0.25, 0.5, 0.75, 1, settings.scale]).sorted()
    let codecs = store.snapshot.offeredCodecs
    var offered = codecs.map { Item(title: $0.title, change: .codec($0)) }
    if !codecs.contains(settings.codec) {
      offered.append(
        Item(title: settings.codec.title, change: .codec(settings.codec), available: false))
    }
    return [
      Self(
        title: "Frame-rate target", key: "fps",
        items: rates.map { Item(title: "\($0) fps", change: .frameRate($0)) },
        settings: settings, enabled: enabled),
      Self(
        title: "Quality", key: "quality",
        items: [
          Item(title: "Low", change: .quality(.low)),
          Item(title: "Medium", change: .quality(.medium)),
          Item(title: "High", change: .quality(.high)),
        ], settings: settings, enabled: enabled),
      Self(title: "Codec", key: "codec", items: offered, settings: settings, enabled: enabled),
      Self(
        title: "H.264 scale", key: "scale",
        items: scales.map { Item(title: $0.formatted(.percent), change: .scale($0)) },
        settings: settings, enabled: enabled && settings.codec != .jpeg),
    ]
  }
}

extension StreamCodec {
  fileprivate var title: String {
    switch self {
    case .auto: "Automatic"
    case .h264: "H.264"
    case .jpeg: "JPEG"
    }
  }
}

/// A retained inspector for the stream. Statistics are requested only while it's attached.
final class RemoteStreamSettingsView: RemoteStreamSettingsContainer {
  private let store: RemoteBrowserStore
  private let observation = NativeObservation()
  private var inspecting = false
  var done: (() -> Void)?
  private let title = caption("Video Settings")
  private let rateTitle = caption("Delivered rate")
  private let rate = caption("")
  private let message = caption("")
  private let notice = caption("")
  private let hint = caption(
    "The host targets at least 30 fps during user control. Idle pages send fewer frames.")
  private var rows: [(Caption, StreamPicker)] = []
  private var choices: [RemoteStreamOptions] = []
  private struct State: Equatable {
    let choices: [RemoteStreamOptions]
    let rate: String
    let message: String
    let notice: String?
  }

  #if os(macOS)
    private let close = NSButton(title: "Done", target: nil, action: nil)
    override var isFlipped: Bool { true }
  #else
    private let close = UIButton(type: .system)
  #endif

  init(store: RemoteBrowserStore) {
    self.store = store
    super.init(frame: CGRect(x: 0, y: 0, width: 340, height: 354))
    #if os(macOS)
      close.target = self
      close.action = #selector(finish)
      close.bezelStyle = .rounded
      hint.textColor = .secondaryLabelColor
      notice.setAccessibilityIdentifier("remote-browser.video.notice")
      rate.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    #else
      backgroundColor = .systemBackground
      close.setTitle("Done", for: .normal)
      close.addTarget(self, action: #selector(finish), for: .touchUpInside)
      hint.textColor = .secondaryLabel
      notice.accessibilityIdentifier = "remote-browser.video.notice"
      rate.font = .monospacedDigitSystemFont(ofSize: 16, weight: .regular)
    #endif
    title.font = .preferredFont(forTextStyle: .headline)
    hint.font = .preferredFont(forTextStyle: .caption1)
    for child in [title, close, rateTitle, rate, message, hint, notice] as [RemotePlatformView] {
      addSubview(child)
    }
    observation.bind {
      Self.presentation(for: store)
    } update: { [weak self] in
      self?.show($0)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private static func presentation(for store: RemoteBrowserStore) -> State {
    let choices = RemoteStreamOptions.choices(for: store)
    let message: String
    if choices.isEmpty {
      message = "Waiting for the host’s video settings…"
    } else if store.pendingStreamChange != nil {
      message = "Waiting for the host to confirm…"
    } else if !store.canSendInput {
      message = "Only the person controlling this tab can change its video settings."
    } else {
      message = ""
    }
    let rate: String
    if let fps = store.snapshot.stats?.fps, fps.isFinite {
      rate = "\(fps.formatted(.number.precision(.fractionLength(1)))) fps"
    } else {
      rate = "Measuring…"
    }
    return State(choices: choices, rate: rate, message: message, notice: store.notice)
  }

  private func show(_ state: State) {
    if choices != state.choices {
      choices = state.choices
      while rows.count > choices.count {
        let (name, picker) = rows.removeLast()
        name.removeFromSuperview()
        picker.removeFromSuperview()
      }
      for (index, choice) in choices.enumerated() {
        if index == rows.count {
          let label = Self.caption(choice.title)
          let picker = StreamPicker()
          addSubview(label)
          addSubview(picker)
          rows.append((label, picker))
        }
        configure(rows[index].1, choice)
      }
    }
    rateTitle.isHidden = choices.isEmpty
    rate.isHidden = choices.isEmpty
    hint.isHidden = choices.isEmpty
    message.isHidden = state.message.isEmpty
    notice.isHidden = state.notice == nil
    #if os(macOS)
      message.font = .preferredFont(forTextStyle: choices.isEmpty ? .body : .caption1)
      rate.stringValue = state.rate
      message.stringValue = state.message
      notice.stringValue = state.notice ?? ""
      needsLayout = true
    #else
      message.font = .preferredFont(forTextStyle: choices.isEmpty ? .body : .caption1)
      rate.text = state.rate
      message.text = state.message
      notice.text = state.notice
      setNeedsLayout()
    #endif
  }

  private func configure(_ picker: StreamPicker, _ choice: RemoteStreamOptions) {
    let id = "remote-browser.video.\(choice.key)"
    picker.isEnabled = choice.enabled
    #if os(macOS)
      picker.setAccessibilityIdentifier(id)
      picker.setAccessibilityLabel(choice.title)
      let menu = NSMenu()
      menu.autoenablesItems = false
      for item in choice.items {
        let action = menu.addItem(
          withTitle: item.title, action: #selector(changed(_:)), keyEquivalent: "")
        action.isEnabled = item.available
        action.target = self
        action.representedObject = item.change
      }
      picker.menu = menu
      picker.selectItem(at: choice.selected)
    #else
      picker.configuration = .bordered()
      picker.configuration?.title = choice.items[choice.selected].title
      picker.showsMenuAsPrimaryAction = true
      picker.accessibilityIdentifier = id
      picker.accessibilityLabel = choice.title
      picker.menu = UIMenu(
        children: choice.items.enumerated().map { index, item in
          UIAction(
            title: item.title, attributes: item.available ? [] : .disabled,
            state: index == choice.selected ? .on : .off
          ) { [weak store] _ in
            store?.changeStream(item.change)
          }
        })
    #endif
  }

  @objc private func finish() { done?() }

  private func updateVisibility(_ visible: Bool) {
    guard visible != inspecting else { return }
    inspecting = visible
    store.inspectStream(visible)
  }

  #if os(macOS)
    @objc private func changed(_ item: NSMenuItem) {
      guard let change = item.representedObject as? RemoteStreamChange else { return }
      store.changeStream(change)
      for (index, row) in rows.enumerated() where unsafe item.menu === row.1.menu {
        row.1.selectItem(at: choices[index].selected)
      }
    }

    private static func caption(_ text: String) -> Caption {
      NSTextField(wrappingLabelWithString: text)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateVisibility(unsafe window != nil)
    }

    override func layout() {
      super.layout()
      place(in: bounds, step: 32)
    }
  #else
    private static func caption(_ text: String) -> Caption {
      let label = UILabel()
      label.font = .preferredFont(forTextStyle: .body)
      label.adjustsFontForContentSizeCategory = true
      label.text = text
      label.numberOfLines = 0
      return label
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateVisibility(window != nil)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let step = max(46, ceil(title.font.lineHeight + 16))
      place(in: CGRect(origin: .zero, size: bounds.size), step: step)
    }
  #endif

  private func place(in rect: CGRect, step: CGFloat) {
    let left = rect.minX + 16
    let width = max(1, rect.width - 32)
    var top = rect.minY + 12
    let half = floor(width / 2)
    title.frame = CGRect(x: left, y: top, width: max(1, width - 80), height: step)
    close.frame = CGRect(x: left + width - 70, y: top, width: 70, height: step)
    top += step + 6
    for (label, picker) in rows {
      #if os(macOS)
        let height = step
      #else
        let size = CGSize(width: half, height: .greatestFiniteMagnitude)
        let height = max(step, ceil(label.sizeThatFits(size).height) + 8)
      #endif
      label.frame = CGRect(x: left, y: top, width: half, height: height)
      picker.frame = CGRect(x: left + half, y: top + 2, width: half, height: height - 4)
      top += height
    }
    if !rate.isHidden {
      rateTitle.frame = CGRect(x: left, y: top, width: half, height: step)
      rate.frame = CGRect(x: left + half, y: top, width: half, height: step)
      top += step
    }
    for field in [message, hint, notice] where !field.isHidden {
      let area = CGSize(width: width, height: .greatestFiniteMagnitude)
      #if os(macOS)
        let height = ceil(
          field.cell?.cellSize(forBounds: CGRect(origin: .zero, size: area)).height ?? 0)
      #else
        let height = ceil(field.sizeThatFits(area).height)
      #endif
      field.frame = CGRect(x: left, y: top + 6, width: width, height: height)
      top += 6 + height
    }
    #if os(iOS)
      let size = CGSize(width: rect.width, height: ceil(top + 12))
      if size != contentSize { contentSize = size }
    #endif
  }
}

extension RemoteViewportMode {
  var icon: String {
    switch self {
    case .keep: "aspectratio"
    case .fitWindow: "arrow.up.left.and.arrow.down.right"
    case .fixed: "ruler"
    case .mobile: "iphone"
    }
  }

  var fixedTitle: String {
    if case .fixed(let size) = self { return "Set Remote Size (\(size.label))" }
    return "Set Remote Size"
  }
}

extension RemoteBrowserStore {
  var customSizeInitial: RemoteViewportSize {
    if case .fixed(let size) = viewportMode { return size }
    let viewport = snapshot.viewport
    return RemoteViewportSize(
      width: Int(viewport?.width ?? 1280), height: Int(viewport?.height ?? 800))
  }
}

/// A custom viewport uses whole CSS pixels, including when the fields show grouping separators.
enum RemoteSizeForm {
  static func parse(width: String, height: String, sharp: Bool) -> RemoteViewportSize? {
    func edge(_ text: String) -> Int? {
      let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let value = Int(raw) { return value }
      do {
        let value = try Int(raw, format: .number, lenient: false)
        return value.formatted() == raw ? value : nil
      } catch {
        return nil
      }
    }
    guard let width = edge(width), let height = edge(height),
      (200...3840).contains(width), (200...3840).contains(height)
    else { return nil }
    return RemoteViewportSize(width: width, height: height, dpr: sharp ? 2 : 1)
  }
}

#if os(macOS)
  final class RemoteViewportMenu: NSPopUpButton {
    private let store: RemoteBrowserStore
    private let observation = NativeObservation()
    private struct Options: Equatable {
      let mode: RemoteViewportMode
      let canControl: Bool
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero, pullsDown: true)
      isBordered = false
      imagePosition = .imageOnly
      toolTip = "Remote viewport size"
      setAccessibilityIdentifier("remote-browser.viewport")
      setAccessibilityElement(true)
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      observation.bind {
        Options(mode: store.viewportMode, canControl: store.canSendInput)
      } update: { [weak self] options in
        self?.refresh(options)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func refresh(_ options: Options) {
      let current = options.mode
      let menu = NSMenu()
      menu.autoenablesItems = false
      let name = "Viewport: \(current.title)"
      setAccessibilityLabel(name)
      let label = menu.addItem(withTitle: name, action: nil, keyEquivalent: "")
      label.image = NSImage(systemSymbolName: current.icon, accessibilityDescription: name)
      func choice(_ mode: RemoteViewportMode, in menu: NSMenu, id: String) {
        let item = menu.addItem(
          withTitle: mode.title, action: #selector(selectMode(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = mode
        item.state = current == mode ? .on : .off
        item.setAccessibilityIdentifier("remote-browser.viewport.\(id)")
        if case .fixed = mode { return }
        item.image = NSImage(systemSymbolName: mode.icon, accessibilityDescription: nil)
      }
      choice(.keep, in: menu, id: "keep")
      choice(.fitWindow, in: menu, id: "fit")
      let parent = menu.addItem(withTitle: current.fixedTitle, action: nil, keyEquivalent: "")
      parent.image = NSImage(systemSymbolName: "ruler", accessibilityDescription: nil)
      parent.setAccessibilityIdentifier("remote-browser.viewport.fixed")
      let presets = NSMenu(title: current.fixedTitle)
      presets.autoenablesItems = false
      parent.submenu = presets
      for size in RemoteViewportMode.presets {
        choice(.fixed(size), in: presets, id: "preset.\(size.width)x\(size.height)")
      }
      presets.addItem(.separator())
      let custom = presets.addItem(
        withTitle: "Custom Size…", action: #selector(editSize), keyEquivalent: "")
      custom.target = self
      custom.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
      custom.setAccessibilityIdentifier("remote-browser.viewport.custom")
      if !options.canControl {
        menu.addItem(.separator())
        menu.addItem(withTitle: "Applies while you are in control", action: nil, keyEquivalent: "")
          .isEnabled = false
      }
      self.menu = menu
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
      if let mode = sender.representedObject as? RemoteViewportMode { store.viewportMode = mode }
    }

    @objc private func editSize() {
      guard let window = unsafe window else { return }
      let size = RemoteCustomSizeSheet(initial: store.customSizeInitial) { [store] in
        store.viewportMode = .fixed($0)
      }
      let sheet = NSWindow(
        contentRect: size.bounds, styleMask: [.titled], backing: .buffered, defer: false)
      sheet.title = "Custom Size"
      sheet.contentView = size
      sheet.initialFirstResponder = size.widthField
      window.beginSheet(sheet)
    }
  }

  final class RemoteCustomSizeSheet: NSView, NSTextFieldDelegate {
    let widthField = NSTextField()
    private let heightField = NSTextField()
    private let sharp = NSButton(
      checkboxWithTitle: "Sharp Text (2× pixels)", target: nil, action: nil)
    private let apply = NSButton(title: "Apply", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let save: (RemoteViewportSize) -> Void
    override var isFlipped: Bool { true }

    init(initial: RemoteViewportSize, apply save: @escaping (RemoteViewportSize) -> Void) {
      self.save = save
      super.init(frame: CGRect(x: 0, y: 0, width: 340, height: 254))
      let heading = NSTextField(labelWithString: "Remote size in CSS pixels")
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.frame = CGRect(x: 20, y: 20, width: 300, height: 20)
      addSubview(heading)
      setUp(widthField, label: "Width", value: initial.width, top: 52)
      setUp(heightField, label: "Height", value: initial.height, top: 88)
      let help = NSTextField(labelWithString: "200 to 3840 pixels on each side.")
      help.font = .preferredFont(forTextStyle: .caption1)
      help.textColor = .secondaryLabelColor
      help.frame = CGRect(x: 20, y: 124, width: 300, height: 20)
      addSubview(help)
      sharp.state = initial.dpr > 1 ? .on : .off
      sharp.frame = CGRect(x: 20, y: 154, width: 300, height: 22)
      sharp.setAccessibilityIdentifier("remote-browser.viewport.custom.sharp")
      addSubview(sharp)
      for button in [cancel, apply] {
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(finish(_:))
        button.keyEquivalent = button === apply ? "\r" : "\u{1b}"
        button.frame = CGRect(x: button === apply ? 230 : 130, y: 204, width: 92, height: 32)
        addSubview(button)
      }
      apply.setAccessibilityIdentifier("remote-browser.viewport.custom.apply")
      apply.isEnabled = size != nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func setUp(_ field: NSTextField, label: String, value: Int, top: CGFloat) {
      let caption = NSTextField(labelWithString: label)
      caption.frame = CGRect(x: 20, y: top + 4, width: 80, height: 20)
      addSubview(caption)
      field.frame = CGRect(x: 104, y: top, width: 216, height: 26)
      field.stringValue = value.formatted()
      field.placeholderString = label
      field.setAccessibilityLabel(label)
      field.setAccessibilityIdentifier("remote-browser.viewport.custom.\(label.lowercased())")
      field.delegate = self
      addSubview(field)
    }

    private var size: RemoteViewportSize? {
      RemoteSizeForm.parse(
        width: widthField.stringValue, height: heightField.stringValue, sharp: sharp.state == .on)
    }

    func controlTextDidChange(_ notification: Notification) { apply.isEnabled = size != nil }

    @objc private func finish(_ button: NSButton) {
      if button === apply {
        guard let size else { return }
        save(size)
      }
      if let window = unsafe window { window.sheetParent?.endSheet(window) }
    }
  }
#endif
