#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Inspector: watching pull requests while on screen", .serialized)
  @MainActor
  struct InspectorPullRequestWatchTests {
    final class Watches {
      var started: [Bool] = []
      var stopped = 0

      func watch(resumed: Bool) async {
        started.append(resumed)
        try? await Task.sleep(for: .seconds(30))
        stopped += 1
      }
    }

    @Test(
      "A view on screen watches. Background, a hidden tab or detaching stop it, and it resumes on return."
    )
    func watchesOnlyOnScreen() async {
      let watches = Watches()
      let center = NotificationCenter()
      let activity = VisibleActivity(notifications: center)
      var context = NativeViewContext()
      activity.update(watches.watch, attached: true, in: context)
      await MainLoop.settleTasks()
      #expect(watches.started == [false])
      center.post(name: NSApplication.didHideNotification, object: nil)
      await MainLoop.settleTasks()
      #expect(watches.stopped == 1)
      center.post(name: NSApplication.didUnhideNotification, object: nil)
      await MainLoop.settleTasks()
      #expect(watches.started == [false, true])

      context.isTabContentHidden = true
      activity.update(watches.watch, attached: true, in: context)
      await MainLoop.settleTasks()
      #expect(watches.stopped == 2)
      context.isTabContentHidden = false
      activity.update(watches.watch, attached: true, in: context)
      activity.update(watches.watch, attached: true, in: context)
      await MainLoop.settleTasks()
      #expect(watches.started == [false, true, true])
      activity.update(watches.watch, attached: false, in: context)
      await MainLoop.settleTasks()
      #expect(watches.stopped == 3)
    }

    @Test("Granting and revoking access on screen starts and cancels its PR watcher")
    func accessChanges() async {
      let watches = Watches()
      let activity = VisibleActivity()
      activity.update(nil, attached: true, in: .init())
      await MainLoop.settleTasks()
      #expect(watches.started.isEmpty)
      activity.update(watches.watch, attached: true, in: .init())
      await MainLoop.settleTasks()
      #expect(watches.started == [false])
      activity.update(nil, attached: true, in: .init())
      await MainLoop.settleTasks()
      #expect(watches.stopped == 1)
    }

    @Test("The Pull Requests tab watches through its action")
    func panelWatches() async {
      let watches = Watches()
      var extras = PullRequestPanelExtras()
      extras.actions.watch = watches.watch
      let panel = PullRequestsPanel(
        state: .loaded([], synced: true), extras: extras, open: nil, refresh: nil)
      let root = panel.makeView()
      let screen = OffscreenWindow(root, width: 400, height: 300)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(watches.started == [false])
      var context = NativeViewContext()
      context.isTabContentHidden = true
      panel.update(root, in: context)
      await screen.settleTasks()
      #expect(watches.stopped == 1)
    }
  }
#endif
