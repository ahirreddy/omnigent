#if os(macOS)
  import AppKit

  /// Disclosure moves the same hidden-session activity between the project and its Show more row.
  @MainActor final class MacSidebarProjectActivity {
    private final class Entry {
      weak var cell: NSView?
      let activity = SidebarHiddenActivity()
    }
    private var entries: [String: Entry] = [:]

    func show(
      _ hidden: SidebarHiddenMarker?, projectID: String?, in cell: NSView,
      apply: @escaping (SidebarMarker?) -> Void
    ) {
      guard let projectID, let hidden, !hidden.sessions.isEmpty, hidden.live != nil else {
        end(projectID, in: cell)
        apply(hidden?.marker)
        return
      }
      let entry: Entry
      if let existing = entries[projectID] {
        entry = existing
      } else {
        entry = Entry()
        entries[projectID] = entry
      }
      if entry.cell !== cell {
        entry.activity.detach()
        entry.cell = cell
      }
      entry.activity.show(hidden, apply: apply)
    }

    func startIfNeeded(_ projectID: String?, in cell: NSView) {
      guard let projectID, let entry = entries[projectID], entry.cell === cell else { return }
      entry.activity.startIfNeeded()
    }

    func end(_ projectID: String?, in cell: NSView) {
      guard let projectID, let entry = entries[projectID], entry.cell === cell else { return }
      entry.activity.detach()
      entry.cell = nil
      // AppKit installs the other visible row during layout. Drop offscreen projects after that pass.
      MainRunLoop.performAfterDisplay { [weak self, weak entry] in
        MainActor.assumeIsolated {
          guard let self, let entry, entry.cell == nil, self.entries[projectID] === entry else {
            return
          }
          self.entries.removeValue(forKey: projectID)
        }
      }
    }
  }
#endif
