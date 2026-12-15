#if os(macOS)
  import AppKit

  @testable import OmnigentUIComponents

  extension WorkspaceSlots {
    /// Every tab's content is a line a test can read.
    static var filled: WorkspaceSlots {
      WorkspaceSlots(
        files: NSTextField(labelWithString: "files slot"),
        changes: NSTextField(labelWithString: "changes slot"),
        search: NSTextField(labelWithString: "search slot"),
        agents: NSTextField(labelWithString: "agents slot"))
    }
  }
#endif
