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

final class RemoteBrowserPage: NativeLayoutView {
  let store: RemoteBrowserStore
  let surface: RemoteBrowserView
  let status: RemoteBrowserStatusOverlay
  private var visible = false
  var isTabVisible = true { didSet { updateVisibility() } }
  #if os(macOS)
    private let toolbar: RemoteBrowserToolbar
    private let controls: RemoteBrowserControlStrip
    private let progress = NSProgressIndicator()
    private let separator = NativeRule()
    private let notice = NativeLabel(font: .preferredFont(forTextStyle: .callout))
    private let observation = NativeObservation()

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
    attachmentDidChange = { [weak self] _ in self?.updateVisibility() }
    #if os(macOS)
      installChrome()
    #else
      identify("remote-browser.tab")
      chrome.install(in: self)
    #endif
  }

  private func updateVisibility() {
    let next = isAttachedToWindow && isTabVisible
    guard visible != next else { return }
    visible = next
    store.setVisible(next)
  }

  #if os(macOS)
    private func installChrome() {
      configureAccessibility(id: "remote-browser.tab", role: .group, isElement: true)
      progress.style = .bar
      progress.isIndeterminate = false
      progress.maxValue = 1
      progress.identify("remote-browser.progress")
      notice.identify("remote-browser.notice")
      notice.align(.center)
      notice.isBezeled = true
      notice.bezelStyle = .roundedBezel
      notice.drawsBackground = true
      for child in [toolbar, progress, separator, controls, notice] as [NativeView] {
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
        notice.value = state.notice ?? ""
        requestLayout()
      }
    }

    override func arrange(in rect: CGRect) {
      let width = rect.width
      toolbar.place(x: 0, y: 0, width: width, height: 40)
      progress.place(x: 0, y: 40, width: width, height: 2)
      separator.place(x: 0, y: 42, width: width, height: 1)
      controls.place(x: 0, y: 43, width: width, height: controls.isHidden ? 0 : 32)
      let top = controls.frame.maxY
      let page = CGRect(x: 0, y: top, width: width, height: max(0, rect.height - top))
      surface.place(in: page)
      status.place(in: page)
      guard !notice.isHidden else { return }
      let available = max(1, width - 24)
      let size = notice.contentSizeThatFits(width: available, height: page.height)
      let messageWidth = min(available, ceil(size.width) + 24)
      let height = min(ceil(size.height) + 12, page.height)
      notice.place(
        x: (width - messageWidth) / 2, y: max(top, rect.height - height - 12),
        width: messageWidth, height: height)
    }
  #else
    override func arrange(in rect: CGRect) {
      chrome.layout(in: self)
    }
  #endif
}

/// The connection state changes independently of the video surface, which stays mounted.
final class RemoteBrowserStatusOverlay: NativeLayoutView {
  private enum State: Equatable {
    case live, connecting
    case reconnecting(Bool)
    case stopped(title: String, detail: String, button: String?, id: String)
  }

  private let store: RemoteBrowserStore
  private let reopen: (@MainActor (String) -> Void)?
  private let observation = NativeObservation()
  private var statusView: NativeView?
  private var state = State.live
  private var reconnecting: Bool {
    if case .reconnecting = state { return true }
    return false
  }
  private let title = NativeLabel(font: .preferredFont(forTextStyle: .title2))
  private let detail = NativeSelectableText(secondary: true)
  private lazy var messageView = NativeScrollPane(content: detail)
  private let symbol = NativeIcon()
  private let button = NativeButton("", role: .primary)

