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
    open = opener?.open
    controller.linkHandler = self
  }

  func unbind(from controller: TerminalSurfaceController?) {
    if controller?.linkHandler === self { controller?.linkHandler = nil }
    open = nil
  }
}

extension PendingClipboardWrite {
  var confirmationText: String {
    String(localized: "The terminal copied \(text.count) characters.")
  }
}

extension TerminalSearch {
  var matchText: String? {
    guard let total else { return nil }
    guard total > 0 else { return "No matches" }
    if let selected { return "\(min(selected, total - 1) + 1) of \(total)" }
    return "\(total) matches"
  }
}

struct TerminalStatusCard: Equatable {
  let title: String
  let detail: String
  let symbol: String
  let canRetry: Bool

  init?(_ state: TerminalConnectionState) {
    switch state {
    case .closed(let reason):
      title = Self.closedTitle(reason)
      detail = Self.closedDetail(reason)
      symbol = "terminal"
      canRetry = true
    case .failed(let failure) where Self.shellIsGone(failure.message):
      title = "This terminal isn't running"
      detail =
        "Its shell may have ended when the host restarted. Reattach if it comes back, or "
        + "close this tab and open a new terminal."
      symbol = "terminal"
      canRetry = true
    case .failed(let failure):
      title = failure.requiresSignIn ? "Sign in again" : "Terminal connection failed"
      detail = failure.message
      symbol = "exclamationmark.triangle"
      canRetry = !failure.requiresSignIn
    default: return nil
    }
  }

  static func shellIsGone(_ message: String) -> Bool {
    message.contains("runner attach factory failed")
  }

  private static func closedTitle(_ reason: TerminalCloseReason) -> String {
    switch reason {
    case .terminalEnded: "Terminal ended"
    case .detached: "Terminal detached"
    case .serverClosed: "Connection closed"
    case .stopped: "Disconnected"
    }
  }

  private static func closedDetail(_ reason: TerminalCloseReason) -> String {
    switch reason {
    case .terminalEnded(let reason):
      reason.isEmpty ? "The terminal's program exited." : reason
    case .detached(let reason):
      reason.isEmpty ? "The terminal is still running. Reattach to continue." : reason
    case .serverClosed(let code, let reason):
      reason.isEmpty ? "The server closed the terminal (code \(code))." : "\(reason) (code \(code))"
    case .stopped:
      "You detached from this terminal."
    }
  }
}

typealias TerminalControllerMaker =
  (any TerminalConnection) throws(GhosttyError) -> TerminalSurfaceController

@MainActor
final class TerminalControllerHolder {
  var result: Result<TerminalSurfaceController, GhosttyError>?

