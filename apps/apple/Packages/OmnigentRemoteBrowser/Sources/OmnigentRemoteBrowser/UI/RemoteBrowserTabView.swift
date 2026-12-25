import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  private func remoteValue<T>(mac: @autoclosure () -> T, touch: @autoclosure () -> T) -> T { mac() }
#else
  public import UIKit
  private func remoteValue<T>(mac: @autoclosure () -> T, touch: @autoclosure () -> T) -> T { touch() }
#endif
/// The toolbar and the remote video surface. One controller belongs to one store.
public final class RemoteBrowserTabController: NativeViewController {
  /// The connection shown by this tab.
  public let store: RemoteBrowserStore
  private let page: RemoteBrowserPage
  /// An attached tab may be retained in a hidden split or background tab.
  public var isTabVisible: Bool { get { page.isTabVisible } set { page.isTabVisible = newValue } }
  /// Creates a tab with optional reopen, session list, and tab overview controls.
  public init(store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)? = nil,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: RemotePlatformView? = nil) {
    self.store = store
    page = RemoteBrowserPage(
      store: store, reopen: reopen, showSessions: showSessions, tabsButton: tabsButton)
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  public override func loadView() {
    view = page
    page.attach(presenter: self)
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
  let chrome: RemotePageChrome
  init(store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)? = nil,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: RemotePlatformView? = nil) {
    self.store = store
    (surface, status) = (RemoteBrowserView(store: store), RemoteBrowserStatusOverlay(store: store, reopen: reopen))
    chrome = RemotePageChrome(store: store, showSessions: showSessions, tabsButton: tabsButton)
    super.init(frame: .zero)
    addSubview(surface)
    addSubview(status)
    attachmentDidChange = { [weak self] _ in self?.updateVisibility() }
    chrome.install(in: self)
  }
  func attach(presenter: NativeViewController) { chrome.attach(presenter: presenter) }
  private func updateVisibility() {
    let next = isAttachedToWindow && isTabVisible
    guard visible != next else { return }
    visible = next
    store.setVisible(next)
  }
  override func arrange(in rect: CGRect) { chrome.layout(in: self) }
}
final class RemoteBrowserStatusOverlay: NativeLayoutView {
  private enum State: Equatable {
    case live
    case connecting
    case reconnecting(Bool)
    case stopped(title: String, detail: String, button: String?, id: String)
  }
  private let store: RemoteBrowserStore
  private let reopen: (@MainActor (String) -> Void)?
  private let observation = NativeObservation()
  private var statusView: NativeView?
  private var state = State.live
  private var reconnecting: Bool { if case .reconnecting = state { true } else { false } }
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
    button.disableKeyEquivalent()
    if remoteValue(mac: true, touch: false) { configureAccessibility(role: .group, isElement: true) }
    onAppearanceChange { [weak self] in self?.applyBackground() }
    for child in [title, messageView, symbol, button] as [NativeView] { addSubview(child) }
    let canReopen = reopen != nil
    observation.bind { Self.presentation(store, canReopen: canReopen) } update: { [weak self] in
      self?.show($0)
    }
  }
  private static func presentation(_ store: RemoteBrowserStore, canReopen: Bool) -> State {
    switch store.snapshot.connection {
    case .idle, .connecting: .connecting
    case .reconnecting: .reconnecting(store.wasAttached)
    case .attached where store.isChrome && store.snapshot.viewport == nil: .connecting
    case .attached, .stopped: .live
    case .closed where store.isChrome:
      .stopped(title: "Chrome disconnected", detail: "Reconnect to see this session’s tabs.",
        button: "Reconnect", id: "unavailable")
    case .closed:
      .stopped(title: "This remote tab ended", detail: store.lastURL.isEmpty
          ? "The page is no longer open on the agent's machine." : store.lastURL,
        button: canReopen ? "Reopen" : nil, id: "ended")
    case .failed(.reconnectBudgetExhausted, _, false):
      .stopped(title: "Can’t reconnect to this browser",
        detail: "Check the connection to the session’s host and try again.",
        button: "Retry", id: "unavailable")
    case .failed(.serverError(let reason), _, false) where store.isChrome:
      .stopped(title: "Chrome Unavailable", detail: reason, button: "Retry", id: "unavailable")
    case .failed(_, let message, let signIn):
      .stopped(title: "Remote Browser Unavailable",
        detail: signIn ? "\(message) Sign in again to continue." : message,
        button: store.isChrome && !signIn ? "Retry" : nil, id: "unavailable")
    }
  }
  private func applyBackground() {
    setSurface(background: reconnecting ? .clear : .windowBackground)
  }
  private func show(_ next: State) {
    state = next
    isHidden = next == .live
    hitTestBehavior = reconnecting ? .passThroughBackground : .normal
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
      button.isHidden = command == nil
      (title.value, detail.text) = (heading, message)
      messageView.move(to: 0)
      button.setTitle(command ?? "")
      button.configureAccessibility(
        id: command.map { "remote-browser.\($0.lowercased())" }, isElement: command != nil)
      symbol.show(
        symbol: key == "ended" ? "globe.badge.chevron.backward" : "exclamationmark.triangle",
        pointSize: 36)
    }
    if let statusView { addSubview(statusView) }
    for field in [title, messageView, symbol] as [NativeView] { field.isHidden = statusView != nil }
    if statusView != nil { button.isHidden = true }
    identify("remote-browser.\(id)")
    applyBackground()
    requestLayout()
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
  override func arrange(in rect: CGRect) {
    if let statusView {
      statusView.place(in: rect)
      return
    }
    let width = max(1, min(rect.width - 24, 450))
    let left = (rect.width - width) / 2
    let titleHeight = title.height(for: width)
    let bodyHeight = detail.height(for: width)
    let buttonHeight: CGFloat = remoteValue(
      mac: 32, touch: max(44, button.contentSizeThatFits().height))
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
    (self.title, self.key, self.items, self.enabled) = (title, key, items, enabled)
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
    return [Self(title: "Frame-rate target", key: "fps",
        items: rates.map { Item(title: "\($0) fps", change: .frameRate($0)) },
        settings: settings, enabled: enabled), Self(title: "Quality", key: "quality", items: [
          Item(title: "Low", change: .quality(.low)),
          Item(title: "Medium", change: .quality(.medium)),
          Item(title: "High", change: .quality(.high))], settings: settings, enabled: enabled),
      Self(title: "Codec", key: "codec", items: offered, settings: settings, enabled: enabled),
      Self(title: "H.264 scale", key: "scale",
        items: scales.map { Item(title: $0.formatted(.percent), change: .scale($0)) },
        settings: settings, enabled: enabled && settings.codec != .jpeg)]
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
final class RemoteStreamSettingsView: NativeLayoutView {
  private final class Content: NativeLayoutView {
    var layoutBlock: ((CGFloat, Bool) -> CGFloat)?
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? 340
      return CGSize(width: width, height: layoutBlock?(width, false) ?? 0)
    }
    override func arrange(in rect: CGRect) { _ = layoutBlock?(rect.width, true) }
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
    configurePlatformSurface()
    rate.font = .monospacedDigit(size: remoteValue(mac: 13, touch: 16))
    close.onPress = { [weak self] in self?.done?() }
    notice.identify("remote-browser.video.notice")
    for child in [title, close, rateTitle, rate, message, hint, notice] as [NativeView] {
      content.addSubview(child)
    }
    content.layoutBlock = { [weak self] width, place in
      self?.layoutContent(width: width, place: place) ?? 0
    }
    addSubview(scroll)
    attachmentDidChange = { [weak self] visible in
      guard let self, visible != inspecting else { return }
      inspecting = visible
      store.inspectStream(visible)
    }
    observation.bind { Self.presentation(for: store) } update: { [weak self] in self?.show($0) }
  }
  override func arrange(in rect: CGRect) { scroll.place(in: rect) }
  private static func presentation(for store: RemoteBrowserStore) -> State {
    let choices = RemoteStreamOptions.choices(for: store)
    let message = choices.isEmpty
      ? "Waiting for the host’s video settings…" : store.pendingStreamChange != nil
        ? "Waiting for the host to confirm…"
        : store.canSendInput ? "" : "Only the person controlling this tab can change its video settings."
    let rate = store.snapshot.stats.flatMap { $0.fps.isFinite ? $0.fps : nil }
      .map { "\($0.formatted(.number.precision(.fractionLength(1)))) fps" } ?? "Measuring…"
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
          let pair = (NativeLabel(choice.title), NativeChoicePicker())
          content.addSubview(pair.0)
          content.addSubview(pair.1)
          rows.append(pair)
        }
        let picker = rows[index].1
        picker.identify("remote-browser.video.\(choice.key)", label: choice.title)
        picker.isEnabled = choice.enabled
        picker.items = choice.items.enumerated().map { itemIndex, item in
          NativeMenuItem(title: item.title, identifier: "\(itemIndex)", isEnabled: item.available,
            isSelected: itemIndex == choice.selected) { [weak self, weak picker] in
            self?.store.changeStream(item.change)
            picker?.selectedID = "\(choice.selected)"
          }
        }
        picker.selectedID = "\(choice.selected)"
      }
    }
    for view in [rateTitle, rate, hint] as [NativeView] { view.isHidden = choices.isEmpty }
    (message.isHidden, notice.isHidden) = (state.message.isEmpty, state.notice == nil)
    message.font = .preferredFont(forTextStyle: choices.isEmpty ? .body : .caption1)
    (rate.value, message.value, notice.value) = (state.rate, state.message, state.notice ?? "")
    content.invalidateMeasurement()
    requestLayout()
  }
  private func layoutContent(width totalWidth: CGFloat, place: Bool) -> CGFloat {
    let step: CGFloat = remoteValue(mac: 32, touch: max(46, ceil((title.font?.lineHeight ?? 17) + 16)))
    let (left, width): (CGFloat, CGFloat) = (16, max(1, totalWidth - 32))
    let half = floor(width / 2)
    var top: CGFloat = 12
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
    if case .fixed(let size) = self { "Set Remote Size (\(size.label))" } else { "Set Remote Size" }
  }
}
extension RemoteBrowserStore {
  var controlStatus: RemoteControlStatus {
    RemoteControlStatus(connection: snapshot.connection, control: snapshot.control)
  }
  func toggleControl() {
    let status = controlStatus
    if status.kind == .inControl { releaseControl() } else if status.canTakeOver { takeControl() }
  }
  var customSizeInitial: RemoteViewportSize {
    if case .fixed(let size) = viewportMode { return size }
    let viewport = snapshot.viewport
    return RemoteViewportSize(
      width: Int(viewport?.width ?? 1280), height: Int(viewport?.height ?? 800))
  }
  func presentCustomSize(from view: NativeView, height: CGFloat = 254) {
    NativeViewContext(view: view).presentSheet(
      "Custom Size", size: CGSize(width: 340, height: height), showsDone: false) { [self] env in
      RemoteCustomSizeSheet(initial: customSizeInitial, dismiss: env.dismiss) {
        self.viewportMode = .fixed($0)
      }
    }
  }
  func viewportMenuItems(includeMobile: Bool, editCustomSize: @escaping @MainActor () -> Void)
    -> [NativeMenuItem] {
    let current = viewportMode
    func choice(_ mode: RemoteViewportMode, id: String, showIcon: Bool = true) -> NativeMenuItem {
      NativeMenuItem(title: mode.title, symbol: showIcon ? mode.icon : nil,
        identifier: "remote-browser.viewport.\(id)", isSelected: current == mode
      ) { [self] in self.viewportMode = mode }
    }
    var presets = RemoteViewportMode.presets.map {
      choice(.fixed($0), id: "preset.\($0.width)x\($0.height)", showIcon: false)
    }
    presets.append(NativeMenuItem(
        title: "Custom Size…", symbol: "pencil", identifier: "remote-browser.viewport.custom",
        separatorBefore: true, perform: editCustomSize))
    var items = [choice(.keep, id: "keep"), choice(.fitWindow, id: "fit"), NativeMenuItem(
        title: current.fixedTitle, symbol: "ruler", identifier: "remote-browser.viewport.fixed",
        children: presets)]
    if includeMobile {
      items.append(choice(.mobile(site: current.requestsMobileSite), id: "mobile"))
    }
    if !canSendInput {
      items.append(NativeMenuItem(
          title: "Applies while you are in control", identifier: "remote-browser.viewport.note",
          isEnabled: false, separatorBefore: true))
    }
    return items
  }
}
enum RemoteSizeForm {
  static func parse(width: String, height: String, sharp: Bool) -> RemoteViewportSize? {
    func edge(_ text: String) -> Int? {
      let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let value = Int(raw) { return value }
      guard let value = try? Int(raw, format: .number, lenient: false) else { return nil }
      return value.formatted() == raw ? value : nil
    }
    guard let width = edge(width), let height = edge(height),
      (200...3840).contains(width), (200...3840).contains(height) else { return nil }
    return RemoteViewportSize(width: width, height: height, dpr: sharp ? 2 : 1)
  }
}
final class RemoteCustomSizeSheet: NativeLayoutView {
  let widthField = NativeTextField(
    "Width", id: "remote-browser.viewport.custom.width", label: "Width")
  private let heightField = NativeTextField(
    "Height", id: "remote-browser.viewport.custom.height", label: "Height")
  private let sharp: NativeToggle
  private let apply = NativeButton("Apply", role: .primary, id: "remote-browser.viewport.custom.apply")
  private let stack = NativeStack(.vertical, spacing: 12, insets: .init(20))
  private let save: (RemoteViewportSize) -> Void
  private let dismiss: () -> Void
  init(initial: RemoteViewportSize, dismiss: @escaping @MainActor () -> Void,
    apply save: @escaping @MainActor (RemoteViewportSize) -> Void) {
    (self.save, self.dismiss) = (save, dismiss)
    sharp = NativeToggle(isOn: initial.dpr > 1, label: "Sharp Text (2× pixels)",
      id: "remote-browser.viewport.custom.sharp")
    super.init(frame: CGRect(x: 0, y: 0, width: 340, height: 254))
    (widthField.value, heightField.value) = (initial.width.formatted(), initial.height.formatted())
    for field in [widthField, heightField] {
      field.configureNumericInput()
      field.changed = { [weak self] _ in self?.validate() }
      field.submitted = { [weak self] in self?.submit() }
      field.escaped = dismiss
    }
    sharp.onChange = { [weak self] _ in self?.validate() }
    apply.onPress = { [weak self] in self?.submit() }
    func row(_ title: String, _ control: NativeView, fixed: CGFloat? = nil) -> NativeStack {
      let line = NativeStack(.horizontal, spacing: 8, alignment: .center)
      line.append(NativeLabel(title), share: fixed == nil ? 1 : 0, fixed: fixed)
      line.append(control, share: fixed == nil ? 0 : 1)
      return line
    }
    stack.append(NativeLabel("Remote size in CSS pixels", font: .preferredFont(forTextStyle: .headline)))
    stack.append(row("Width", widthField, fixed: 80))
    stack.append(row("Height", heightField, fixed: 80))
    stack.append(NativeLabel(
        "200 to 3840 pixels on each side.", font: .preferredFont(forTextStyle: .caption1),
        secondary: true))
    stack.append(row("Sharp Text (2× pixels)", sharp))
    stack.appendSpace()
    let actions = NativeStack(.horizontal, spacing: 8, alignment: .center)
    actions.appendSpace()
    actions.append(NativeButton("Cancel", role: .cancel, pressed: dismiss))
    actions.append(apply)
    stack.append(actions)
    addSubview(stack)
    validate()
    if remoteValue(mac: true, touch: false) {
      attachmentDidChange = { [weak self] in if $0 { self?.widthField.focus() } }
    }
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
  extension NativeTextField { fileprivate func configureNumericInput() {} }
  extension RemoteStreamSettingsView { fileprivate func configurePlatformSurface() {} }
  final class RemotePageChrome {
    private let store: RemoteBrowserStore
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
    init(store: RemoteBrowserStore, showSessions: (@MainActor () -> Void)?,
      tabsButton: RemotePlatformView?) {
      (self.store, toolbar, controls) = (
        store, RemoteBrowserToolbar(store: store), RemoteBrowserControlStrip(store: store))
    }
    func attach(presenter: NativeViewController) {}
    func install(in page: RemoteBrowserPage) {
      page.configureAccessibility(id: "remote-browser.tab", role: .group, isElement: true)
      (progress.style, progress.isIndeterminate, progress.maxValue) = (.bar, false, 1)
      progress.identify("remote-browser.progress")
      notice.identify("remote-browser.notice")
      notice.align(.center)
      (notice.isBezeled, notice.bezelStyle, notice.drawsBackground) = (true, .roundedBezel, true)
      for child in [toolbar, progress, separator, controls, notice] as [NativeView] {
        page.addSubview(child)
      }
      observation.bind { [store] in
        let nav = store.navigation
        return State(
          progress: nav.loading ? min(1, max(0.05, nav.progress.isFinite ? nav.progress : 0)) : nil,
          notice: store.notice,
          hasControls: !store.isChrome && store.controlStatus.kind != .unavailable)
      } update: { [weak self, weak page] state in
        guard let self else { return }
        (progress.isHidden, progress.doubleValue) = (state.progress == nil, state.progress ?? 0)
        (controls.isHidden, notice.isHidden, notice.value) = (
          !state.hasControls, state.notice == nil, state.notice ?? "")
        page?.requestLayout()
      }
    }
    func layout(in page: RemoteBrowserPage) {
      let rect = page.bounds
      let width = rect.width
      toolbar.place(x: 0, y: 0, width: width, height: 40)
      progress.place(x: 0, y: 40, width: width, height: 2)
      separator.place(x: 0, y: 42, width: width, height: 1)
      controls.place(x: 0, y: 43, width: width, height: controls.isHidden ? 0 : 32)
      let top = controls.frame.maxY
      let area = CGRect(x: 0, y: top, width: width, height: max(0, rect.height - top))
      page.surface.place(in: area)
      page.status.place(in: area)
      guard !notice.isHidden else { return }
      let available = max(1, width - 24)
      let size = notice.contentSizeThatFits(width: available, height: area.height)
      let messageWidth = min(available, ceil(size.width) + 24)
      let height = min(ceil(size.height) + 12, area.height)
      notice.place(x: (width - messageWidth) / 2, y: max(top, rect.height - height - 12),
        width: messageWidth, height: height)
    }
  }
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
      button.items = { [weak self] in
        guard let self else { return [] }
        return store.viewportMenuItems(includeMobile: false) { [weak self] in
          guard let self else { return }
          self.store.presentCustomSize(from: self)
        }
      }
      addSubview(button)
      observation.bind { Options(mode: store.viewportMode, canControl: store.canSendInput) }
        update: { [weak self] options in
          self?.button.show(
            "Viewport: \(options.mode.title)", symbol: options.mode.icon, iconOnly: true,
            help: "Remote viewport size")
        }
    }
    override func arrange(in rect: CGRect) { button.place(in: rect) }
  }
  final class RemoteBrowserToolbar: NativeLayoutView {
    private let store: RemoteBrowserStore
    private let back = NativeButton(
      "Back", symbol: "chevron.backward", id: "remote-browser.back", iconOnly: true)
    private let forward = NativeButton(
      "Forward", symbol: "chevron.forward", id: "remote-browser.forward", iconOnly: true)
    private let load = NativeButton(
      "Reload", symbol: "arrow.clockwise", id: "remote-browser.reload", iconOnly: true)
    private let address: RemoteAddressField
    private let viewport: RemoteViewportMenu
    private let video: NativeButton
    private let profile = NativeLabel(
      font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
    private let server = NativeIcon(symbol: "server.rack")
    private let observation = NativeObservation()
    private let popover = NativePopover()
    private struct State: Equatable {
      let back: Bool
      let forward: Bool
      let loading: Bool
      let ended: Bool
      let profile: String
    }
    init(store: RemoteBrowserStore) {
      self.store = store
      video = store.isChrome ? NativeButton(
          "Chrome Tabs", symbol: "square.on.square", id: "remote-browser.chromeTabs", iconOnly: true)
        : NativeButton("Video Settings", symbol: "slider.horizontal.3", id: "remote-browser.video",
          iconOnly: true)
      address = RemoteAddressField(store: store)
      viewport = RemoteViewportMenu(store: store)
      super.init(frame: .zero)
      viewport.isHidden = store.isChrome
      back.onPress = { [store] in store.navigate(.back) }
      forward.onPress = { [store] in store.navigate(.forward) }
      load.onPress = { [store] in store.navigate(store.loadAction) }
      video.onPress = { [weak self] in self?.handleVideoPress() }
      profile.identify("remote-browser.profile")
      for child in [back, forward, load, address, viewport, video, server, profile] as [NativeView] {
        addSubview(child)
      }
      attachmentDidChange = { [weak self] in if !$0 { self?.popover.close(animated: false) } }
      observation.bind {
        let nav = store.navigation
        return State(
          back: nav.canGoBack, forward: nav.canGoForward, loading: store.loadAction == .stop,
          ended: store.navigationDisabled, profile: store.isChrome ? "Chrome" : store.profile)
      } update: { [weak self] in self?.show($0) }
    }
    private func show(_ state: State) {
      (back.isEnabled, forward.isEnabled, load.isEnabled) = (
        state.back && !state.ended, state.forward && !state.ended, !state.ended)
      let title = state.loading ? "Stop" : "Reload"
      load.setTitle(title)
      load.setHelp(title)
      load.setSymbol(state.loading ? "xmark" : "arrow.clockwise")
      load.identify(state.loading ? "remote-browser.stop" : "remote-browser.reload")
      profile.value = state.profile
      profile.setToolTip(
        store.isChrome ? "Chrome on the session’s host" : "Remote browser profile: \(state.profile)")
      video.isEnabled = !store.isChrome || !state.ended
      requestLayout()
    }
    private func handleVideoPress() {
      if store.isChrome {
        guard let chrome = store.snapshot.chrome else { return }
        let items = ChromePageCommand.menu(chrome).map { command in
          NativeMenuItem(title: command.title, symbol: command.symbol, isSelected: command.selected,
            separatorBefore: command.action == .new) { [store] in store.chromeTab(command.action) }
        }
        NativeMenu.makeNSMenu(items).popUp(
          positioning: nil, at: NSPoint(x: 0, y: video.bounds.maxY), in: video)
      } else if popover.isPresented {
        popover.close()
      } else {
        let settings = RemoteStreamSettingsView(store: store)
        settings.done = { [weak self] in self?.popover.close() }
        popover.present(settings, size: CGSize(width: 340, height: 354), from: video)
      }
    }
    override func arrange(in rect: CGRect) {
      let slot = min(32, max(1, rect.width / 8))
      let available = max(0, rect.width - slot * (store.isChrome ? 4 : 5) - 16)
      let name = min(156, max(0, available - 216), profile.lineWidth + 24)
      let rtl = isLayoutRightToLeft
      var offset: CGFloat = 8
      func place(_ view: NativeView, _ width: CGFloat, _ height: CGFloat, gap: CGFloat = 0) {
        view.place(
          x: rtl ? rect.width - offset - width : offset, y: floor((rect.height - height) / 2),
          width: width, height: height)
        offset += width + gap
      }
      for button in [back, forward, load] { place(button, slot, 28) }
      place(address, max(0, available - name), 30)
      if !store.isChrome { place(viewport, slot, 28) }
      place(video, slot, 28)
      (profile.isHidden, server.isHidden) = (name < 32, name < 32)
      if !profile.isHidden {
        place(server, 16, 16, gap: 4)
        place(profile, name - 20, 16)
      }
    }
  }
  final class RemoteAddressField: NativeLayoutView, NSTextFieldDelegate {
    private let store: RemoteBrowserStore
    private let input = NSTextField()
    private let icon = NativeIcon()
    private let observation = NativeObservation()
    private struct State: Equatable {
      let url: String
      let ended: Bool
    }
    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      input.delegate = self
      (input.isBordered, input.drawsBackground, input.focusRingType, input.lineBreakMode) = (
        false, false, .none, .byTruncatingMiddle)
      input.placeholderString = "Search or enter address"
      input.identify("remote-browser.address", label: "Search or enter address")
      addSubview(icon)
      addSubview(input)
      onAppearanceChange { [weak self] in self?.updateBorder() }
      observation.bind { State(url: store.navigation.url, ended: store.navigationDisabled) }
        update: { [weak self] state in
          guard let self else { return }
          let secure = state.url.hasPrefix("https:")
          icon.show(symbol: secure ? "lock.fill" : "globe")
          icon.configureAccessibility(label: secure ? "Secure" : "Page")
          input.isEnabled = !state.ended
          revert()
        }
    }
    private func revert() {
      let url = store.navigation.url
      input.stringValue = url == "about:blank" ? "" : url
    }
    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      icon.place(x: rtl ? rect.width - 26 : 10, y: rect.midY - 8, width: 16, height: 16)
      let height = ceil(input.intrinsicContentSize.height)
      input.place(
        x: rtl ? 10 : 32, y: floor(rect.midY - height / 2), width: max(0, rect.width - 42),
        height: height)
      updateBorder()
    }
    private func updateBorder() {
      let focused = input.currentEditor() != nil
      setSurface(background: NSColor.primaryLabel.withAlphaComponent(focused ? 0.11 : 0.07),
        border: NSColor.controlAccent.withAlphaComponent(0.6), borderWidth: focused ? 1.5 : 0,
        cornerRadius: bounds.height / 2, continuous: false)
    }
    func controlTextDidBeginEditing(_ notification: Notification) {
      if let editor = input.currentEditor() as? NSTextView {
        (editor.isAutomaticTextReplacementEnabled, editor.isAutomaticSpellingCorrectionEnabled) = (
          false, false)
      }
      updateBorder()
    }
    func controlTextDidEndEditing(_ notification: Notification) {
      revert()
      updateBorder()
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      if selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() {
        guard store.submitAddress(input.stringValue) else { return true }
      } else if selector != #selector(NSResponder.cancelOperation(_:)) { return false }
      unsafe window?.makeFirstResponder(nil)
      revert()
      return true
    }
  }
  final class RemoteBrowserControlStrip: NativeLayoutView {
    private let store: RemoteBrowserStore
    private let icon = NativeIcon()
    private let caption = NativeLabel(
      font: .preferredFont(forTextStyle: .callout), secondary: true, lines: 1)
    private let button = NativeButton("")
    private let rule = NativeRule()
    private let observation = NativeObservation()
    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      configureAccessibility(id: "remote-browser.control", role: .group, isElement: true)
      button.controlSize = .small
      button.onPress = { [store] in store.toggleControl() }
      for child in [icon, caption, button, rule] as [NativeView] { addSubview(child) }
      onAppearanceChange { [weak self] in self?.setSurface(background: .windowBackground) }
      setSurface(background: .windowBackground)
      observation.bind { store.controlStatus } update: { [weak self] state in
        guard let self else { return }
        isHidden = state.kind == .unavailable
        let owner = state.kind == .inControl
        icon.show(symbol: owner ? "hand.point.up.left" : "eye")
        caption.value = state.message
        caption.setToolTip(state.message)
        button.setTitle(owner ? "Hand Back to Agent" : "Take Over")
        button.isHidden = !owner && !state.canTakeOver
        button.identify(owner ? "remote-browser.handBack" : "remote-browser.takeOver")
        requestLayout()
      }
    }
    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let width = button.isHidden ? 0 : ceil(button.contentSizeThatFits().width)
      icon.place(x: rtl ? rect.width - 28 : 12, y: rect.midY - 8, width: 16, height: 16)
      caption.place(
        x: rtl ? width + 20 : 36, y: rect.midY - 9, width: max(0, rect.width - width - 56),
        height: 18)
      button.place(
        x: rtl ? 12 : rect.width - width - 12, y: rect.midY - 12, width: width, height: 24)
      rule.place(x: 0, y: rect.height - 1, width: rect.width, height: 1)
    }
  }
#else
  typealias RemotePageChrome = RemoteBrowserTouchLayout
  extension NativeTextField { fileprivate func configureNumericInput() { textField.keyboardType = .numberPad } }
  extension RemoteStreamSettingsView {
    fileprivate func configurePlatformSurface() { setSurface(background: .systemBackground) }
  }
#endif