  init(store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)?) {
    self.store = store
    self.reopen = reopen
    super.init(frame: .zero)
    title.align(.center)
    detail.alignment = .center
    button.onPress = { [weak self] in self?.pressed() }
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
      button.keyEquivalent = ""
      button.bezelColor = .controlAccentColor
    #endif
    for child in [title, messageView, symbol, button] as [NativeView] { addSubview(child) }
    let canReopen = reopen != nil
    observation.bind {
      Self.presentation(store, canReopen: canReopen)
    } update: { [weak self] in
      self?.show($0)
    }
  }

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

  private var overlayBackground: NativeColor {
    #if os(macOS)
      .windowBackgroundColor
    #else
      .systemBackground
    #endif
  }

  private func applyBackground() {
    setSurface(background: reconnecting ? .clear : overlayBackground)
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
    for field in [title, messageView, symbol] as [NativeView] {
      field.isHidden = statusView != nil
    }
    if statusView != nil { button.isHidden = true }
    identify("remote-browser.\(id)")
    applyBackground()
    requestLayout()
  }

  private func showFailure(heading: String, body: String, action: String?, ended: Bool) {
    let image = ended ? "globe.badge.chevron.backward" : "exclamationmark.triangle"
    button.isHidden = action == nil
    let commandID = action.map { "remote-browser.\($0.lowercased())" }
    title.value = heading
    detail.text = body
    messageView.move(to: 0)
    button.setTitle(action ?? "")
    button.configureAccessibility(id: commandID, isElement: action != nil)
    symbol.show(symbol: image, pointSize: 36)
  }

  private func pressed() {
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
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyBackground()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return reconnecting && hit === self ? nil : hit
    }
  #else
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return reconnecting && hit === self ? nil : hit
    }
  #endif

  override func arrange(in rect: CGRect) {
    if let statusView {
      statusView.place(in: rect)
      return
    }
    let width = max(1, min(rect.width - 24, 450))
    let left = (rect.width - width) / 2
    let titleHeight = title.height(for: width)
    let bodyHeight = detail.height(for: width)
    #if os(macOS)
      let buttonHeight: CGFloat = 32
    #else
      let buttonHeight = max(44, button.contentSizeThatFits().height)
    #endif
    let chrome = 52 + titleHeight + (button.isHidden ? 0 : buttonHeight + 16)
    let height = messageView.isHidden ? 0 : min(bodyHeight, max(0, rect.height - chrome - 12))
    let top = floor((rect.height - chrome - height) / 2)
    symbol.place(x: (rect.width - 40) / 2, y: top, width: 40, height: 40)
    title.place(x: left, y: symbol.frame.maxY + 6, width: width, height: titleHeight)
    messageView.place(x: left, y: title.frame.maxY + 6, width: width, height: height)
    let buttonWidth = min(width, max(100, button.contentSizeThatFits().width + 24))
    button.place(
      x: (rect.width - buttonWidth) / 2, y: messageView.frame.maxY + 16, width: buttonWidth,
      height: buttonHeight)
  }
}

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
final class RemoteStreamSettingsView: NativeLayoutView {
  private final class Content: NativeLayoutView {
    var layoutBlock: ((CGFloat, Bool) -> CGFloat)?

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? 340
      return CGSize(width: width, height: layoutBlock?(width, false) ?? 0)
    }