  func load(
    _ connection: any TerminalConnection,
    make: TerminalControllerMaker = { connection throws(GhosttyError) in
      try TerminalSurfaceController(connection: connection)
    }
  ) {
    guard result == nil else { return }
    do {
      result = .success(try make(connection))
    } catch {
      result = .failure(error)
    }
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
    private var shown = false
    private var active = false
  #endif

  /// Links follow this pane's owner even when a controller moves between windows.
  public var openTerminalURL: TerminalLinkOpener? {
    didSet { updatePage() }
  }

  /// Allows the pane owner to disable terminal actions while presenting modal UI.
  public var isEnabled = true {
    didSet {
      guard oldValue != isEnabled else { return }
      updatePage()
    }
  }

  /// Mounts the existing controller when the view enters a window.
  public convenience init(controller: TerminalSurfaceController, opener: TerminalLinkOpener? = nil)
  {
    self.init(frame: .zero)
    current = controller
    openTerminalURL = opener
  }

  /// Builds a controller for the connection once, when first shown.
  public convenience init(connection: any TerminalConnection, opener: TerminalLinkOpener? = nil) {
    self.init(frame: .zero)
    self.connection = connection
    openTerminalURL = opener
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
    holder.result = nil
    connection = nil
    current = controller
    appliedAppearance = nil
    unavailable?.removeFromSuperview()
    unavailable = nil
    if mounted { attach() }
  }

  /// Whether this pane is visible and is the active pane.
  public func updateFocus(isShown: Bool, isActive: Bool) {
    #if os(macOS)
      shown = isShown
      active = isActive
      if keyboard == nil {
        let focus = PageFocusView(frame: .zero)
        addSubview(focus)
        keyboard = focus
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
      defaultsObservation = nil
      observation.cancel()
      #if os(macOS)
        keyboard?.update(target: nil, isShown: false, isActive: false)
      #endif
      page.unmount()
      appliedAppearance = nil
    }
  }

  private func attach() {
    if let connection, current == nil {
      holder.load(connection)
      switch holder.result {
      case .success(let controller):
        current = controller
      case .failure(let error):
        if unavailable == nil {
          let failure = TerminalUnavailableView(message: error.description)
          failure.frame = bounds
          addSubview(failure)
          unavailable = failure
        }
      case nil: break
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
    } catch {
      current.report(error.description)
    }
  }

  public override func arrange(in rect: CGRect) {
    page.place(in: rect)
    unavailable?.place(in: rect)
  }
}

final class TerminalUnavailableView: NativeLayoutView {
  private let stack: NativeStack

  init(message: String) {
    let icon = NativeIcon(symbol: "exclamationmark.triangle", pointSize: 28)
    let title = NativeLabel("Terminal unavailable", font: .preferredFont(forTextStyle: .headline))
    title.align(.center)
    let detail = NativeLabel(message, secondary: true)
    detail.align(.center)
    stack = NativeStack(.vertical, spacing: 8, alignment: .center, views: [icon, title, detail])
    super.init(frame: .zero)
    addSubview(stack)
  }

  override func arrange(in rect: CGRect) {
    let maxWidth = min(520, rect.width * 0.92)
    let size = stack.contentSizeThatFits(width: maxWidth)
    stack.place(
      x: floor(rect.minX + (rect.width - size.width) / 2),
      y: floor(rect.minY + (rect.height - size.height) / 2),
      width: size.width, height: size.height)
  }
}

// MARK: - Keyboard focus (macOS)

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

    weak var window: NSWindow? {
      didSet { recordBaseline() }
    }
    private(set) var isPending = false
    private weak var baseline: AnyObject?
    private var needsBaseline = false

    func begin(after event: NSEvent?) {
      isPending = !Self.movesThroughList(event)
      needsBaseline = isPending
      recordBaseline()
    }

    func cancel() {
      isPending = false
    }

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
      guard let window = unsafe view.window, window.firstResponder === view else { return }
      window.makeFirstResponder(nil)
    }

    private static let activationKeys: Set<UInt16> = [0x24, 0x4C, 0x31]

    static func movesThroughList(_ event: NSEvent?) -> Bool {
      guard let event, event.type == .keyDown else { return false }
      return event.modifierFlags.isDisjoint(with: [.command, .control])
        && !activationKeys.contains(event.keyCode)
    }

    static func owner(of responder: NSResponder?) -> AnyObject? {
      if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate {
        return field
      }
      return responder
    }

    private func recordBaseline() {
      guard needsBaseline, let window else { return }
      baseline = Self.owner(of: window.firstResponder)
      needsBaseline = false
    }
  }

  /// A kept tab owns one request, including while its surface is still starting.
  public final class PageFocusView: NSView {
    private let request = TerminalFocusRequest()
    private weak var target: NSView?
    private var shown = false
    private var wantsKeyboard = false
    private var pending: Task<Void, Never>?

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      request.window = unsafe window
      scheduleFocus()
    }

    /// Requests focus when this page becomes active and gives it up when hidden.
    public func update(target: NSView?, isShown: Bool, isActive: Bool) {
      let wants = isShown && isActive
      guard shown != isShown || wantsKeyboard != wants || self.target !== target else { return }
      let leaving = shown && !isShown ? self.target : nil
      self.target = target
      shown = isShown
      if wantsKeyboard != wants {
        wantsKeyboard = wants
        if wants { request.begin(after: NSApp.currentEvent) } else { request.cancel() }
      }
      scheduleFocus()
      if let leaving, unsafe leaving.window === request.window {
        TerminalFocusRequest.release(leaving)
      }
    }

    private func scheduleFocus() {
      pending?.cancel()
      pending = nil
      guard request.isPending, request.window != nil, let target else { return }
      pending = Task { [weak self, weak target] in
        do {
          try await Task.sleep(for: TerminalFocusRequest.settleDelay)
        } catch {
          // Hiding or moving the page cancels its wait.
          return
        }
        guard !Task.isCancelled, let self, let target else { return }
        request.complete(target)
      }
    }
  }
#endif
