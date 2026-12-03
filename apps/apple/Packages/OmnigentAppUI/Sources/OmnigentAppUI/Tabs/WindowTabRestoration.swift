#if os(macOS)
  public import OmnigentUIComponents
  import Observation
  import OmnigentStores
  public import SwiftUI

  extension EnvironmentValues {
    @Entry var windowOwnsTabRestoration = false
  }

  extension View {
    /// Leaves saved-tab restoration to the AppKit workspace that owns this content.
    public func windowRestoresTabs() -> some View { environment(\.windowOwnsTabRestoration, true) }
  }

  /// Tracks tab restoration and live sessions for the lifetime of one attached Mac window.
  public final class WindowTabRestoration {
    private weak var session: ServerSession?
    private var task: Task<Void, Never>?

    /// Creates a window's restoration owner.
    public init() {}

    deinit { task?.cancel() }

    /// Starts observing a session once, independently of connected content mounting or focus.
    public func start(
      session: ServerSession, context: TabWindowContext,
      restored: @escaping @MainActor (SidebarDestination?) -> Void
    ) {
      guard self.session !== session else { return }
      stop()
      self.session = session
      let binding = TabRestorationBinding(session: session, context: context, restored: restored)
      task = Task { @MainActor in
        var bound: TabRestorationBinding.Scope?
        var live = session.openSessionIDs
        let changes = Observations {
          (binding.scope, session.connection.showsSessions, session.tabs.liveSessionIDs)
        }
        for await _ in changes {
          guard !Task.isCancelled else { return }
          binding.bind(&bound)
          let wanted = session.tabs.liveSessionIDs
          if live != wanted {
            live = wanted
            session.keepOpen(wanted)
          }
        }
      }
    }

    /// Stops before the window releases its persisted page and browser registrations.
    public func stop() {
      task?.cancel()
      task = nil
      session = nil
    }
  }
#endif
