#if os(macOS)
  public import OmnigentPlatform
  import AppKit

  /// The editor that was active when a server window's content host was removed.
  public final class MacWorkspaceComposerFocus {
    fileprivate var saved: Selection?
    /// Starts with no pending editor for this window.
    public init() {}

    fileprivate final class Selection {
      weak var input: NSTextView?
      weak var window: NSWindow?
      weak var owner: AnyObject?
      let host: MacComposerHost
      let tab: String?
      let text: String
      let ranges: [NSValue]
      var awaitingOtherPanes = false

      init(
        _ input: NSTextView, window: NSWindow, owner: AnyObject, host: MacComposerHost, tab: String?
      ) {
        self.input = input
        self.window = window
        self.owner = owner
        self.host = host
        self.tab = tab
        text = input.string
        ranges = input.selectedRanges
      }
    }
  }

  private final class MacComposerHost {
    var disappeared = false
  }

  struct MacComposerFocusBinding {
    let focus: MacWorkspaceComposerFocus
    fileprivate let host: MacComposerHost
    let tab: String?
    var owner: AnyObject?

    func save(_ input: NSTextView) {
      guard let owner, let window = unsafe input.window, window.firstResponder === input,
        input.isEditable, !input.hasMarkedText()
      else { return }
      let saved = MacWorkspaceComposerFocus.Selection(
        input, window: window, owner: owner, host: host, tab: tab)
      focus.saved = saved
      // An ordinary editor removal inside the same host must not leave a restoration request.
      RunLoop.main.perform(inModes: [.common]) { [weak focus, weak saved] in
        MainActor.assumeIsolated {
          if let saved, !saved.host.disappeared, focus?.saved === saved { focus?.saved = nil }
        }
      }
    }

    private func finishOffering(_ saved: MacWorkspaceComposerFocus.Selection) {
      guard !saved.awaitingOtherPanes else { return }
      saved.awaitingOtherPanes = true
      // Sibling editors already mounting in this pass may still claim the selection.
      RunLoop.main.perform(inModes: [.common]) { [weak focus, weak saved] in
        MainActor.assumeIsolated {
          if let saved, focus?.saved === saved { focus?.saved = nil }
        }
      }
    }

    func restore(_ input: NSTextView, in window: NSWindow) -> Bool {
      guard let saved = focus.saved, saved.host !== host, saved.host.disappeared,
        saved.window === window, let owner
      else { return false }
      guard saved.tab == tab else {
        focus.saved = nil
        return false
      }
      guard saved.owner === owner else {
        finishOffering(saved)
        return false
      }
      focus.saved = nil
      let responder = window.firstResponder
      guard input.isEditable, !input.hasMarkedText(),
        window.attachedSheet == nil,
        responder == nil || responder === window || responder === window.contentView
          || responder === saved.input || responder === input,
        input.string.utf16.elementsEqual(saved.text.utf16),
        window.makeFirstResponder(input)
      else { return false }
      input.selectedRanges = saved.ranges
      input.scrollRangeToVisible(input.selectedRange())
      return true
    }
  }

  extension NativeViewContext {
    var workspaceComposerFocus: MacComposerFocusBinding? {
      get { self[WorkspaceComposerFocusOption.self] }
      set { self[WorkspaceComposerFocusOption.self] = newValue }
    }

    private enum WorkspaceComposerFocusOption: NativeContextKey {
      static let defaultValue: MacComposerFocusBinding? = nil
    }
    /// Identifies the live conversation whose native composer is displayed.
    public var workspaceComposerOwner: AnyObject? {
      get { self[WorkspaceComposerOwnerOption.self] }
      set { self[WorkspaceComposerOwnerOption.self] = newValue }
    }

    private enum WorkspaceComposerOwnerOption: NativeContextKey {
      static let defaultValue: AnyObject? = nil
    }
  }

  /// A single mounted workspace. Its editor may be replaced without replacing the window.
  @MainActor public final class MacWorkspaceComposerHost {
    private let focus: MacWorkspaceComposerFocus
    private let host = MacComposerHost()

    /// Uses the selection retained by the owning workspace.
    public init(_ focus: MacWorkspaceComposerFocus) { self.focus = focus }

    /// Marks editor removals during a whole-workspace replacement.
    public func attached(_ attached: Bool) { host.disappeared = !attached }

    /// Supplies this mount's identity to a pane, invalidating a previous tab's saved draft.
    public func update(_ context: inout NativeViewContext, selectedTab: String?) {
      if let saved = focus.saved, saved.tab != selectedTab { focus.saved = nil }
      context.workspaceComposerFocus = MacComposerFocusBinding(
        focus: focus, host: host, tab: selectedTab)
    }
  }
#endif
