#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Toggling the sidebar just after a window resizes", .serialized)
  @MainActor
  struct AppShellSidebarToggleTests {
    @Test("Only an already-applied one-step sidebar change skips the extra window layouts")
    func nativeCollapseLayout() {
      let columns = ShellColumns(.all)
      let item = NSSplitViewItem(sidebarWithViewController: NSViewController())
      columns.sidebar = item
      item.isCollapsed = true
      #expect(
        !columns.needsLayoutAroundToggle(to: .detailOnly, holdsAnimations: true, liveResize: false))
      #expect(columns.needsLayoutAroundToggle(to: .all, holdsAnimations: true, liveResize: false))
      #expect(
        columns.needsLayoutAroundToggle(to: .detailOnly, holdsAnimations: true, liveResize: true))
      #expect(
        columns.needsLayoutAroundToggle(to: .detailOnly, holdsAnimations: false, liveResize: false))
    }

    /// A resize and the toggle's animated update in one layout pass makes the window run away.
    @Test("No layout is left waiting for the next pass when the toggle returns")
    func layoutSettlesAroundToggle() throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let saved = WindowSidebarVisibility(defaults: defaults)
      let toggle = SidebarToggle()
      let shell = AppShell(
        sidebar: { SidebarSamples.empty }, selection: .constant(nil), searchText: { .constant("") },
        actions: SidebarActions(sessions: SessionListActions()), sidebarVisibility: saved,
        detail: { _ in NSView() }
      )
      var context = NativeViewContext()
      context.sidebarToggle = toggle
      // A plain window, so it isn't key: the toggle has to reach a window in the background too.
      NSApplication.shared.setActivationPolicy(.accessory)
      let host = shell.makeView(in: context)
      let window = NSWindow(
        contentRect: CGRect(x: -20_000, y: -20_000, width: 900, height: 600),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.orderFrontRegardless()
      defer {
        window.orderOut(nil)
        window.contentView = nil
        // AppKit queues run loop stops as windows change; left to the runner, one ends it early.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
      #expect(!window.isKeyWindow)

      // What a resize leaves behind when it arrives just before the toggle.
      let other = NSWindow(
        contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      let untouched = NSView(frame: window.frame)
      other.contentView = untouched
      other.orderFrontRegardless()
      defer { other.orderOut(nil) }
      untouched.needsLayout = true
      host.needsLayout = true
      toggle()
      #expect(!host.needsLayout)
      #expect(untouched.needsLayout)
      #expect(saved.isHidden)
      let newWindow = WindowSidebarVisibility(defaults: defaults)
      let restoredColumns = ShellColumns(launchingWith: newWindow)
      #expect(
        restoredColumns.visibility == .detailOnly && restoredColumns.stripSpace.isSidebarHidden)
      newWindow.restore(isHidden: false)
      #expect(!newWindow.isHidden && saved.isHidden)
      #expect(WindowSidebarVisibility(defaults: defaults).isHidden)
      toggle()
      #expect(!WindowSidebarVisibility(defaults: defaults).isHidden)
    }
  }
#endif
