public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension TerminalThemeMode {
  @MainActor static func current(in view: NativeView) -> TerminalColorScheme {
    Self(stored: UserDefaults.standard.string(forKey: key))
      .resolved(app: NativeViewContext(view: view).isDark ? .dark : .light)
  }
}

/// Opens a validated terminal link using the surrounding app's route.
public struct TerminalLinkOpener {
  let open: @MainActor (URL) async -> Bool
  /// Installs the route used for this terminal.
  public init(_ open: @escaping @MainActor (URL) async -> Bool) { self.open = open }
}

final class TerminalLinkHandler {
  var open: (@MainActor (URL) async -> Bool)?
  func bind(to controller: TerminalSurfaceController, opener: TerminalLinkOpener?) {
    (open, controller.linkHandler) = (opener?.open, self)
  }
  func unbind(from controller: TerminalSurfaceController?) {
    if controller?.linkHandler === self { controller?.linkHandler = nil }
    open = nil
  }
}

extension PendingClipboardWrite {
  var confirmationText: String { String(localized: "The terminal copied \(text.count) characters.") }
}

extension TerminalSearch {
  var matchText: String? {
    guard let total else { return nil }
    guard total > 0 else { return "No matches" }
    return selected.map { "\(min($0, total - 1) + 1) of \(total)" } ?? "\(total) matches"
  }
}

struct TerminalStatusCard: Equatable {
  let title, detail, symbol: String
  let canRetry: Bool
  init?(_ state: TerminalConnectionState) {
    switch state {
    case .closed(let reason):
      (title, detail) = Self.closedCopy(reason)
      (symbol, canRetry) = ("terminal", true)
    case .failed(let failure) where Self.shellIsGone(failure.message):
      (title, detail, symbol, canRetry) = (
        "This terminal isn't running",
        "Its shell may have ended when the host restarted. Reattach if it comes back, or "
          + "close this tab and open a new terminal.", "terminal", true
      )
    case .failed(let failure):
      (title, detail, symbol, canRetry) = (
        failure.requiresSignIn ? "Sign in again" : "Terminal connection failed", failure.message,
        "exclamationmark.triangle", !failure.requiresSignIn
      )
    default: return nil
    }
  }
  static func shellIsGone(_ message: String) -> Bool {
    message.contains("runner attach factory failed")
  }
  private static func closedCopy(_ reason: TerminalCloseReason) -> (String, String) {
    switch reason {
    case .terminalEnded(let text):
      ("Terminal ended", text.isEmpty ? "The terminal's program exited." : text)
    case .detached(let text):
      (
        "Terminal detached",
        text.isEmpty ? "The terminal is still running. Reattach to continue." : text
      )
    case .serverClosed(let code, let text):
      (
        "Connection closed",
        text.isEmpty ? "The server closed the terminal (code \(code))." : "\(text) (code \(code))"
      )
    case .stopped: ("Disconnected", "You detached from this terminal.")
    }
  }
}

@MainActor
final class TerminalControllerHolder {
  var result: Result<TerminalSurfaceController, GhosttyError>?
  func load(
    _ connection: any TerminalConnection,
    make: (any TerminalConnection) throws(GhosttyError) -> TerminalSurfaceController = {
      try TerminalSurfaceController(connection: $0)
    }
  ) {
    guard result == nil else { return }
    do { result = .success(try make(connection)) } catch { result = .failure(error) }
  }
}

