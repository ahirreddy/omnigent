public import Observation
public import OmnigentPlatform
public import OmnigentUIComponents

extension NativeViewContext {
  /// Set by a window that owns tab restoration for its whole lifetime.
  public var windowRestoresTabs: Bool {
    get { self[WindowRestorationKey.self] }
    set { self[WindowRestorationKey.self] = newValue }
  }
  private enum WindowRestorationKey: NativeContextKey {
    static let defaultValue = false
  }
}

/// The host's selection survives a change of server or replacement of the content view.
@Observable public final class WindowPageSelection {
  /// The destination chosen by the sidebar, a command or a deep link.
  public var selection: SidebarDestination?

  func reconcile(with tabs: SessionTabGroups, previous: inout WindowPages?) {
    let current = WindowPages(selected: selection, shown: tabs.page)
    if let previous, previous != current {
      current.reconcile(from: previous, tabs: tabs) { selection = $0 }
    }
    previous = WindowPages(selected: selection, shown: tabs.page)
  }
}

/// Resolve both inputs together. Separate observers can trade stale destinations indefinitely.
struct WindowPages: Equatable {
  let selected: SidebarDestination?
  let shown: SidebarDestination?

  func reconcile(
    from previous: Self, tabs: SessionTabGroups, select: (SidebarDestination?) -> Void
  ) {
    guard selected != shown else { return }
    // Explicit navigation wins over a tab change in the same turn.
    if selected != previous.selected {
      tabs.show(selected)
    } else {
      select(shown)
    }
  }
}

/// Tracks tab restoration and live sessions for the lifetime of one window or scene.
public final class WindowTabRestoration {
  /// Shared by the native window and any hosted controls.
  public let navigation = WindowPageSelection()
  private weak var session: ServerSession?
  private var task: Task<Void, Never>?

  /// Creates a window's restoration owner.
  public init() {}

  deinit { task?.cancel() }

  /// Starts observing a session once, independently of connected content mounting or focus.
  public func start(session: ServerSession, context: TabWindowContext) {
    guard self.session !== session else { return }
    stop()
    self.session = session
    let navigation = navigation
    let binding = TabRestorationBinding(session: session, context: context) { saved in
      session.restoreTabPage(saved, current: navigation.selection) { navigation.selection = $0 }
    }
    task = Task { await binding.observe(navigation: navigation) }
  }

  /// Stops before the window releases its persisted page and browser registrations.
  public func stop() {
    task?.cancel()
    task = nil
    session = nil
  }
}