    override func arrange(in rect: CGRect) {
      _ = layoutBlock?(rect.width, true)
    }
  }

  private let store: RemoteBrowserStore
  private let observation = NativeObservation()
  private var inspecting = false
  var done: (() -> Void)?
  private let content = Content(frame: .zero)
  private lazy var scroll = NativeScrollPane(content: content)
  private let title = NativeLabel("Video Settings", font: .preferredFont(forTextStyle: .headline))
  private let close = NativeButton("Done")
  private let rateTitle = NativeLabel("Delivered rate")
  private let rate = NativeLabel()
  private let message = NativeLabel()
  private let notice = NativeLabel()
  private let hint = NativeLabel(
    "The host targets at least 30 fps during user control. Idle pages send fewer frames.",
    font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private var rows: [(NativeLabel, NativeChoicePicker)] = []
  private var choices: [RemoteStreamOptions] = []

  private struct State: Equatable {
    let choices: [RemoteStreamOptions]
    let rate: String
    let message: String
    let notice: String?
  }

  init(store: RemoteBrowserStore) {
    self.store = store
    super.init(frame: CGRect(x: 0, y: 0, width: 340, height: 354))
    #if os(iOS)
      setSurface(background: .systemBackground)
      rate.font = .monospacedDigit(size: 16)
    #else
      rate.font = .monospacedDigit(size: 13)
    #endif
    close.onPress = { [weak self] in self?.done?() }
    notice.identify("remote-browser.video.notice")
    for child in [title, close, rateTitle, rate, message, hint, notice] as [NativeView] {
      content.addSubview(child)
    }
    content.layoutBlock = { [weak self] width, place in
      self?.layoutContent(width: width, place: place) ?? 0
    }
    addSubview(scroll)
    attachmentDidChange = { [weak self] visible in self?.updateVisibility(visible) }
    observation.bind {
      Self.presentation(for: store)
    } update: { [weak self] in
      self?.show($0)
    }
  }

  override func arrange(in rect: CGRect) { scroll.place(in: rect) }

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
          let label = NativeLabel(choice.title)
          let picker = NativeChoicePicker()
          content.addSubview(label)
          content.addSubview(picker)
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
    message.font = .preferredFont(forTextStyle: choices.isEmpty ? .body : .caption1)
    rate.value = state.rate
    message.value = state.message
    notice.value = state.notice ?? ""
    content.invalidateMeasurement()
    requestLayout()
  }

  private func configure(_ picker: NativeChoicePicker, _ choice: RemoteStreamOptions) {
    picker.identify("remote-browser.video.\(choice.key)", label: choice.title)
    picker.isEnabled = choice.enabled
    picker.items = choice.items.enumerated().map { index, item in
      NativeMenuItem(
        title: item.title, identifier: "\(index)", isEnabled: item.available,
        isSelected: index == choice.selected
      ) { [weak self, weak picker] in
        self?.store.changeStream(item.change)
        picker?.selectedID = "\(choice.selected)"
      }
    }
    picker.selectedID = "\(choice.selected)"
  }

  private func updateVisibility(_ visible: Bool) {
    guard visible != inspecting else { return }
    inspecting = visible
    store.inspectStream(visible)
  }

  private func layoutContent(width totalWidth: CGFloat, place: Bool) -> CGFloat {
    #if os(macOS)
      let step: CGFloat = 32
    #else
      let step = max(46, ceil((title.font?.lineHeight ?? 17) + 16))
    #endif
    let left: CGFloat = 16
    let width = max(1, totalWidth - 32)
    var top: CGFloat = 12
    let half = floor(width / 2)
    if place {
      title.place(x: left, y: top, width: max(1, width - 80), height: step)
      close.place(x: left + width - 70, y: top, width: 70, height: step)
    }
    top += step + 6
    for (label, picker) in rows {
      let height = max(step, label.height(for: half) + 8)
      if place {
        label.place(x: left, y: top, width: half, height: height)
        picker.place(x: left + half, y: top + 2, width: half, height: height - 4)
      }
      top += height
    }
    if !rate.isHidden {
      if place {
        rateTitle.place(x: left, y: top, width: half, height: step)
        rate.place(x: left + half, y: top, width: half, height: step)
      }
      top += step
    }
    for field in [message, hint, notice] where !field.isHidden {
      let height = field.height(for: width)
      if place { field.place(x: left, y: top + 6, width: width, height: height) }
      top += 6 + height
    }
    return ceil(top + 12)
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

/// Cross-platform custom remote viewport size form presented via ``NativeViewContext/presentSheet``.
final class RemoteCustomSizeSheet: NativeLayoutView {
  let widthField = NativeTextField(
    "Width", id: "remote-browser.viewport.custom.width", label: "Width")
  private let heightField = NativeTextField(
    "Height", id: "remote-browser.viewport.custom.height", label: "Height")
  private let sharp: NativeToggle
  private let apply: NativeButton
  private let stack = NativeStack(.vertical, spacing: 12, insets: .init(20))
  private let save: (RemoteViewportSize) -> Void
  private let dismiss: () -> Void

  init(
    initial: RemoteViewportSize, dismiss: @escaping @MainActor () -> Void,
    apply save: @escaping @MainActor (RemoteViewportSize) -> Void
  ) {
    self.save = save
    self.dismiss = dismiss
    sharp = NativeToggle(
      isOn: initial.dpr > 1, label: "Sharp Text (2× pixels)",
      id: "remote-browser.viewport.custom.sharp")
    apply = NativeButton("Apply", role: .primary, id: "remote-browser.viewport.custom.apply")
    super.init(frame: CGRect(x: 0, y: 0, width: 340, height: 254))
    widthField.value = initial.width.formatted()
    heightField.value = initial.height.formatted()
    #if os(iOS)
      widthField.textField.keyboardType = .numberPad
      heightField.textField.keyboardType = .numberPad
    #endif
    for field in [widthField, heightField] {
      field.changed = { [weak self] _ in self?.validate() }
      field.submitted = { [weak self] in self?.submit() }
      field.escaped = dismiss
    }
    sharp.onChange = { [weak self] _ in self?.validate() }
    apply.onPress = { [weak self] in self?.submit() }
    let cancel = NativeButton("Cancel", role: .cancel, pressed: dismiss)

    stack.append(
      NativeLabel("Remote size in CSS pixels", font: .preferredFont(forTextStyle: .headline)))
    stack.append(Self.labeledRow("Width", control: widthField))
    stack.append(Self.labeledRow("Height", control: heightField))
    stack.append(
      NativeLabel(
        "200 to 3840 pixels on each side.", font: .preferredFont(forTextStyle: .caption1),
        secondary: true))
    let sharpRow = NativeStack(.horizontal, spacing: 8, alignment: .center)
    sharpRow.append(NativeLabel("Sharp Text (2× pixels)"), share: 1)
    sharpRow.append(sharp)
    stack.append(sharpRow)
    stack.appendSpace()
    let actions = NativeStack(.horizontal, spacing: 8, alignment: .center)
    actions.appendSpace()
    actions.append(cancel)
    actions.append(apply)
    stack.append(actions)
    addSubview(stack)
    validate()
    #if os(macOS)
      attachmentDidChange = { [weak self] attached in
        if attached { self?.widthField.focus() }
      }
    #endif
  }

  private static func labeledRow(_ title: String, control: NativeView) -> NativeStack {
    let row = NativeStack(.horizontal, spacing: 8, alignment: .center)
    row.append(NativeLabel(title), fixed: 80)
    row.append(control, share: 1)
    return row
  }

  private var size: RemoteViewportSize? {
    RemoteSizeForm.parse(width: widthField.value, height: heightField.value, sharp: sharp.isOn)
  }

  private func validate() { apply.isEnabled = size != nil }

  private func submit() {
    guard let size else { return }
    save(size)
    dismiss()
  }

  override func arrange(in rect: CGRect) { stack.place(in: rect) }
}

#if os(macOS)
  final class RemoteViewportMenu: NativeLayoutView {
    private let store: RemoteBrowserStore
    private let button = NativeMenuButton()
    private let observation = NativeObservation()
    private struct Options: Equatable {
      let mode: RemoteViewportMode
      let canControl: Bool
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      button.identify("remote-browser.viewport")
      button.items = { [weak self] in self?.buildItems() ?? [] }
      addSubview(button)
      observation.bind {
        Options(mode: store.viewportMode, canControl: store.canSendInput)
      } update: { [weak self] options in
        self?.button.show(
          "Viewport: \(options.mode.title)", symbol: options.mode.icon, iconOnly: true,
          help: "Remote viewport size")
      }
    }

    override func arrange(in rect: CGRect) { button.place(in: rect) }

    private func buildItems() -> [NativeMenuItem] {
      let current = store.viewportMode
      func choice(
        _ mode: RemoteViewportMode, id: String, showIcon: Bool = true
      ) -> NativeMenuItem {
        NativeMenuItem(
          title: mode.title, symbol: showIcon ? mode.icon : nil,
          identifier: "remote-browser.viewport.\(id)", isSelected: current == mode
        ) { [store] in
          store.viewportMode = mode
        }
      }
      var presets = RemoteViewportMode.presets.map {
        choice(.fixed($0), id: "preset.\($0.width)x\($0.height)", showIcon: false)
      }
      presets.append(
        NativeMenuItem(
          title: "Custom Size…", symbol: "pencil", identifier: "remote-browser.viewport.custom",
          separatorBefore: true
        ) { [weak self] in
          self?.editSize()
        })
      var items = [
        choice(.keep, id: "keep"),
        choice(.fitWindow, id: "fit"),
        NativeMenuItem(
          title: current.fixedTitle, symbol: "ruler", identifier: "remote-browser.viewport.fixed",
          children: presets),
      ]
      if !store.canSendInput {
        items.append(
          NativeMenuItem(
            title: "Applies while you are in control", isEnabled: false, separatorBefore: true))
      }
      return items
    }

    private func editSize() {
      NativeViewContext(view: self).presentSheet(
        "Custom Size", size: CGSize(width: 340, height: 254), showsDone: false
      ) { [store] env in
        RemoteCustomSizeSheet(initial: store.customSizeInitial, dismiss: env.dismiss) {
          store.viewportMode = .fixed($0)
        }
      }
    }
  }
#endif