/// A terminal surface with connection status, find, read-only state and clipboard consent.
public final class SessionTerminalView: NativeLayoutView {
  private let page = AttachedTerminalView(frame: .zero)
  private let holder = TerminalControllerHolder()
  private let observation = NativeObservation()
  private var defaultsObservation: NativeDefaultsObservation?
  private var connection: (any TerminalConnection)?
  private var current: TerminalSurfaceController?
  private var unavailable: TerminalUnavailableView?
  private var mounted = false
  private var appliedAppearance: TerminalAppearance?
  #if os(macOS)
    private var keyboard: PageFocusView?
    private var (shown, active) = (false, false)
  #endif
  /// Links follow this pane's owner even when a controller moves between windows.
  public var openTerminalURL: TerminalLinkOpener? { didSet { updatePage() } }
  /// Allows the pane owner to disable terminal actions while presenting modal UI.
  public var isEnabled = true { didSet { if oldValue != isEnabled { updatePage() } } }
  /// Mounts the existing controller when the view enters a window.
  public convenience init(controller: TerminalSurfaceController, opener: TerminalLinkOpener? = nil)
  {
    self.init(frame: .zero)
    (current, openTerminalURL) = (controller, opener)
  }
  /// Builds a controller for the connection once, when first shown.
  public convenience init(connection: any TerminalConnection, opener: TerminalLinkOpener? = nil) {
    self.init(frame: .zero)
    (self.connection, openTerminalURL) = (connection, opener)
  }
  private override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(page)
    attachmentDidChange = { [weak self] in self?.movedToWindow($0) }
    onAppearanceChange { [weak self] in self?.applyAppearance() }
  }
  /// Reuses this pane when the active session changes.
  public func show(_ controller: TerminalSurfaceController) {
    guard controller !== current else {
      updatePage()
      return
    }
    page.unmount()
    unavailable?.removeFromSuperview()
    (holder.result, connection, current, appliedAppearance, unavailable) = (
      nil, nil, controller, nil, nil
    )
    if mounted { attach() }
  }
  /// Whether this pane is visible and is the active pane.
  public func updateFocus(isShown: Bool, isActive: Bool) {
    #if os(macOS)
      (shown, active) = (isShown, isActive)
      if keyboard == nil {
        let view = PageFocusView(frame: .zero)
        addSubview(view)
        keyboard = view
      }
      keyboard?.update(target: current?.view, isShown: isShown, isActive: isActive)
    #endif
  }
  private func movedToWindow(_ visible: Bool) {
    guard mounted != visible else { return }
    mounted = visible
    if visible {
      defaultsObservation = NativeDefaultsObservation(.standard) { [weak self] in
        self?.applyAppearance()
      }
      attach()
    } else {
      (defaultsObservation, appliedAppearance) = (nil, nil)
      observation.cancel()
      #if os(macOS)
        keyboard?.update(target: nil, isShown: false, isActive: false)
      #endif
      page.unmount()
    }
  }
  private func attach() {
    if let connection, current == nil {
      holder.load(connection)
      switch holder.result {
      case .success(let controller): current = controller
      case .failure(let error) where unavailable == nil:
        let failure = TerminalUnavailableView(message: error.description)
        failure.frame = bounds
        addSubview(failure)
        unavailable = failure
      default: break
      }
    }
    guard let current else { return }
    page.frame = bounds
    observation.observe { [weak self] in self?.updatePage() }
    #if os(macOS)
      keyboard?.update(target: current.view, isShown: shown, isActive: active)
    #endif
    applyAppearance()
  }
  private func updatePage() {
    guard mounted, let current else { return }
    var context = NativeViewContext(view: self)
    context.isEnabled = isEnabled
    page.show(current, opener: openTerminalURL, context: context)
  }
  private func applyAppearance() {
    guard mounted, let current, current.view.parentView === page else { return }
    let scheme = TerminalThemeMode.current(in: self)
    var appearance = current.runtime.appearance
    appearance.colorScheme = scheme
    guard appearance != appliedAppearance else { return }
    do {
      try current.runtime.followColorScheme(scheme)
      appliedAppearance = appearance
      updatePage()
    } catch { current.report(error.description) }
  }
  /// Arranges the terminal surface and fallback error view.
  public override func arrange(in rect: CGRect) {
    page.place(in: rect)
    unavailable?.place(in: rect)
  }
}

final class TerminalUnavailableView: NativeLayoutView {
  private let stack: NativeStack
  init(message: String) {
    let title = NativeLabel("Terminal unavailable", font: .preferredFont(forTextStyle: .headline))
    let detail = NativeLabel(message, secondary: true)
    title.align(.center)
    detail.align(.center)
    stack = NativeStack(
      .vertical, spacing: 8, alignment: .center,
      views: [NativeIcon(symbol: "exclamationmark.triangle", pointSize: 28), title, detail])
    super.init(frame: .zero)
    addSubview(stack)
  }
  override func arrange(in rect: CGRect) {
    let size = stack.contentSizeThatFits(width: min(520, rect.width * 0.92))
    stack.place(
      x: floor(rect.minX + (rect.width - size.width) / 2),
      y: floor(rect.minY + (rect.height - size.height) / 2), width: size.width, height: size.height)
  }
}

