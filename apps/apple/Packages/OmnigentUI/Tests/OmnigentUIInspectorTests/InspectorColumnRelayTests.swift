#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  /// One panel's choice, as a session keeps it.
  @MainActor
  private final class PanelChoice {
    var isShown: Bool
    var writes = 0

    init(_ isShown: Bool) { self.isShown = isShown }

    var binding: NativeValue<Bool> {
      NativeValue(
        get: { self.isShown },
        set: {
          self.writes += 1
          self.isShown = $0
        })
    }
  }

  private final class ScreenCountingWindow: NSWindow {
    var screenReads = 0

    override var screen: NSScreen? {
      screenReads += 1
      return super.screen
    }
  }

  @Suite("Inspector: the Mac column's reports")
  @MainActor
  struct InspectorColumnRelayTests {
    @Test("Inactive inspector resizing leaves the window server alone")
    func idleWindowGeometry() async {
      let window = ScreenCountingWindow(
        contentRect: CGRect(x: 40, y: 40, width: 460, height: 300),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      defer { window.close() }
      let probe = InspectorWindowSize.Probe()
      window.contentView?.addSubview(probe)
      await MainLoop.settleTasks()
      window.screenReads = 0
      for presentation in [
        InspectorWindowSize(isPresented: false, width: 260, enabled: true),
        InspectorWindowSize(isPresented: true, width: 260, enabled: false),
        InspectorWindowSize(isPresented: true, width: 0, enabled: true),
      ] {
        probe.update(presentation)
        await MainLoop.settleTasks()
        #expect(window.screenReads == 0)
      }
      // A close may overtake the queued resize before the next main-loop turn.
      probe.update(InspectorWindowSize(isPresented: true, width: 260, enabled: true))
      probe.update(InspectorWindowSize(isPresented: false, width: 260, enabled: true))
      await MainLoop.settleTasks()
      #expect(window.screenReads == 0)
    }

    @Test("The workspace can grow its window within the screen and undo only its own resize")
    func windowGrowth() async throws {
      let probe = InspectorWindowSize.Probe()
      let screen = OffscreenWindow(
        NSView(), width: 460, height: 300, styleMask: [.titled, .resizable])
      defer { screen.close() }
      let window = screen.window
      let area = try #require(NSScreen.main?.visibleFrame)
      window.setFrame(
        CGRect(x: area.maxX - 480, y: area.midY - 150, width: 460, height: 300), display: true)
      let original = window.frame
      screen.host.addSubview(probe)
      probe.update(InspectorWindowSize(isPresented: true, width: 280, enabled: false))
      await screen.settleTasks()
      #expect(window.frame == original)
      probe.update(InspectorWindowSize(isPresented: true, width: 280, enabled: true))
      await screen.settleTasks()
      let expanded = window.frame
      #expect(expanded.width == min(original.width + 280, area.width))
      #expect(expanded.maxX == area.maxX)
      probe.update(InspectorWindowSize(isPresented: true, width: 350, enabled: true))
      await screen.settleTasks()
      #expect(window.frame == expanded)
      var adjusted = expanded
      adjusted.size.width -= 35
      window.setFrame(adjusted, display: true)
      probe.update(InspectorWindowSize(isPresented: false, width: 0, enabled: false))
      await screen.settleTasks()
      #expect(
        window.frame
          == CGRect(
            origin: original.origin,
            size: CGSize(width: original.width - 35, height: original.height)))
    }

    @Test("The end of an expand begun for one panel, reported after another's, reaches neither")
    func lateReportAfterASwitch() async {
      let relay = InspectorColumnRelay()
      let (left, next) = (PanelChoice(false), PanelChoice(false))
      relay.hand(left.binding)
      left.isShown = true
      relay.hand(left.binding)
      relay.hand(next.binding)
      #expect(!relay.isPresented, "the column is handed the next panel's choice")
      // The split view reports its final position when expansion ends.
      relay.isPresented = true
      #expect(!next.isShown && next.writes == 0, "the next panel chose nothing")
      #expect(left.isShown && left.writes == 0, "the panel left is as it was")
      #expect(relay.isPresented, "the relay reports the actual column position for one update")
      relay.hand(next.binding)
      let moved = await MainLoop.waitUntil(timeout: .seconds(5)) { !relay.isPresented }
      #expect(moved, "then handed the next panel's choice again, to move the column to")
      relay.isPresented = false
      #expect(next.writes == 0, "the column closing for it chooses nothing either")
    }

    @Test("A late report of a panel toggled again leaves the newer choice")
    func lateReportAfterAToggle() {
      let relay = InspectorColumnRelay()
      let panel = PanelChoice(true)
      relay.hand(panel.binding)
      panel.isShown = false
      relay.hand(panel.binding)
      panel.isShown = true
      relay.hand(panel.binding)
      relay.isPresented = false
      #expect(panel.isShown && panel.writes == 0, "the collapse ending is not a choice")
    }

    @Test("Once the column shows what it was handed, dragging it shut is the latest panel's choice")
    func settledChange() {
      let relay = InspectorColumnRelay()
      let (first, next) = (PanelChoice(true), PanelChoice(false))
      relay.hand(first.binding)
      relay.isPresented = false
      #expect(!first.isShown && first.writes == 1, "made open, it is shut by hand")
      first.isShown = true
      relay.hand(first.binding)
      relay.hand(next.binding)
      relay.isPresented = false
      next.isShown = true
      relay.hand(next.binding)
      relay.isPresented = true
      #expect(next.writes == 0, "what it was handed ends as no choice")
      relay.isPresented = false
      #expect(!next.isShown && next.writes == 1, "the panel shown chose to shut it")
      #expect(first.isShown && first.writes == 1, "not the one the column was made with")
    }
  }
#endif
