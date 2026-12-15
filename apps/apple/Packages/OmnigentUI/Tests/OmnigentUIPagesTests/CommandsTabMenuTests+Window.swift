#if os(macOS)
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents

  /// What the menus asked for.
  @MainActor
  final class MenuLog {
    var calls: [String] = []
    var tabActions = TabCommandActions()
    var currentWindow: TabCommandActions?

    func log(_ name: String) -> @MainActor () -> Void {
      { [self] in calls.append(name) }
    }
  }

  extension CommandsTabMenuTests {
    @Test("An open tab menu uses the current window and its current tab count")
    func changedWindow() throws {
      let before = MenuLog()
      let after = MenuLog()
      after.currentWindow = allActions(after, count: 1)
      let active = MenuLog()
      active.currentWindow = allActions(before)
      let screen = window(
        .tabs,
        context: {
          NativeViewContext().setting(\.tabCommands, active.currentWindow)
        })
      defer { screen.close() }
      let menu = try screen.items
      active.currentWindow = after.currentWindow
      try screen.choose("Show Next Tab", in: menu)
      try screen.choose("Select Tab 2", in: menu)
      try screen.choose("Select Last Tab", in: menu)
      try screen.choose("Move Tab to New Window", in: menu)
      active.currentWindow = nil
      try screen.choose("Duplicate Tab", in: menu)
      #expect(before.calls.isEmpty)
      #expect(after.calls == ["next", "select 8", "new window"])
    }

    @Test("A stale split menu honors the current layout and its capabilities")
    func changedLayout() throws {
      let before = MenuLog()
      let after = MenuLog()
      after.currentWindow = allActions(after)
      let active = MenuLog()
      active.currentWindow = allActions(before)
      let screen = window(
        .split,
        context: {
          NativeViewContext().setting(\.tabCommands, active.currentWindow)
        })
      defer { screen.close() }
      let menu = try screen.items
      active.currentWindow = after.currentWindow
      try screen.choose("Focus Right Pane", in: menu)
      active.currentWindow?.isSplit = true
      active.currentWindow?.hasNumberedLayout = true
      try screen.choose("Show Split View", in: menu)
      try screen.choose("Focus Left Pane", in: menu)
      active.currentWindow?.supportsSplit = false
      try screen.choose("Focus Right Pane", in: menu)
      #expect(before.calls.isEmpty)
      #expect(after.calls == ["focus trailing"])
    }
  }
#endif