#if os(macOS)
  extension TerminalSurfaceController {
    /// The typing target for a page that stays mounted while its terminal starts.
    public var keyboardTarget: NSView { view }
    /// The terminal receiving keystrokes in the key window, for the View menu.
    public static var focusedSurface: TerminalSurfaceController? {
      (NSApp.keyWindow?.firstResponder as? TerminalSurfaceNSView)?.controller
    }
  }

  final class TerminalFocusRequest {
    static let settleDelay = Duration.milliseconds(100)
    private static let activationKeys: Set<UInt16> = [0x24, 0x4C, 0x31]
    weak var window: NSWindow? { didSet { recordBaseline() } }
    private(set) var isPending = false
    private weak var baseline: AnyObject?
    private var needsBaseline = false
    func begin(after event: NSEvent?) {
      (isPending, needsBaseline) = (!Self.movesThroughList(event), !Self.movesThroughList(event))
      recordBaseline()
    }
    func cancel() { isPending = false }
    @discardableResult
    func complete(_ view: NSView) -> Bool {
      guard isPending, let window, unsafe view.window === window else { return false }
      isPending = false
      let current = window.firstResponder
      let movedAway = Self.owner(of: current) !== baseline && current is any NSTextInputClient
      guard window.attachedSheet == nil, current === view || !movedAway else { return false }
      return window.makeFirstResponder(view)
    }
    static func release(_ view: NSView) {
      if let window = unsafe view.window, window.firstResponder === view {
        window.makeFirstResponder(nil)
      }
    }
    static func movesThroughList(_ event: NSEvent?) -> Bool {
      guard let event, event.type == .keyDown else { return false }
      return event.modifierFlags.isDisjoint(with: [.command, .control])
        && !activationKeys.contains(event.keyCode)
    }
    static func owner(of responder: NSResponder?) -> AnyObject? {
      (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate : nil } ?? responder
    }
    private func recordBaseline() {
      guard needsBaseline, let window else { return }
      (baseline, needsBaseline) = (Self.owner(of: window.firstResponder), false)
    }
  }

  /// A kept tab owns one request, including while its surface is still starting.
  public final class PageFocusView: NSView {
    private let request = TerminalFocusRequest()
    private weak var target: NSView?
    private var (shown, wantsKeyboard) = (false, false)
    private var pending: Task<Void, Never>?
    private var keyObserver: (any NSObjectProtocol)?
    isolated deinit {
      pending?.cancel()
      if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    }
    /// Transparent to mouse events.
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// Tracks the hosting window for pending focus requests.
    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
      keyObserver = nil
      request.window = unsafe window
      if let win = unsafe window {
        keyObserver = NotificationCenter.default.addObserver(
          forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.restoreFocusIfIdle() } }
      }
      scheduleFocus()
    }
    /// Requests focus when this page becomes active and gives it up when hidden or unfocused.
    public func update(target: NSView?, isShown: Bool, isActive: Bool) {
      let wants = isShown && isActive
      let targetChanged = self.target !== target
      guard shown != isShown || wantsKeyboard != wants || targetChanged else { return }
      let leaving = (wantsKeyboard && !wants) || (wants && targetChanged) ? self.target : nil
      (self.target, shown) = (target, isShown)
      if wantsKeyboard != wants {
        wantsKeyboard = wants
        if wants { request.begin(after: NSApp.currentEvent) } else { request.cancel() }
      } else if wants && targetChanged && target != nil && !request.isPending {
        request.begin(after: NSApp.currentEvent)
      }
      scheduleFocus()
      if let leaving, unsafe leaving.window === request.window {
        TerminalFocusRequest.release(leaving)
      }
    }
    private func restoreFocusIfIdle() {
      guard wantsKeyboard, let target, let win = unsafe window, unsafe target.window === win,
        win.attachedSheet == nil
      else { return }
      let current = win.firstResponder
      if current == nil || current === win || current === win.contentView {
        win.makeFirstResponder(target)
      }
    }
    private func scheduleFocus() {
      pending?.cancel()
      pending = nil
      guard request.isPending, request.window != nil, let target else { return }
      pending = Task { [weak self, weak target] in
        guard (try? await Task.sleep(for: TerminalFocusRequest.settleDelay)) != nil,
          !Task.isCancelled, let self, let target
        else { return }
        request.complete(target)
      }
    }
  }
#endif
