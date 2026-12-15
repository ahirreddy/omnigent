#if os(macOS)
  public import AppKit

  extension TerminalSurfaceController {
    /// The typing target for a page that stays mounted while its terminal starts.
    public var keyboardTarget: NSView { view }

    /// The terminal receiving keystrokes in the key window, for the View menu.
    public static var focusedSurface: TerminalSurfaceController? {
      (NSApp.keyWindow?.firstResponder as? TerminalSurfaceNSView)?.controller
    }
  }

  /// Whether a terminal that came on screen still takes the keyboard once it is ready. It does
  /// unless a list key showed it, a sheet is up, or the user has since moved into another place
  /// that takes typing (a text field, a page, another terminal).
  final class TerminalFocusRequest {
    /// How long a request waits, so the click or key that showed the terminal finishes and the
    /// tab it hid gives the keyboard up first.
    static let settleDelay = Duration.milliseconds(100)

    /// The window the terminal's page is in, once it is.
    weak var window: NSWindow? {
      didSet { recordBaseline() }
    }
    /// Whether the terminal takes the keyboard when it is ready.
    private(set) var isPending = false
    /// What had the keyboard when the terminal came on screen.
    private weak var baseline: AnyObject?
    private var needsBaseline = false

    /// The terminal came on screen in the focused pane, after `event`.
    func begin(after event: NSEvent?) {
      isPending = !Self.movesThroughList(event)
      needsBaseline = isPending
      recordBaseline()
    }

    /// The terminal left the screen or the focused pane.
    func cancel() {
      isPending = false
    }

    /// Gives `view` the keyboard if the request still holds.
    /// - Returns: Whether `view` has the keyboard.
    @discardableResult
    func complete(_ view: NSView) -> Bool {
      guard isPending, let window, unsafe view.window === window else { return false }
      isPending = false
      let current = window.firstResponder
      let movedAway = Self.owner(of: current) !== baseline && current is any NSTextInputClient
      guard window.attachedSheet == nil, current === view || !movedAway else { return false }
      return window.makeFirstResponder(view)
    }

    /// A hidden terminal gives the keyboard up, so typing reaches what is shown.
    static func release(_ view: NSView) {
      guard let window = unsafe view.window, window.firstResponder === view else { return }
      window.makeFirstResponder(nil)
    }

    /// Return, keypad Enter and Space, which press the focused control.
    private static let activationKeys: Set<UInt16> = [0x24, 0x4C, 0x31]

    /// A plain key such as an arrow moving through the sidebar keeps that list's focus; a
    /// shortcut such as Control-Tab, or a key pressing a control that opens a terminal, does not.
    static func movesThroughList(_ event: NSEvent?) -> Bool {
      guard let event, event.type == .keyDown else { return false }
      return event.modifierFlags.isDisjoint(with: [.command, .control])
        && !activationKeys.contains(event.keyCode)
    }

    /// The text field a shared field editor is editing, else `responder` itself.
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
